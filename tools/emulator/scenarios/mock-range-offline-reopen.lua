-- Scenario (MOCK profile, the mock's long_book control on): offline, the reader reads on from one
-- 章节版 file into the next (two files side by side: chapters 1-3 and 4-6), reads a chapter
-- there, leaves the book and opens it again from the App: it opens where it was left (the second
-- file, chapter 5, the same page), not where the first file ended. WeRead's reading context
-- still names chapter 3 (what reading there online left; nothing goes up offline). The network
-- is stubbed as down from the first open on (NetworkMgr), and up again at the end.
-- Expect every "REOPEN ..." verdict line to end with "ok".
local dev = ...
local UIManager = require("ui/uimanager")
local RangePlan = require("airead.lib.range_plan")
assert(dev.plugin().settings.mock_endpoint, "mock-range-offline-reopen must run in the mock profile")
local http = require("socket.http")
local ltn12 = require("ltn12")
local BOOK = "900201"
local TITLE = "长篇连载 · 章节版测试"

local function control(json)
    http.request{ url = dev.plugin().settings.mock_endpoint .. "/__control", method = "POST",
        source = ltn12.source.string(json),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#json) } }
end
local function exists(path)
    local file = type(path) == "string" and io.open(path, "rb")
    if file then file:close() end
    return file and true or false
end
local function basename(path) return tostring(path):match("([^/]+)$") end
local function reader()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance or nil
end
local function reader_plugin() return reader() and reader().airead end
local function record() return dev.plugin().settings:get_book(BOOK) end

local function state(label)
    local p = reader_plugin()
    local context = p and p:rangeDocument()
    local index = context and p:rangeCurrentIndex(context)
    local book = record() or {}
    local here = type(book.last_local_position) == "table" and book.last_local_position or {}
    dev.log("REOPEN", label, "file=", p and basename(p.ui.document.file) or "-",
        "range=", context and (context.range.first .. "-" .. context.range.last) or "-",
        "chapter=", tostring(index),
        "| record chapter_uid=", tostring(book.chapter_uid), "chapter_idx=", tostring(book.chapter_idx),
        "progress=", tostring(book.progress),
        "last_local=", tostring(here.chapter_uid) .. "@" .. tostring(here.percent))
    return context, index
end

local function verdict(label, ok, detail)
    dev.log(("REOPEN %s: %s %s"):format(label, tostring(detail), ok and "ok" or "FAILED"))
end

-- Poll `ready` every half second, at most `seconds`, then go on with done(ok).
local function wait_for(ready, seconds, done)
    local started = os.time()
    local function poll()
        local ok, value = pcall(ready)
        if ok and value then return done(true) end
        if os.time() - started > seconds then return done(false) end
        UIManager:scheduleIn(0.5, poll)
    end
    poll()
end

local NetworkMgr = require("ui/network/manager")
local saved_network = { isConnected = NetworkMgr.isConnected, isOnline = NetworkMgr.isOnline }
local function offline(on)
    if on then
        NetworkMgr.isConnected = function() return false end
        NetworkMgr.isOnline = function() return false end
    else
        NetworkMgr.isConnected, NetworkMgr.isOnline = saved_network.isConnected, saved_network.isOnline
    end
    dev.log("REOPEN network", on and "down" or "up")
end

local chapters
local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
end

-- Download chapters first..last into a file of their own; done(ok).
local function download(first, last, done)
    local plugin = dev.plugin()
    local book = record()
    local plan = RangePlan.plan(book, chapters, first, last, { exists = exists, separate = true })
    local finished
    plugin.downloader:startRange(book, chapters, plan, {
        on_complete = function(ok) finished = ok == true end,
    })
    wait_for(function() return finished ~= nil end, 90, function() done(finished == true) end)
end

steps[#steps + 1] = function()
    -- A book left open by an earlier run is closed first.
    if reader() then reader():onHome() end
    UIManager:scheduleIn(2.5, next_step)
end
steps[#steps + 1] = function()
    control('{"long_book":true}')
    local p = dev.plugin()
    if p.settings:get_book(BOOK) then dev.log("REOPEN reset: cleared=", tostring(p:clearBookCache(BOOK))) end
    local book = p:prepareBookRecord({ bookId = BOOK, title = TITLE })
    p:loadChapters(book, function(list)
        chapters = list
        assert(type(chapters) == "table" and #chapters >= 6, "no catalogue for the long book")
        download(1, 3, function(ok_first)
            download(4, 6, function(ok_second)
                local ranges = RangePlan.ranges(record(), chapters, exists)
                local names = {}
                for _i, range in ipairs(ranges) do names[#names + 1] = range.first .. "-" .. range.last end
                verdict("two files side by side", ok_first and ok_second and table.concat(names, ",") == "1-3,4-6",
                    table.concat(names, ","))
                next_step()
            end)
        end)
    end)
end
steps[#steps + 1] = function()
    -- Read online up to chapter 3: the reading report / close upload leaves WeRead's reading
    -- context there (chapter_uid, chapter_idx, progress), as on the device.
    local third = chapters[3]
    dev.plugin().settings:patch_book(BOOK, { chapter_uid = tostring(third.chapterUid),
        chapter_idx = tonumber(third.chapterIdx) or 3, progress = 2 })
    offline(true)
    -- Chapter 3, the last of the first file.
    dev.plugin():openWeReadChapter(record(), chapters[3])
    wait_for(function() return reader_plugin() ~= nil end, 20, function()
        UIManager:scheduleIn(4, next_step)
    end)
end
steps[#steps + 1] = function()
    state("first file open")
    -- The last page of the file, then on into the next file (the end-of-file "read on").
    reader().rolling:onGotoViewRel(10000)
    UIManager:scheduleIn(1.5, function()
        state("first file, last page")
        reader_plugin():rangeContinue()
        wait_for(function()
            local p = reader_plugin()
            return p and basename(p.ui.document.file) ~= nil and p:rangeDocument()
                and p:rangeDocument().range.first == 4
        end, 20, function() UIManager:scheduleIn(4, next_step) end)
    end)
end
steps[#steps + 1] = function()
    state("second file open")
    -- Read chapter 4 to its end: on into chapter 5, a few pages in.
    reader_plugin():chromeNextChapter()
    UIManager:scheduleIn(1.5, function()
        reader().rolling:onGotoViewRel(1)
        UIManager:scheduleIn(1, function()
            reader().rolling:onGotoViewRel(1)
            UIManager:scheduleIn(1.5, next_step)
        end)
    end)
end
local page_left
steps[#steps + 1] = function()
    state("read in the second file")
    page_left = reader().document:getXPointer()
    reader_plugin():chromeExit()
    UIManager:scheduleIn(4, next_step)
end
steps[#steps + 1] = function()
    state("left the book")
    local p = dev.plugin()
    p:appStartReading({ bookId = BOOK, title = TITLE })
    wait_for(function() return reader_plugin() ~= nil end, 20, function()
        UIManager:scheduleIn(5, next_step)
    end)
end
steps[#steps + 1] = function()
    local context, index = state("opened again")
    dev.shot("range-offline-reopen")
    verdict("opens where it was left", context and context.range.first == 4 and index == 5,
        (context and (context.range.first .. "-" .. context.range.last) or "-") .. " chapter " .. tostring(index))
    local page = reader() and reader().document:getXPointer()
    verdict("on the page left", page ~= nil and page == page_left, tostring(page))
    offline(false)
    if reader() then reader():onHome() end
    UIManager:scheduleIn(3, function()
        local app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        next_step()
    end)
end

dev.run{ { 0.2, next_step } }
