-- 书架多选 → 下载: selected books are downloaded one after another, without "read now" prompts.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d)", function(index) return tostring(args[tonumber(index)]) end)) end }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end
local scheduled = {}
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end }
end
local function run_scheduled()
    while #scheduled > 0 do table.remove(scheduled, 1)() end
end

local Downloads = require("airead.ui.app_downloads")
local started, completions = {}, {}
local host = setmetatable({
    prepareBookRecord = function(_self, book) return { book_id = book.bookId, title = book.title } end,
    loadChapters = function(_self, record, callback) callback({ { chapterUid = 1 }, { chapterUid = 2 } }) end,
    downloader = {
        start = function(_self, record, chapters, suffix, options)
            started[#started + 1] = { id = record.book_id, suffix = suffix, chapters = #chapters, options = options }
            completions[#completions + 1] = options.on_complete
            return true
        end,
    },
}, { __index = Downloads })

local finished
host:appDownloadBooks({ { bookId = "a", title = "甲" }, { bookId = "b", title = "乙" } }, function(report)
    finished = report
end)
expect(#started == 1 and started[1].id == "a" and started[1].suffix == "full" and started[1].chapters == 2,
    "first book starts alone")
expect(started[1].options.offer_read == false and started[1].options.silent_completion == true, "no read prompt")
completions[1](true)
run_scheduled()
expect(#started == 2 and started[2].id == "b", "second book after the first")
completions[2](false, "network")
run_scheduled()
expect(finished and finished.done == 1 and finished.failed == 1, "report at the end")
expect(toasts[#toasts] == "Downloaded 1 of 2 books", toasts[#toasts])

-- A book the downloader refuses (e.g. another download running) counts as failed, the rest go on.
started, completions, finished = {}, {}, nil
host.downloader.start = function(_self, record, _chapters, _suffix, options)
    started[#started + 1] = record.book_id
    if record.book_id == "x" then return false end
    completions[#completions + 1] = options.on_complete
    return true
end
host:appDownloadBooks({ { bookId = "x" }, { bookId = "y" } }, function(report) finished = report end)
expect(started[1] == "x" and started[2] == "y", "refused book skipped")
completions[1](true)
run_scheduled()
expect(finished.done == 1 and finished.failed == 1, "refused counted as failed")

-- Like the real downloader: on_complete runs while the job is still active and a start
-- during an active job is refused, so the next book must start on a later tick.
started, finished = {}, nil
local active
host.downloader.start = function(_self, record, _chapters, _suffix, options)
    if active then return false end
    active = { done = options.on_complete }
    started[#started + 1] = record.book_id
    return true
end
local function complete_active(ok)
    local job = active
    job.done(ok) -- completion is reported first ...
    active = nil -- ... then the job is cleared
end
host:appDownloadBooks({ { bookId = "p" }, { bookId = "q" } }, function(report) finished = report end)
complete_active(true)
run_scheduled()
expect(started[2] == "q", "second book starts once the first job is cleared")
complete_active(true)
run_scheduled()
expect(finished and finished.done == 2 and finished.failed == 0, "both books downloaded")
print(("app_downloads_spec: %d checks"):format(checks))
