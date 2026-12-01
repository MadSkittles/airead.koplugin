--[[--
The time offline reading is filed under (pure). A Kindle whose battery ran flat can boot with
its clock far off, and reading time filed under such hours would be reported for the wrong
hours. WeRead's answers carry the server's time (HTTP Date); airead.lib.client keeps the
difference to the device clock ("clock_offset" in settings), and offline reading is filed by the
corrected time when the device is more than SKEW_SECONDS off (觅阅 compares with ±600 s). With
no server time known and a clock earlier than this release (it cannot be right), nothing is
filed.
]]

local TrustedClock = {
    SKEW_SECONDS = 600,
}

local MONTHS = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9,
    Oct = 10, Nov = 11, Dec = 12 }
local MONTH_NAMES = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local DAY_NAMES = { "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" } -- 1970-01-01 was a Thursday

-- Days since 1970-01-01 of a civil date (Howard Hinnant's days_from_civil).
local function days_from_civil(year, month, day)
    year = month <= 2 and year - 1 or year
    local era = math.floor(year / 400)
    local yoe = year - era * 400
    local doy = math.floor((153 * (month + (month > 2 and -3 or 9)) + 2) / 5) + day - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

-- Earlier than this release: a clock showing such a time is certainly wrong.
TrustedClock.FLOOR = days_from_civil(2026, 11, 1) * 86400

--- Epoch seconds of an HTTP date ("Tue, 01 Dec 2026 03:25:34 GMT"), nil when it is not one.
function TrustedClock.parse_http_date(text)
    if type(text) ~= "string" then return nil end
    local day, month, year, hour, min, sec = text:match("(%d%d?) (%a%a%a) (%d%d%d%d) (%d%d):(%d%d):(%d%d)")
    month = month and MONTHS[month]
    if not month then return nil end
    return days_from_civil(tonumber(year), month, tonumber(day)) * 86400
        + tonumber(hour) * 3600 + tonumber(min) * 60 + tonumber(sec)
end

--- An HTTP date for epoch seconds (the inverse, for tests and logs).
function TrustedClock.format(stamp)
    local days = math.floor(stamp / 86400)
    local seconds = stamp - days * 86400
    -- civil_from_days
    local z = days + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local day = doy - math.floor((153 * mp + 2) / 5) + 1
    local month = mp < 10 and mp + 3 or mp - 9
    local year = yoe + era * 400 + (month <= 2 and 1 or 0)
    return string.format("%s, %02d %s %04d %02d:%02d:%02d GMT", DAY_NAMES[days % 7 + 1], day,
        MONTH_NAMES[month], year, math.floor(seconds / 3600), math.floor(seconds % 3600 / 60), seconds % 60)
end

--- Server time minus device time, from one answer's Date header (nil when it has none).
function TrustedClock.offset(date_header, device_now)
    local server = TrustedClock.parse_http_date(date_header)
    if not server or not tonumber(device_now) then return nil end
    return server - math.floor(tonumber(device_now))
end

--- The time to file offline reading under: the device clock, corrected by `offset` when it is
--- more than SKEW_SECONDS off; nil when no offset is known and the clock cannot be right.
function TrustedClock.now(device_now, offset)
    offset = tonumber(offset)
    if offset and math.abs(offset) > TrustedClock.SKEW_SECONDS then return device_now + offset end
    if not offset and device_now < TrustedClock.FLOOR then return nil end
    return device_now
end

return TrustedClock
