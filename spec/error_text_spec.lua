-- What a failed request tells the reader (airead.lib.error_text): short text instead of raw
-- errors, as 觅阅 does — a rate limit with the wait in minutes, an expired login, a verification
-- demand, a timeout, no connection, a server error; anything else its first line without Lua
-- file:line prefixes or a stack trace.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end

local RateLimit = require("airead.lib.rate_limit")
local ErrorText = require("airead.lib.error_text")
RateLimit.configure(nil)

-- Rate limited: the wait in whole minutes (at least one).
RateLimit.hit(600, 1000)
local limited = RateLimit.ERROR .. ": https://weread.qq.com/web/book/chapter/e_0"
expect(ErrorText.kind(limited) == "rate_limited", "rate limit kind")
expect(ErrorText.describe(limited, 1000) == "WeRead asked to slow down. Try again in 10 min.",
    ErrorText.describe(limited, 1000))
expect(ErrorText.describe(limited, 1580) == "WeRead asked to slow down. Try again in 1 min.", "at least a minute")
expect(ErrorText.kind('{"errCode":-10102,"errMsg":"x"}') == "rate_limited", "a rate-limit code")

-- An expired web login (its renewal failed).
for _i, err in ipairs({
    "Cookie renewal response did not include succ=1",
    "HTTP 401, content_type=application/json, body_bytes=60, error_code=-2012, error_message=登录超时",
    "airead/lib/client.lua:572: errCode -2012",
}) do
    expect(ErrorText.kind(err) == "login_expired", "login expired: " .. err)
    expect(ErrorText.describe(err) == "Your WeRead login has expired. Scan the QR code again to log in.",
        ErrorText.describe(err))
end
expect(ErrorText.kind("errCode -20120") == nil, "not another number")

-- A verification demand.
expect(ErrorText.kind("HTTP 499, error_code=-2041") == "verification", "verification")
expect(ErrorText.describe("HTTP 499, error_code=-2041"):find("weread.qq.com", 1, true), "says where to verify")

-- Timeouts and no connection.
expect(ErrorText.describe("timeout") == "The network timed out. Try again later.", "timeout")
expect(ErrorText.describe("airead/lib/client.lua:331: sink timeout") == "The network timed out. Try again later.",
    "sink timeout")
for _i, err in ipairs({ "connection refused", "Name or service not known", "No route to host",
    "Temporary failure in name resolution", "Network is unreachable" }) do
    expect(ErrorText.describe(err) == "Could not reach WeRead. Check the network connection.", err)
end

-- WeRead's own server errors.
expect(ErrorText.describe("/web/book/chapter/e_0 failed: HTTP 502") == "WeRead is unavailable right now. Try again later.",
    "server error")

-- Anything else: its first line, without Lua locations or a trace.
local raw = "./airead/lib/content.lua:1597: ./airead/lib/content.lua:1551: no chapters in this book\n"
    .. "stack traceback:\n\t[C]: in function 'error'"
expect(ErrorText.describe(raw) == "no chapters in this book", ErrorText.describe(raw))
expect(ErrorText.describe(nil) == "", "nothing")
expect(#ErrorText.describe(string.rep("长", 400)) <= 303 + 3, "long text cut")

print(("error_text_spec: %d checks"):format(checks))
