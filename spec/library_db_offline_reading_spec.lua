-- Offline reading time in the library database: hour rows round-trip, and rows of the earlier
-- per-day table are moved to hour rows on the first load (real SQLite).
package.path = "./?.lua;./?/init.lua;" .. package.path
local helper = require("spec.helpers.annotation_test_store")
package.preload["lua-ljsqlite3/init"] = function() return { open = helper.connect } end
local LibraryDB = require("airead.lib.library_db")
local Ledger = require("airead.lib.reading_time_ledger")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local user = os.tmpname()
os.remove(user)
local settings = { data_dir = "/tmp", get = function() return { user_vid = user } end }
local db = LibraryDB:new(settings)
local path = db:databasePath()

-- Hour rows round-trip.
local T0 = 1795000000
local rows = {}
Ledger.add(rows, "b1", 120, T0, "+08:00")
Ledger.add(rows, "b1", 60, T0 - 380, "+08:00") -- across the hour
expect(db:saveOfflineReading(rows), "saved")
local loaded = db:loadOfflineReading()
expect(Ledger.seconds(loaded, "b1") == 180 and #Ledger.entries(loaded, "b1") == 2, "hour rows kept")
expect(loaded[1].hour % 3600 == 0 and loaded[1].zone == "+08:00", "hour and zone")

-- A row of the earlier per-day table moves over once (merged with the hour rows).
local connection = db:open()
connection:exec(string.format(
    "INSERT INTO offline_reading (book_id, day, seconds, updated_at) VALUES ('b2', '%s', 90, %d)",
    os.date("%Y-%m-%d", T0), T0))
connection:close()
loaded = db:loadOfflineReading()
expect(Ledger.seconds(loaded, "b2") == 90 and Ledger.seconds(loaded, "b1") == 180, "per-day row moved over")
loaded = db:loadOfflineReading()
expect(Ledger.seconds(loaded, "b2") == 90, "moved only once")
connection = db:open()
local statement = connection:prepare("SELECT count(*) FROM offline_reading")
local count = tonumber(statement:reset():step()[1])
if statement.close then statement:close() end
connection:close()
expect(count == 0, "old table emptied")

expect(db:saveOfflineReading({}) and Ledger.total(db:loadOfflineReading()) == 0, "emptied")
os.remove(path); os.remove(path .. "-wal"); os.remove(path .. "-shm")
helper.cleanup()
print(("library_db_offline_reading_spec: %d checks"):format(checks))
