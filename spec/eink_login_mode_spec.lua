-- 一次扫码登录: the e-ink QR scan is the login. On confirmation the credentials of whichever account
-- scanned are exchanged, the web login is made from them (wr_vid = vid, wr_skey = accessToken), the
-- name and API key are read with it, and everything is kept together. A failure offers the web QR
-- login instead (not when the account has no API key: the web login would not have one either).
-- Without the login option the flow stays 授权墨水屏客户端 next to a web login.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function template(text, ...)
    local values = { ... }
    return (text:gsub("%%(%d)", function(index) return tostring(values[tonumber(index)]) end))
end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
end
package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = template }
end
package.preload["airead.lib.logger"] = function()
    local function noop() end
    local logger = { dbg = noop, info = noop, warn = noop, err = noop }
    logger.scoped = function() return logger end
    return logger
end
package.loaded["airead.lib.annotation_store"] = { new = function()
    return { clearKinds = function() return true end }
end }
package.preload["ui/widget/qrmessage"] = function()
    return { new = function(_self, args) return args end }
end
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_self, args) args.kind = "confirm" return args end }
end
local queue, shown = {}, {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, fn) queue[#queue + 1] = fn end,
        show = function(_self, widget) shown[#shown + 1] = widget end,
        close = function() end,
    }
end
local function drain()
    for _round = 1, 50 do
        local fn = table.remove(queue, 1)
        if not fn then return end
        fn()
    end
    error("the flow did not settle")
end

local EinkLogin = require("airead.ui.eink_login")

local function new_settings()
    local settings = { values = { data_owner_vid = "900000", books = {} } }
    function settings:get(key, default) if self.values[key] == nil then return default end return self.values[key] end
    function settings:set(key, value) self.values[key] = value end
    function settings:flush() end
    function settings:get_device_fingerprint() return "1234567890" end
    function settings:update_auth(credentials)
        for key, value in pairs(credentials) do self.values[key] = value end
    end
    return settings
end

-- The web reads of the login: user info, then the API key.
local function new_client(answers)
    local client = { requests = {} }
    function client:request(opts)
        self.requests[#self.requests + 1] = opts
        local answer = table.remove(answers, 1) or {}
        return answer, 200, {}
    end
    function client:decode_http_json(body) return body end
    return client
end

local CREDENTIALS = { vid = "900000", accessToken = "tokenAAA", refreshToken = "refresh1", deviceId = "eink334",
    installId = "eink31", name = "墨水屏读者" }
local function new_eink(options)
    options = options or {}
    local eink = { stored = nil, exchanged = 0 }
    function eink:qr_uuid() return "uuid-1" end
    function eink:poll() return { state = "confirmed", code = "code-1" } end
    function eink:exchange(code)
        self.exchanged = self.exchanged + 1
        if options.exchange_error then error(options.exchange_error, 0) end
        expect(code == "code-1", "the confirmed code")
        return CREDENTIALS
    end
    function eink:store(credentials) self.stored = credentials end
    function eink:login() self.legacy = true return CREDENTIALS end
    return eink
end

local function new_host(settings, client)
    local host = { settings = settings, client = client, infos = {}, busy = {}, menu_refreshed = 0, web_logins = 0,
        changed = 0 }
    function host:isNetworkOnline() return true end
    function host:showOffline() end
    function host:showBusy(text) self.busy[#self.busy + 1] = text end
    function host:closeBusy() end
    function host:runOnlineTask(_label, fn) fn() return true end
    function host:showInfo(text) self.infos[#self.infos + 1] = text end
    function host:showTransientInfo() end
    function host:refreshLoginMenu() self.menu_refreshed = self.menu_refreshed + 1 end
    function host:onAiReadAccountChanged() self.changed = self.changed + 1 end
    function host:startWebLogin(on_done) self.web_logins = self.web_logins + 1 self.web_on_done = on_done end
    return host
end

-- The login: exchange, the web login made from the credentials, kept together.
local settings = new_settings()
local client = new_client({ { name = "读者" }, { apikey = "key-1" } })
local host = new_host(settings, client)
local eink = new_eink()
local done = 0
EinkLogin:new(host, eink, nil):start(function() done = done + 1 end, { login = true })
drain()
expect(host.busy[1] == "Getting login QR code..." and host.busy[2] == "Logging in…", "login texts: "
    .. tostring(host.busy[1]) .. " / " .. tostring(host.busy[2]))
local values = settings.values
expect(eink.exchanged == 1 and values.eink == CREDENTIALS and not eink.legacy, "credentials exchanged and kept")
expect(eink.stored == nil, "kept with the rest of the login in one save, not on their own first")
expect(values.cookies.wr_vid == "900000" and values.cookies.wr_skey == "tokenAAA" and values.cookies.wr_fp == "1234567890"
    and values.cookies.wr_rt == nil, "the web login made from the e-ink token")
expect(values.api_key == "key-1" and values.account.login_method == "eink" and values.account.user_vid == "900000"
    and values.account.name == "读者", "API key and account kept")
local first = client.requests[1]
expect(first.url == "https://weread.qq.com/api/userInfo?userVid=900000" and first.skip_cookie
    and first.headers["X-Skey"] == "tokenAAA", "name read with the new session")
expect(client.requests[2].url == "https://weread.qq.com/api/skills/apikeyGet?only_show=1", "API key read")
expect(host.menu_refreshed == 1 and host.changed == 1 and host.infos[1]:find("WeRead login successful", 1, true)
    and host.infos[1]:find("读者", 1, true), "login announced")
expect(done == 1, "what waited for the login runs")

-- No name from the web: the e-ink login's own name.
settings = new_settings()
host = new_host(settings, new_client({ {}, { apikey = "key-1" } }))
EinkLogin:new(host, new_eink(), nil):start(nil, { login = true })
drain()
expect(settings.values.account.name == "墨水屏读者", "the e-ink name when the web has none")

-- A failure offers the web QR login, carrying what waited for the login.
settings = new_settings()
host = new_host(settings, new_client({}))
shown = {}
local waited = function() end
EinkLogin:new(host, new_eink({ exchange_error = "e-ink request failed: HTTP 500" }), nil):start(waited, { login = true })
drain()
local offer = shown[#shown]
expect(offer and offer.kind == "confirm" and offer.text:find("HTTP 500", 1, true) and offer.ok_text == "Use web login",
    "the web login is offered")
expect(settings.values.cookies == nil and settings.values.account == nil, "nothing kept")
offer.ok_callback()
expect(host.web_logins == 1 and host.web_on_done == waited, "the web login takes over the waiting action")

-- No API key: said plainly, no web login offered (it would have no key either).
settings = new_settings()
host = new_host(settings, new_client({ { name = "读者" }, {}, {}, {} }))
shown = {}
local stored_eink = new_eink()
EinkLogin:new(host, stored_eink, nil):start(nil, { login = true })
drain()
expect(#shown == 1 and host.infos[#host.infos]:find("WeRead Skill", 1, true), "the API key message, no offer")
expect(stored_eink.stored == nil and settings.values.eink == nil and settings.values.api_key == nil,
    "nothing kept without an API key")

-- Without the login option: 授权墨水屏客户端 as before.
settings = new_settings()
host = new_host(settings, new_client({}))
local legacy = new_eink()
done = 0
EinkLogin:new(host, legacy, nil):start(function() done = done + 1 end)
drain()
expect(legacy.legacy and legacy.exchanged == 0 and done == 1 and host.busy[1] == "Getting the authorization QR code…",
    "the authorization flow is unchanged")
expect(settings.values.account == nil and host.menu_refreshed == 0, "no login made by the authorization")

print("eink_login_mode_spec: " .. checks .. " checks passed")
