-- Scenario (MOCK profile, the mock's long_book control on): 下载章节范围 of the whole long serial
-- (120 chapters, 312,000 words) makes one 章节版 file, which opens with all its chapters.
-- Expect every "ONEFILE ..." verdict line to end with "ok". Takes a few minutes (WeRead's pace).
local dev = ...
local UIManager = require("ui/uimanager")
local RangePlan = require("airead.lib.range_plan")
assert(dev.plugin().settings.mock_endpoint, "mock-range-one-file must run in the mock profile")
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
local function reader()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance or nil
end
local function verdict(label, ok, detail)
    dev.log(("ONEFILE %s: %s %s"):format(label, tostring(detail), ok and "ok" or "FAILED"))
end
local function close_dialogs()
    for _i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[_i].widget
        if widget and (widget.ok_text or widget.text) then UIManager:close(widget) end
    end
end

local chapters, started_at
local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
end

steps[#steps + 1] = function()
    if reader() then reader():onHome() end
    UIManager:scheduleIn(2.5, next_step)
end
steps[#steps + 1] = function()
    control('{"long_book":true}')
    local p = dev.plugin()
    if p.settings:get_book(BOOK) then dev.log("ONEFILE reset: cleared=", tostring(p:clearBookCache(BOOK))) end
    local book = p:prepareBookRecord({ bookId = BOOK, title = TITLE })
    p:loadChapters(book, function(list)
        chapters = list
        started_at = os.time()
        p:downloadChapterRange(book, chapters, 1, #chapters, function(ok)
            dev.log("ONEFILE downloaded:", tostring(ok), "seconds=", os.time() - started_at)
            UIManager:scheduleIn(1, next_step)
        end)
    end)
end
steps[#steps + 1] = function()
    close_dialogs()
    local book = dev.plugin().settings:get_book(BOOK)
    local ranges = RangePlan.ranges(book, chapters, exists)
    local spans = {}
    for _i, range in ipairs(ranges) do spans[#spans + 1] = range.first .. "-" .. range.last end
    verdict("one file", #ranges == 1 and ranges[1].first == 1 and ranges[1].last == #chapters,
        #ranges .. " file(s): " .. table.concat(spans, ","))
    local size = ranges[1] and io.open(ranges[1].path, "rb")
    if size then
        dev.log("ONEFILE size bytes=", size:seek("end"))
        size:close()
    end
    started_at = os.time()
    dev.plugin():openWeReadChapter(book, chapters[100])
    local function poll()
        if reader() and reader().airead then return UIManager:scheduleIn(3, next_step) end
        UIManager:scheduleIn(0.5, poll)
    end
    poll()
end
steps[#steps + 1] = function()
    local p = reader().airead
    local context = p:rangeDocument()
    local fragments = require("airead.lib.reader_anchor").fragment_count(reader().document)
    verdict("opens at chapter 100", context and p:rangeCurrentIndex(context) == 100 and fragments == #chapters,
        "chapter " .. tostring(context and p:rangeCurrentIndex(context)) .. ", " .. tostring(fragments) .. " chapters")
    dev.shot("range-one-file")
    reader():onHome()
    UIManager:scheduleIn(3, function()
        local app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        next_step()
    end)
end

dev.run{ { 0.2, next_step } }
