-- Unit tests for airead/lib/reading_time_ledger.lua (offline reading time waiting to be
-- reported).
-- Run from the repo root with:
--   luajit spec/reading_time_ledger_spec.lua
package.path = "./?.lua;" .. package.path
local Ledger = require("airead.lib.reading_time_ledger")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local DAY = 24 * 3600
local T0 = 1795000000 -- 400 seconds into its hour
local H0 = T0 - 400
local ZONE = "+08:00"

-- Seconds read offline are kept per book and hour (the e-ink protocol reports hour buckets).
local rows = {}
Ledger.add(rows, "b1", 30, T0, ZONE)
Ledger.add(rows, "b1", 30, T0 + 30, ZONE)
Ledger.add(rows, "b2", 30, T0 + 60, ZONE)
Ledger.add(rows, "b1", 30, T0 + DAY, ZONE)
expect(#rows == 3, "one row per book and hour")
expect(rows[1].book_id == "b1" and rows[1].hour == H0 and rows[1].zone == ZONE and rows[1].seconds == 60,
    "the hour the reading happened in")
expect(Ledger.total(rows) == 120, "total")
local pending = Ledger.pending(rows)
expect(#pending == 2 and pending[1].book_id == "b1" and pending[1].seconds == 90, "oldest book first, its total")
expect(pending[2].book_id == "b2" and pending[2].seconds == 30, "next book")

-- Reading across the hour is split between both hours; an hour holds no more than an hour.
local cross = {}
Ledger.add(cross, "b1", 60, H0 + 20, ZONE)
local entries = Ledger.entries(cross, "b1")
expect(#entries == 2 and entries[1].hour == H0 - 3600 and entries[1].seconds == 40
    and entries[2].hour == H0 and entries[2].seconds == 20, "split at the hour, oldest first")
local full = {}
Ledger.add(full, "b3", 3000, H0 + 3000, ZONE)
Ledger.add(full, "b3", 1000, H0 + 3500, ZONE)
expect(#Ledger.entries(full, "b3") == 1 and Ledger.entries(full, "b3")[1].seconds == 3600,
    "capped at an hour per hour")
Ledger.add(full, "b3", -5, T0, ZONE)
Ledger.add(full, "b3", "x", T0, ZONE)
local before = Ledger.seconds(full, "b3")
Ledger.add(full, "b3", 0, T0, ZONE)
expect(Ledger.seconds(full, "b3") == before, "invalid amounts ignored")
-- The zone defaults to the local one.
local local_rows = {}
Ledger.add(local_rows, "b4", 10, T0)
expect(local_rows[1].zone:match("^[+-]%d%d:%d%d$"), "local zone")

-- Credited seconds are taken from the oldest hours first; rows that reach 0 go.
Ledger.credit(rows, "b1", 70)
expect(Ledger.seconds(rows, "b1") == 20, "credited")
expect(#Ledger.entries(rows, "b1") == 1 and Ledger.entries(rows, "b1")[1].seconds == 20, "oldest hour used up first")
Ledger.credit(rows, "b1", 500)
expect(Ledger.seconds(rows, "b1") == 0 and #Ledger.entries(rows, "b1") == 0, "over-credit empties the book")

-- Time read long ago is dropped (it would be credited as reading today).
Ledger.add(rows, "old", 60, T0 - 20 * DAY, ZONE)
Ledger.prune(rows, T0)
expect(Ledger.seconds(rows, "old") == 0, "older than the keep window is dropped")
expect(Ledger.seconds(rows, "b2") == 30, "recent rows kept")

-- Rows of the earlier per-day ledger become hour rows: the day's seconds end at its last update.
local migrated = Ledger.from_days({
    { book_id = "b5", day = os.date("%Y-%m-%d", T0), seconds = 4000, updated_at = T0 },
    { book_id = "b6", day = "2026-01-01", seconds = 30 }, -- no update time: noon that day
}, function() return ZONE end)
local b5 = Ledger.entries(migrated, "b5")
expect(Ledger.seconds(migrated, "b5") == 4000 and #b5 == 2 and b5[2].hour == H0 and b5[2].seconds == 400
    and b5[1].hour == H0 - 3600 and b5[1].seconds == 3600, "a day's time ending at its last update")
local b6 = Ledger.entries(migrated, "b6")
expect(#b6 == 1 and b6[1].seconds == 30 and os.date("%Y-%m-%d", b6[1].hour) == "2026-01-01", "noon of that day")
print(("reading_time_ledger_spec: %d checks"):format(checks))
