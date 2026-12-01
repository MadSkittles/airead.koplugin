--[[--
What a failed request tells the reader: short text instead of raw errors, as 觅阅 does. A rate
limit says how long to wait; an expired web login, a verification demand, a timeout, no
connection and WeRead's own server errors have one sentence each. Anything else shows its first
line, without Lua file:line prefixes or a stack trace.
]]

local I18n = require("airead.lib.i18n")
local RateLimit = require("airead.lib.rate_limit")

local _ = function(text) return I18n.tr(text) end

local ErrorText = {}

local function template(text, ...)
    local values = { ... }
    return (text:gsub("%%(%d)", function(index) return tostring(values[tonumber(index)] or "") end))
end

local function has_code(text, code)
    return text:find("%-" .. code .. "%f[%D]") ~= nil
end

local OFFLINE = { "connection refused", "not known", "no route", "name resolution", "host not found",
    "unreachable", "network is down" }

--- "rate_limited", "verification", "login_expired", "timeout", "offline", "server" or nil.
function ErrorText.kind(err)
    local text = tostring(err or "")
    local lower = text:lower()
    if RateLimit.is_error(text) or has_code(text, "10102") or has_code(text, "2014") then return "rate_limited" end
    if has_code(text, "2041") then return "verification" end
    if has_code(text, "2012") or lower:find("succ=1", 1, true) or lower:find("cookie renewal", 1, true) then
        return "login_expired"
    end
    if lower:find("timeout", 1, true) or lower:find("timed out", 1, true) then return "timeout" end
    for _i, pattern in ipairs(OFFLINE) do
        if lower:find(pattern, 1, true) then return "offline" end
    end
    if text:find("HTTP 5%d%d") then return "server" end
    return nil
end

--- The first line without Lua locations ("path/file.lua:123: ") or a stack trace, cut at 300.
local function plain(text)
    text = text:match("^[^\r\n]*") or ""
    local previous
    repeat
        previous = text
        text = text:gsub("^%s*[^%s:]+%.lua:%d+:%s*", "")
    until text == previous
    if #text > 300 then
        -- Never cut inside a UTF-8 character.
        local cut = 300
        while cut > 1 and text:byte(cut + 1) and text:byte(cut + 1) >= 0x80 and text:byte(cut + 1) < 0xC0 do
            cut = cut - 1
        end
        text = text:sub(1, cut) .. "..."
    end
    return text
end

--- The text to show for a failed request. now: epoch seconds (for the rate-limit wait).
function ErrorText.describe(err, now)
    if err == nil then return "" end
    local kind = ErrorText.kind(err)
    if kind == "rate_limited" then
        now = now or RateLimit.now()
        local minutes = math.max(1, math.ceil(((RateLimit.until_time(now) or now) - now) / 60))
        return template(_("WeRead asked to slow down. Try again in %1 min."), minutes)
    elseif kind == "verification" then
        return _("WeRead asks for a verification. Open weread.qq.com in a browser, pass the check, then try again.")
    elseif kind == "login_expired" then
        return _("Your WeRead login has expired. Scan the QR code again to log in.")
    elseif kind == "timeout" then
        return _("The network timed out. Try again later.")
    elseif kind == "offline" then
        return _("Could not reach WeRead. Check the network connection.")
    elseif kind == "server" then
        return _("WeRead is unavailable right now. Try again later.")
    end
    return plain(tostring(err))
end

return ErrorText
