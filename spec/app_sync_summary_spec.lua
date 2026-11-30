-- Unit tests for airead/lib/app/sync_summary.lua (同步阅读数据 counts).
-- Run from the repo root with:
--   luajit spec/app_sync_summary_spec.lua
package.path = "./?.lua;" .. package.path
local Summary = require("airead.lib.app.sync_summary")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Durations as the closed-source page writes them (「阅读时长：36 秒」).
local tr = function(text) return text end
expect(Summary.duration(36, tr) == "36 seconds", "seconds")
expect(Summary.duration(600, tr) == "10 min", "minutes")
expect(Summary.duration(659, tr) == "10 min", "whole minutes")
expect(Summary.duration(3900, tr) == "1 h 5 min", "hours")

-- Offline reading time waiting to be reported counts as one more item.
local merged = Summary.with_reading_time({ total = 4, notes = 3, books = 1 }, 70)
expect(merged.total == 5 and merged.reading_seconds == 70 and merged.notes == 3, "reading time is an item")
merged = Summary.with_reading_time({ total = 0 }, 0)
expect(merged.total == 0 and merged.reading_seconds == 0, "nothing waiting")
merged = Summary.with_reading_time(nil, 30)
expect(merged.total == 1, "only reading time")

-- Reading progress that could not be uploaded: one item per book (「阅读进度：1 本」).
merged = Summary.with_progress({ total = 2, notes = 2 }, 3)
expect(merged.total == 5 and merged.progress_books == 3 and merged.notes == 2, "progress books are items")
merged = Summary.with_progress(nil, 0)
expect(merged.total == 0 and merged.progress_books == 0, "no progress waiting")
print(("app_sync_summary_spec: %d checks"):format(checks))
