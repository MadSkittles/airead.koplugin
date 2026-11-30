-- Scenario (MOCK profile): download all chapters of the mock book 900001 as one EPUB and log
-- when each chapter's fetch started. Expected: the reader page is opened once (when the
-- download starts) and later chapters reuse its session; chapters start about
-- Downloader.chapter_interval(n) apart. Then a second download is cancelled while it waits for
-- its next chapter: it stops at once.
local dev = ...
local UIManager = require("ui/uimanager")
local socket = require("socket")
local Content = require("airead.lib.content")
local Downloader = require("airead.lib.downloader")
local app = dev.plugin()
assert(app.settings.mock_endpoint, "mock-download-pace must run in the mock profile")

local function find(widget, match, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if match(widget) then out[#out + 1] = widget end
    for index = 1, #widget do find(widget[index], match, out) end
    return out
end

-- When each worker started (the parent side of every fetch: the download's reader page first,
-- then one per chapter).
local starts = {}
local run = Downloader._runInterruptible
Downloader._runInterruptible = function(self, dl, task)
    starts[#starts + 1] = socket.gettime()
    return run(self, dl, task)
end

local book, chapters, finished
local function download(on_done)
    book = { book_id = "900001", title = "山谷来信 · 离线测试" }
    chapters = Content.fetch_catalog(app.client, book)
    starts = {}
    return app.downloader:start(book, chapters, "book", {
        silent_completion = true,
        on_complete = function(ok, value) on_done(ok, value) end,
    })
end

dev.run{
    {0.5, function()
        local began = socket.gettime()
        download(function(ok, value)
            finished = { ok = ok, value = value, seconds = socket.gettime() - began }
        end)
        dev.log("PACE chapters:", #chapters)
    end},
    {14, function()
        dev.log("PACE done:", tostring(finished and finished.ok), finished and string.format("%.1f s", finished.seconds) or "not finished")
        local gaps = {}
        for index = 3, #starts do gaps[#gaps + 1] = string.format("%.2f", starts[index] - starts[index - 1]) end
        dev.log("PACE workers:", #starts, "gaps between chapter starts:", table.concat(gaps, " "))
        dev.log("PACE session kept:", tostring(book.psvts ~= nil), "opened at:", tostring(book.psvts_at))
        -- A second download, cancelled while it waits for its next chapter.
        finished = nil
        download(function(ok, value) finished = { ok = ok, value = value } end)
    end},
    {2.2, function()
        local dl = app.downloader._active_job
        dev.log("PACE waiting:", tostring(dl and dl.paced_step ~= nil), "chapter:", tostring(dl and dl.index))
        local buttons = dl and dl.progress_dialog and find(dl.progress_dialog, function(w)
            return w.text == "取消下载" and type(w.callback) == "function"
        end) or {}
        if buttons[1] then buttons[1].callback() end
        local top = UIManager._window_stack[#UIManager._window_stack]
        dev.log("PACE cancelled at once:", tostring(finished ~= nil and finished.ok == false), tostring(finished and finished.value),
            "active:", tostring(app.downloader._active_job ~= nil))
        dev.log("PACE toast:", tostring(top and top.widget and top.widget.text))
    end},
    {1, function()
        Downloader._runInterruptible = run
        dev.done()
    end},
}
