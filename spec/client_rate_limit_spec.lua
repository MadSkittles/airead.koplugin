-- The client cools down with the rest of the plugin: a 429 or a rate-limit errcode from WeRead
-- starts the shared cooldown, and WeRead requests during it fail at once without being sent.
-- Other hosts (covers, WeChat article pages) are not held back.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local sent, responses = {}, {}
package.preload["ltn12"] = function()
    return { source = { string = function(value) return function() return value end end } }
end
package.preload["logger"] = function()
    return { info = function() end, err = function() end, warn = function() end, dbg = function() end }
end
package.preload["socketutil"] = function()
    return {
        set_timeout = function() end, reset_timeout = function() end,
        table_sink = function(target) return function(chunk) if chunk then target[#target + 1] = chunk end return 1 end end,
    }
end
package.preload["socket.http"] = function()
    return { request = function(options)
        sent[#sent + 1] = options.url
        local response = table.remove(responses, 1) or { code = 200, body = "{}" }
        if options.sink then options.sink(response.body or "") end
        return 1, response.code, response.headers or {}, response.status
    end }
end
package.preload["airead.lib.protocol"] = function()
    return { USER_AGENT = "spec", SKILL_VERSION = "spec", urlencode = function(value) return value end }
end

local clock = 1000
local RateLimit = require("airead.lib.rate_limit")
RateLimit.now = function() return clock end
RateLimit.configure(nil)

local Client = require("airead.lib.client")
local client = Client:new({ get = function(_self, _key, default) return default end, merge_set_cookie = function() end })

-- 429 with Retry-After: the cooldown starts.
responses = { { code = 429, headers = { ["retry-after"] = "90" }, body = "" } }
local _text, code = client:request({ url = "https://weread.qq.com/web/book/info?bookId=1", skip_cookie = true })
expect(code == 429 and RateLimit.active(clock) and RateLimit.until_time(clock) == 1090, "cooldown from Retry-After")

-- Meanwhile WeRead requests fail at once, nothing is sent; other hosts still work.
local before = #sent
local ok, err = pcall(client.request, client, { url = "https://i.weread.qq.com/book/info", skip_cookie = true })
expect(not ok and RateLimit.is_error(err) and #sent == before, "refused without sending")
local ok_other = pcall(client.request, client, { url = "https://mp.weixin.qq.com/s/abc", skip_cookie = true })
expect(ok_other and #sent == before + 1, "other hosts are not held back")

-- After it: sent again. A rate-limit errcode in a JSON answer starts it too.
clock = 1091
responses = { { code = 200, body = '{"errCode":-10102,"errMsg":"请求频率超限"}' } }
local text = client:request({ url = "https://weread.qq.com/web/book/chapter/e_0", skip_cookie = true })
expect(text:find("-10102", 1, true) and RateLimit.active(clock) and RateLimit.until_time(clock) == 1391,
    "errcode -10102: 5 minutes")
clock = 1400
responses = { { code = 200, body = '{"errcode":-2041,"errmsg":"需要验证"}' } }
client:request({ url = "https://weread.qq.com/web/book/chapter/e_0", skip_cookie = true })
expect(not RateLimit.active(clock), "-2041 asks for a verification: not a cooldown")
print(("client_rate_limit_spec: %d checks"):format(checks))
