-- One cooldown for every WeRead request when the service says we are too fast (HTTP 429,
-- errcode -10102 or -2014): Retry-After when given, else 5 minutes, 30 s to 30 min. Kept in a
-- file so subprocess workers (forked) see it too. The client refuses WeRead requests meanwhile.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local RateLimit = require("airead.lib.rate_limit")
local dir = os.tmpname()
os.remove(dir)
os.execute("mkdir -p " .. dir)
RateLimit.configure(dir)

expect(not RateLimit.active(1000), "nothing yet")
expect(RateLimit.hit(nil, 1000) == 1300 and RateLimit.active(1299) and not RateLimit.active(1300), "5 minutes")
expect(RateLimit.hit("60", 2000) == 2060, "Retry-After")
expect(RateLimit.hit(5, 3000) == 3030 and RateLimit.hit(99999, 4000) == 5800, "30 s to 30 min")

-- Another process (a forked worker) sees the same cooldown through the file.
RateLimit.hit(120, 6000)
RateLimit.configure(dir) -- forget what this process remembered
expect(RateLimit.active(6010) and RateLimit.until_time(6010) == 6120, "read back from the file")

expect(RateLimit.code(-10102) and RateLimit.code("-2014") and not RateLimit.code(-2041) and not RateLimit.code(nil),
    "rate-limit error codes (not -2041, which asks for a verification)")
expect(RateLimit.is_error(RateLimit.ERROR .. ": /web/book/chapter/e_0") and not RateLimit.is_error("HTTP 500"),
    "the refusal is recognizable")
os.execute("rm -rf " .. dir)
print(("rate_limit_spec: %d checks"):format(checks))
