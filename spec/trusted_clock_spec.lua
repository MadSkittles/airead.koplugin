-- The time offline reading is filed under (airead.lib.trusted_clock). A Kindle whose battery ran
-- flat can boot with its clock far off; WeRead's answers carry the server's time (HTTP Date),
-- and the difference is kept, so offline reading is filed by the corrected time when the device
-- is more than ten minutes off (觅阅 compares with ±600 s). With no server time known and a
-- clock that cannot be right, nothing is filed.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Clock = require("airead.lib.trusted_clock")

-- HTTP dates (always GMT).
expect(Clock.parse_http_date("Tue, 01 Dec 2026 03:25:34 GMT") == 1796095534, "an HTTP date")
expect(Clock.parse_http_date("Thu, 01 Jan 1970 00:00:00 GMT") == 0, "the epoch")
expect(Clock.parse_http_date("Sun, 29 Feb 2032 12:00:00 GMT") == 1961668800, "a leap day")
expect(Clock.parse_http_date("not a date") == nil and Clock.parse_http_date(nil) == nil, "not a date")

-- The offset from one answer: server time minus device time.
local server = 1796095534
expect(Clock.offset(Clock.format(server), server - 30) == 30, "30 s behind")

-- Within ten minutes the device clock is used as it is.
expect(Clock.now(server + 5, 300) == server + 5, "small difference: the device clock")
-- Further off: corrected.
local three_years = 3 * 365 * 86400
expect(Clock.now(server - three_years, three_years) == server, "a clock years behind is corrected")
expect(Clock.now(server + 7200, -7200) == server, "two hours ahead is corrected")
-- No server time known: the device clock, unless it cannot be right.
expect(Clock.now(server, nil) == server, "no offset known, a plausible clock")
expect(Clock.now(Clock.FLOOR - 86400, nil) == nil, "no offset known, an impossible clock: nothing")

print(("trusted_clock_spec: %d checks"):format(checks))
