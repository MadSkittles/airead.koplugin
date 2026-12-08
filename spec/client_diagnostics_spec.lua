-- Failed WeRead requests and rate limits go to the diagnostics log (airead.lib.diagnostics): the
-- API's name, the status and WeRead's error code only, never the address with its query, the
-- answer or credentials. Successful requests are not written. The name keeps only the words of
-- a WeRead API path: a book's reader id, an article's id or a picture's file name is left out
-- (they tell what was read), and its other hosts (pictures) are named by the host only.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local responses = {}
-- The time a stubbed request takes (response.ms), on the diagnostics clock.
local fake_clock = { ms = 0 }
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
        local response = table.remove(responses, 1) or { code = 200, body = "{}" }
        if response.ms then fake_clock.ms = fake_clock.ms + response.ms end
        if response.raise then return nil, response.raise end
        if options.sink then options.sink(response.body or "") end
        return 1, response.code, response.headers or {}, response.status
    end }
end
package.preload["airead.lib.protocol"] = function()
    return { USER_AGENT = "spec", urlencode = function(value) return value end }
end

local Diagnostics = require("airead.lib.diagnostics")
local recorded = {}
Diagnostics.record = function(event, fields) recorded[#recorded + 1] = { event = event, fields = fields } end
local RateLimit = require("airead.lib.rate_limit")
RateLimit.configure(nil)
local Client = require("airead.lib.client")
local client = Client:new({ get = function(_self, _key, default) return default end, merge_set_cookie = function() end })

responses = { { code = 200, body = '{"ok":1}' } }
client:request({ url = "https://weread.qq.com/web/book/info?bookId=123", skip_cookie = true })
expect(#recorded == 0, "a successful request is not written")

responses = { { code = 401, body = '{"errCode":-2012,"errMsg":"登录超时"}' } }
client:request({ url = "https://weread.qq.com/web/book/chapter/e_0?x=1", method = "POST", body = "{}", skip_cookie = true })
expect(recorded[1].event == "http_failed" and recorded[1].fields.api == "web.book.chapter.e_0"
    and recorded[1].fields.status == 401
    and recorded[1].fields.errcode == -2012, "a failed request: its API, status and code")

responses = { { code = 200, body = "{}" } }
client:request({ url = "https://i.weread.qq.com/api/agent/gateway", method = "POST", body = "{}", skip_cookie = true,
    diagnostic_api = "/shelf/sync" })
expect(#recorded == 1, "a gateway success is not written")
responses = { { code = 500, body = "" } }
client:request({ url = "https://i.weread.qq.com/api/agent/gateway", method = "POST", body = "{}", skip_cookie = true,
    diagnostic_api = "/shelf/sync" })
expect(recorded[2].fields.api == "shelf.sync" and recorded[2].fields.status == 500, "the gateway API's name")

responses = { { raise = "timeout" } }
client:request({ url = "https://weread.qq.com/web/book/chapter/e_1", skip_cookie = true })
expect(recorded[3].event == "http_failed" and recorded[3].fields.api == "web.book.chapter.e_1"
    and recorded[3].fields.kind == "timeout",
    "no answer: the kind of failure")

responses = { { code = 429, headers = { ["retry-after"] = "120" }, body = "" } }
client:request({ url = "https://weread.qq.com/web/book/info", skip_cookie = true })
local limited
for _i, item in ipairs(recorded) do if item.event == "rate_limited" then limited = item end end
expect(limited and limited.fields.seconds == 120, "a rate limit and how long")
RateLimit.configure(nil) -- the cooldown is over

local function api_of(url)
    responses = { { code = 500, body = "" } }
    client:request({ url = url, skip_cookie = true })
    return recorded[#recorded].fields.api
end
expect(api_of("https://weread.qq.com/web/reader/0123456789abcdef0123456") == "web.reader", "no reader id")
expect(api_of("https://weread.qq.com/web/mp/reader/fedcba9876543210fedcba98") == "web.mp.reader", "no article id")
expect(api_of("https://cdn.weread.qq.com/weread/cover/52/Example/t9_Example.jpg") == "cdn.weread.qq.com",
    "WeRead's other hosts: the host, no picture names")
local before = #recorded
responses = { { code = 500, body = "" } }
client:request({ url = "https://mp.weixin.qq.com/s/AbCdEfGhIjKlMnOpQrStUv", skip_cookie = true })
expect(#recorded == before, "requests to other services are not written")

-- A request on KOReader's own thread that takes two seconds or more held the reader that long:
-- its API and milliseconds are written (answered or not), and a stall meanwhile names it.
Diagnostics.now_ms = function() return fake_clock.ms end
recorded = {}
responses = { { code = 200, body = "{}", ms = 3000 } }
client:request({ url = "https://i.weread.qq.com/api/agent/gateway", method = "POST", body = "{}", skip_cookie = true,
    diagnostic_api = "/shelf/sync" })
expect(#recorded == 1 and recorded[1].event == "http_slow" and recorded[1].fields.api == "shelf.sync"
    and recorded[1].fields.ms == 3000, "a slow request on KOReader's thread")
responses = { { code = 200, body = "{}", ms = 300 } }
client:request({ url = "https://weread.qq.com/web/book/info", skip_cookie = true })
expect(#recorded == 1, "a quick one is not written")
responses = { { code = 200, body = "", ms = 2500 } }
client:request({ url = "https://mp.weixin.qq.com/s/AbCdEfGhIjKlMnOpQrStUv", skip_cookie = true })
expect(recorded[2] and recorded[2].event == "http_slow" and recorded[2].fields.api == "other"
    and recorded[2].fields.ms == 2500, "another service's slow request: written without its name")

print(("client_diagnostics_spec: %d checks"):format(checks))
