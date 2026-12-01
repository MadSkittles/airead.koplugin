-- WeRead's answers carry the server's time (HTTP Date): the client keeps the device clock's
-- difference to it ("clock_offset"), which airead.lib.trusted_clock uses to file offline reading
-- by the right hours. It is saved again only when it moves by more than a minute; other hosts'
-- clocks are not trusted.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local responses = {}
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
        if options.sink then options.sink(response.body or "") end
        return 1, response.code, response.headers or {}, response.status
    end }
end
package.preload["airead.lib.protocol"] = function()
    return { USER_AGENT = "spec", urlencode = function(value) return value end }
end

local TrustedClock = require("airead.lib.trusted_clock")
local Client = require("airead.lib.client")
local values, flushes = {}, 0
local client = Client:new({
    get = function(_self, key, default) if values[key] == nil then return default end return values[key] end,
    set = function(_self, key, value) values[key] = value end,
    flush = function() flushes = flushes + 1 end,
    merge_set_cookie = function() end,
})

local real_time = os.time
local device = 1796095534 - 3 * 365 * 86400 -- a clock three years behind
rawset(os, "time", function() return device end)
local function answer(server_time, url)
    responses = { { code = 200, body = "{}", headers = { date = TrustedClock.format(server_time) } } }
    client:request({ url = url or "https://weread.qq.com/web/book/info?bookId=1", skip_cookie = true })
end

answer(1796095534)
expect(values.clock_offset == 1796095534 - device and flushes == 1, "the difference to WeRead's time kept")
answer(1796095534 + 30)
expect(flushes == 1, "under a minute of change: not saved again")
answer(1796095534 + 3600)
expect(values.clock_offset == 1796095534 + 3600 - device and flushes == 2, "a real change is saved")
answer(1796095534 + 99999, "https://mp.weixin.qq.com/s/abc")
expect(values.clock_offset == 1796095534 + 3600 - device, "other hosts' clocks are not used")
responses = { { code = 200, body = "{}", headers = {} } }
client:request({ url = "https://weread.qq.com/web/book/info", skip_cookie = true })
expect(values.clock_offset == 1796095534 + 3600 - device, "no Date header: nothing changes")
rawset(os, "time", real_time)

print(("client_clock_spec: %d checks"):format(checks))
