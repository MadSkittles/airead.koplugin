-- A child process (a background worker) must not renew the web session: the renewal writes the
-- settings file, which belongs to KOReader's own process. With renewal_disabled set (in the
-- child) an expired session raises an error the parent recognizes, renews and retries.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ltn12"] = function()
    return { source = { string = function(value) return function() return value end end } }
end
package.preload["logger"] = function()
    return { info = function() end, err = function() end, warn = function() end, dbg = function() end }
end
package.preload["socketutil"] = function()
    return { set_timeout = function() end, reset_timeout = function() end, table_sink = function() return function() return 1 end end }
end
local posts = 0
package.preload["socket.http"] = function()
    return { request = function() posts = posts + 1 return nil, "no network in this spec" end }
end
package.preload["airead.lib.protocol"] = function()
    return { USER_AGENT = "spec", urlencode = function(value) return value end, is_success_response = function() return false end }
end

local Client = require("airead.lib.client")
local client = Client:new({ get = function(_self, _key, default) return default end })

-- KOReader's own process: an expired session is renewed and the read tried again.
local renewed = 0
local original_renew = client.renew_cookie
client.renew_cookie = function() renewed = renewed + 1 end
local calls = 0
local result = client:with_session_retry(function()
    calls = calls + 1
    if calls == 1 then return { errCode = -2012 } end
    return { ok = 1 }
end)
expect(renewed == 1 and calls == 2 and result.ok == 1, "renewed and tried again")

-- A child process: no renewal (not even a request for it), a recognizable error instead.
client.renew_cookie = original_renew
client.renewal_disabled = true
calls = 0
local ok, err = pcall(client.with_session_retry, client, function()
    calls = calls + 1
    return { errCode = -2012 }
end)
expect(not ok and Client.is_renewal_needed(err), "left to the parent: " .. tostring(err))
expect(calls == 1 and posts == 0, "no second read, no renewal request")
expect(not Client.is_renewal_needed("HTTP 500") and not Client.is_renewal_needed(nil), "other errors are not")

print(("client_renewal_guard_spec: %d checks"):format(checks))
