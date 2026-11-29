--[[--
Offline reading time waiting to be reported (pure; storage is the caller's).

rows: list of { book_id, hour (Unix start of the hour), zone ("+08:00"), seconds, updated_at }:
the hour each stretch of reading happened in, as the e-ink protocol reports it (hour buckets,
airead.lib.eink_readtime). Over the web WeRead credits reading time only as fast as the clock
runs (at most 60 seconds per report, and no more than the time since the previous credited
report; verified with scripts/verify_read_time.py), so there the time is reported a minute at a
time, oldest first.
]]

local Ledger = {}

local HOUR = 3600
local DAY_SECONDS = 24 * HOUR
-- Time read longer ago than this is dropped instead of being credited as reading today.
local KEEP_DAYS = 14

--- "+08:00" for the local zone at `stamp`, without daylight saving time (as the app reports it).
function Ledger.time_zone(stamp)
    return require("airead.lib.eink_readtime").time_zone(stamp)
end

local function find(rows, book_id, hour, zone)
    for _i, row in ipairs(rows) do
        if row.book_id == book_id and row.hour == hour and row.zone == zone then return row end
    end
end

--- Add `seconds` read offline in `book_id`, ending at time `now`: split into the hours they
-- were read in. zone: the local zone (default: the current one).
function Ledger.add(rows, book_id, seconds, now, zone)
    seconds = tonumber(seconds)
    now = tonumber(now)
    if type(rows) ~= "table" or book_id == nil or not seconds or seconds <= 0 or not now then return false end
    book_id = tostring(book_id)
    zone = zone or Ledger.time_zone(now)
    local finish, left = math.floor(now), math.floor(seconds)
    while left > 0 do
        local hour = (finish - 1) - (finish - 1) % HOUR
        local part = math.min(left, finish - hour)
        local row = find(rows, book_id, hour, zone)
        if not row then
            row = { book_id = book_id, hour = hour, zone = zone, seconds = 0 }
            rows[#rows + 1] = row
        end
        row.seconds = math.min(HOUR, row.seconds + part)
        row.updated_at = now
        finish, left = finish - part, left - part
    end
    return true
end

--- Rows of one book with time left, oldest hour first.
function Ledger.entries(rows, book_id)
    local result = {}
    for _i, row in ipairs(rows or {}) do
        if row.book_id == tostring(book_id) and (tonumber(row.seconds) or 0) > 0 then result[#result + 1] = row end
    end
    table.sort(result, function(a, b) return a.hour < b.hour end)
    return result
end

function Ledger.seconds(rows, book_id)
    local total = 0
    for _i, row in ipairs(Ledger.entries(rows, book_id)) do total = total + row.seconds end
    return total
end

function Ledger.total(rows)
    local total = 0
    for _i, row in ipairs(rows or {}) do total = total + math.max(0, tonumber(row.seconds) or 0) end
    return total
end

--- Books with time to report: { book_id, seconds, oldest (hour) }, the book with the oldest
-- time first.
function Ledger.pending(rows)
    local by_book, list = {}, {}
    for _i, row in ipairs(rows or {}) do
        local seconds = tonumber(row.seconds) or 0
        if seconds > 0 then
            local entry = by_book[row.book_id]
            if not entry then
                entry = { book_id = row.book_id, seconds = 0, oldest = row.hour }
                by_book[row.book_id] = entry
                list[#list + 1] = entry
            end
            entry.seconds = entry.seconds + seconds
            if row.hour < entry.oldest then entry.oldest = row.hour end
        end
    end
    table.sort(list, function(a, b)
        if a.oldest ~= b.oldest then return a.oldest < b.oldest end
        return a.book_id < b.book_id
    end)
    return list
end

--- WeRead credited `seconds` of a book's offline time: take them from its oldest hours.
function Ledger.credit(rows, book_id, seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    for _i, row in ipairs(Ledger.entries(rows, book_id)) do
        if seconds <= 0 then break end
        local used = math.min(row.seconds, seconds)
        row.seconds = row.seconds - used
        seconds = seconds - used
    end
    for index = #rows, 1, -1 do
        if (tonumber(rows[index].seconds) or 0) <= 0 then table.remove(rows, index) end
    end
end

--- Drop rows older than the keep window.
function Ledger.prune(rows, now)
    local oldest = now - KEEP_DAYS * DAY_SECONDS
    for index = #rows, 1, -1 do
        if (tonumber(rows[index].hour) or 0) < oldest then table.remove(rows, index) end
    end
end

--- Hour rows from the earlier per-day ledger ({ book_id, day = "YYYY-MM-DD", seconds,
-- updated_at }): a day's seconds end at its last update (noon when it is unknown or on another
-- day). zone_of(stamp) gives the zone.
function Ledger.from_days(day_rows, zone_of)
    local rows = {}
    for _i, row in ipairs(day_rows or {}) do
        local seconds = math.floor(tonumber(row.seconds) or 0)
        local year, month, day = tostring(row.day or ""):match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
        if seconds > 0 and year then
            local finish = tonumber(row.updated_at)
            if not finish or os.date("%Y-%m-%d", finish) ~= row.day then
                finish = os.time{ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 12 }
            end
            Ledger.add(rows, row.book_id, math.min(seconds, DAY_SECONDS), finish, zone_of and zone_of(finish) or nil)
        end
    end
    return rows
end

return Ledger
