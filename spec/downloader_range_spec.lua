-- Downloader:startRange: a 章节版 download runs in the background worker, one per book in the
-- KOReader process. A manual one shows its progress; the chapters read ahead run silently, give
-- way to any other download and can be waited for (promoteRange). When it ends the files are
-- put in place (airead.lib.range_files) and the book record is saved.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local scheduled = {}
package.preload["ui/widget/confirmbox"] = function() return { new = function(_self, o) return o end } end
package.preload["device"] = function()
    return { isKindle = function() return false end, isCervantes = function() return false end,
        isKobo = function() return false end }
end
package.preload["pluginshare"] = function() return {} end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end,
        preventStandby = function() end, allowStandby = function() end }
end
package.preload["ui/time"] = function() return { now = function() return 1000 end } end
package.preload["ffi/util"] = function()
    return { template = function(text, ...)
        local values = { ... }
        return (text:gsub("%%(%d+)", function(index) return tostring(values[tonumber(index)] or "") end))
    end }
end
package.preload["airead.lib.content"] = function() return { ensure_reader_state = function() end } end
package.preload["airead.lib.footnotes"] = function() return {} end
local dialogs = {}
package.preload["airead.ui.download_dialog"] = function()
    return { new = function(_self, options)
        options.show = function() dialogs[#dialogs + 1] = options end
        options.reportProgress = function() end
        options.setTitle = function(self, title) self.title = title end
        options.close = function(self) self.closed = true end
        return options
    end }
end
package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.lib.thoughts"] = function() return {} end
package.preload["airead.lib.protocol"] = function() return {} end
local installs = {}
local install_state = "installed"
package.preload["airead.lib.range_files"] = function()
    local RangePlan = require("airead.lib.range_plan")
    return { install = function(book, book_id, file, built, opts)
        installs[#installs + 1] = { book_id = book_id, file = file, built = built, open = opts.is_open(built.path) }
        if install_state == "waiting" then return "waiting" end
        RangePlan.apply(book, file, built.path)
        return "installed"
    end }
end

local Downloader = require("airead.lib.downloader")
local RangePlan = require("airead.lib.range_plan")

local function fake_worker()
    local worker = { starts = {} }
    worker.available = function() return true end
    worker.start = function(self, options)
        local handle = { options = options }
        self.starts[#self.starts + 1] = handle
        if options.on_launch then options.on_launch(42, 1000) end
        return true, handle
    end
    worker.cancel = function(_self, handle, reason)
        handle.cancelled = reason
        return true
    end
    return worker
end
local store = {}
local settings = {
    is_cookie_configured = function() return true end,
    get = function(_self, key, default)
        if key == "books" then return store end
        return default
    end,
    set = function(_self, key, value) if key == "books" then store = value end end,
    flush = function() end,
}
local infos, toasts = {}, {}
local function new_downloader(worker)
    return Downloader:new{
        client = {}, settings = settings, range_worker = worker,
        is_connected = function() return true end,
        require_login = function() return true end,
        show_info = function(text) infos[#infos + 1] = text end,
        show_transient = function(text) toasts[#toasts + 1] = text end,
        refresh_ui = function() end, refresh_shelf = function() end,
        is_open = function(path) return path == "/q/open.epub" end,
    }
end

local chapters = {}
for index = 1, 60 do chapters[index] = { chapterUid = 1000 + index, title = "第" .. index .. "章", wordCount = 1000 } end
local book = { book_id = "q", title = "庆余年" }

-- A manual download: its progress shown, the file put in place, the record saved.
local worker = fake_worker()
local downloader = new_downloader(worker)
local plan = RangePlan.plan(book, chapters, 1, 5, {})
local completed
expect(downloader:startRange(book, chapters, plan, { on_complete = function(ok, value) completed = { ok, value } end }),
    "started")
local start = worker.starts[1].options
expect(start.kind == "range" and start.timeout == 240 and #dialogs == 1, "in the worker, with its progress")
expect(Downloader.rangeJob("q") ~= nil, "running for the book")
start.on_progress { stage = "chapter", current = 2, title = "第2章" }
expect(dialogs[1].title == "Downloading chapter 2/5: 第2章", tostring(dialogs[1].title))
start.on_done { ok = true, value = { fetched = 5, failed = 0, cache_dir = "/q",
    files = { { index = 1, name = "range", path = "/q/庆余年 - range.epub", pending = "/q/庆余年 - range.epub.new", last = 5 } } } }
expect(completed and completed[1] == true and completed[2].files[1].path == "/q/庆余年 - range.epub", "completed")
expect(store.q.cached_ranges[1].path == "/q/庆余年 - range.epub" and store.q.cache_dir == "/q", "the record saved")
expect(book.cached_chapters["1003"] == "/q/庆余年 - range.epub", "the caller's book knows it too")
expect(dialogs[1].closed and Downloader.rangeJob("q") == nil and downloader._active_job == nil, "done")

-- Cut short (a chapter could not be fetched): the file as packed.
installs = {}
plan = RangePlan.plan(store.q, chapters, 6, 15, {})
downloader:startRange(store.q, chapters, plan, {})
worker.starts[#worker.starts].options.on_done { ok = true, value = { fetched = 3, failed = 1,
    files = { { index = 1, name = "range", path = "/q/庆余年 - range.epub", pending = "/q/x.new", last = 8 } } } }
expect(installs[1].file.last == 8 and #installs[1].file.chapters == 8, "installed as cut")
expect(infos[#infos]:find("could not be downloaded", 1, true), "the reader is told")

-- The open file waits for the reader.
install_state = "waiting"
local waiting_value
plan = RangePlan.plan(store.q, chapters, 9, 12, {})
downloader:startRange(store.q, chapters, plan, { silent = true, on_complete = function(_ok, value) waiting_value = value end })
expect(#dialogs == 2, "silent: no dialog")
worker.starts[#worker.starts].options.on_done { ok = true, value = { fetched = 4, failed = 0,
    files = { { index = 1, name = "range", path = "/q/open.epub", pending = "/q/open.epub.new", last = 12 } } } }
expect(installs[#installs].open and waiting_value.files[1].waiting, "waiting")
install_state = "installed"

-- Read ahead silently: refused while another download runs; a manual one makes it give way.
plan = RangePlan.plan(store.q, chapters, 20, 24, { separate = true })
expect(downloader:startRange(store.q, chapters, plan, { silent = true }), "silent download started")
local silent_start = worker.starts[#worker.starts]
local other = new_downloader(fake_worker())
local refused
expect(not other:startRange(store.q, chapters, plan, { silent = true, on_complete = function(_ok, reason) refused = reason end })
    and refused == "busy", "one download per book, whichever plugin instance asks")
local manual_done
local manual_plan = RangePlan.plan(store.q, chapters, 30, 31, { separate = true })
expect(other:startRange(store.q, chapters, manual_plan, { on_complete = function(ok) manual_done = ok end }),
    "a manual download is accepted")
expect(silent_start.cancelled == "manual_download", "the silent one stops")
silent_start.options.on_done { ok = false, cancelled = true, error = "manual_download" }
expect(#toasts == 0, "stopping it for the user is not news")
table.remove(scheduled, 1)()
expect(Downloader.rangeJob("q") and Downloader.rangeJob("q").owner == other, "then the manual one runs")

-- Waiting for the chapters read ahead: their progress shown, the waiter called at the end.
local job = Downloader.rangeJob("q")
job.owner.range_worker.starts[1].options.on_done { ok = true, value = { fetched = 2, failed = 0,
    files = { { index = 1, name = "range-2", path = "/q/r2.epub", pending = "/q/r2.epub.new", last = 31 } } } }
expect(manual_done == true, "manual download done")
plan = RangePlan.plan(store.q, chapters, 40, 41, { separate = true })
downloader:startRange(store.q, chapters, plan, { silent = true })
local waited
local dialog_count = #dialogs
expect(downloader:promoteRange("q", function(ok) waited = ok end) and #dialogs == dialog_count + 1, "now shown")
worker.starts[#worker.starts].options.on_done { ok = false, error = "timeout" }
expect(waited == false and infos[#infos]:find("Download failed", 1, true), "the failure is told once someone waits")
expect(not downloader:promoteRange("q"), "nothing to wait for")

-- Nothing to fetch or pack: done at once.
local nothing
expect(downloader:startRange(store.q, chapters, { files = {}, fetch = {} }, { on_complete = function(ok) nothing = ok end })
    and nothing == true, "nothing to do")

print(("downloader_range_spec: %d checks"):format(checks))
