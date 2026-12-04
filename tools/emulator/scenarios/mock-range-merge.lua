-- Scenario (MOCK profile, the mock's long_book control on): 章节版 files split by an older
-- version (two files side by side: chapters 1-3 and 4-6) become one when 下载章节范围 asks for
-- chapters 1-6 again: the chapters are packed from the range workspace, none is downloaded, the
-- first file's name stays and the second file is gone.
-- Expect every "MERGE ..." verdict line to end with "ok".
local dev = ...
local UIManager = require("ui/uimanager")
local RangePlan = require("airead.lib.range_plan")
assert(dev.plugin().settings.mock_endpoint, "mock-range-merge must run in the mock profile")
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
local function record() return dev.plugin().settings:get_book(BOOK) end
local function verdict(label, ok, detail)
    dev.log(("MERGE %s: %s %s"):format(label, tostring(detail), ok and "ok" or "FAILED"))
end
local function close_dialogs()
    for _i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[_i].widget
        if widget and (widget.ok_text or widget.text) then UIManager:close(widget) end
    end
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

local chapters, before
local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
end

-- Download chapters first..last into a file of their own (as the old cap split them).
local function download_separate(first, last, done)
    local plugin = dev.plugin()
    local plan = RangePlan.plan(record(), chapters, first, last, { exists = exists, separate = true })
    local finished
    plugin.downloader:startRange(record(), chapters, plan, { on_complete = function(ok) finished = ok == true end })
    wait_for(function() return finished ~= nil end, 90, function() done(finished == true) end)
end

steps[#steps + 1] = function()
    if reader() then reader():onHome() end
    UIManager:scheduleIn(2.5, next_step)
end
steps[#steps + 1] = function()
    control('{"long_book":true}')
    local p = dev.plugin()
    if p.settings:get_book(BOOK) then dev.log("MERGE reset: cleared=", tostring(p:clearBookCache(BOOK))) end
    local book = p:prepareBookRecord({ bookId = BOOK, title = TITLE })
    p:loadChapters(book, function(list)
        chapters = list
        download_separate(1, 3, function()
            download_separate(4, 6, function()
                before = RangePlan.ranges(record(), chapters, exists)
                local names = {}
                for _i, range in ipairs(before) do names[#names + 1] = basename(range.path) end
                verdict("two files before", #before == 2, table.concat(names, " + "))
                next_step()
            end)
        end)
    end)
end
steps[#steps + 1] = function()
    local p = dev.plugin()
    -- What the download reports (fetched: chapters downloaded now).
    local start_range = p.downloader.startRange
    local fetched
    p.downloader.startRange = function(downloader, book, list, plan, options)
        local on_complete = options and options.on_complete
        options.on_complete = function(ok, value)
            fetched = type(value) == "table" and value.fetched or value
            if on_complete then return on_complete(ok, value) end
        end
        dev.log("MERGE plan: files=", #plan.files, "fetch=", #plan.fetch)
        return start_range(downloader, book, list, plan, options)
    end
    p:downloadChapterRange(record(), chapters, 1, 6, function(ok)
        p.downloader.startRange = start_range
        UIManager:scheduleIn(1, function()
            close_dialogs()
            local after = RangePlan.ranges(record(), chapters, exists)
            local spans = {}
            for _i, range in ipairs(after) do spans[#spans + 1] = basename(range.path) .. " " .. range.first .. "-" .. range.last end
            verdict("one file after", ok and #after == 1 and after[1].first == 1 and after[1].last == 6,
                table.concat(spans, ", "))
            verdict("nothing downloaded again", fetched == 0, "fetched=" .. tostring(fetched))
            verdict("the first file's name stays", after[1] and after[1].path == before[1].path, basename(after[1] and after[1].path))
            verdict("the second file is gone", not exists(before[2].path), basename(before[2].path))
            local app = dev.plugin()
            if app.app_shell then app:closeAiReadApp() end
            next_step()
        end)
    end)
end

dev.run{ { 0.2, next_step } }
