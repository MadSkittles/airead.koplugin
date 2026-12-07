-- 一次扫码登录: the web login made from the e-ink authorization (wr_vid = vid, wr_skey = accessToken;
-- verified on the real service with scripts/verify_token_reuse.py). The cookies follow every
-- renewal of the e-ink token, an expired web session renews through the e-ink refresh, and a web
-- login that can no longer renew moves to the same account's e-ink authorization.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Cookie = require("airead.lib.cookie")
local DerivedLogin = require("airead.lib.derived_login")
local EinkClient = require("airead.lib.eink_client")
local ErrorText = require("airead.lib.error_text")

local function encode(value)
    if type(value) == "table" then
        local keys, out = {}, {}
        for key in pairs(value) do keys[#keys + 1] = key end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _i, key in ipairs(keys) do out[#out + 1] = "[" .. encode(key) .. "]=" .. encode(value[key]) end
        return "{" .. table.concat(out, ",") .. "}"
    elseif type(value) == "string" then return string.format("%q", value)
    elseif type(value) == "number" and value == math.floor(value) then return string.format("%d", value)
    else return tostring(value) end
end
local function decode(text) return assert(loadstring("return " .. text))() end
local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = copy(item) end
    return out
end

-- Settings with the auth semantics of airead.lib.settings (update_auth merges cookies unless
-- replace_cookies; flushes unless flush = false).
local function new_settings(store)
    local settings = { store = store, flushes = 0 }
    function settings:get(key, default) if self.store[key] == nil then return default end return self.store[key] end
    function settings:set(key, value) self.store[key] = value end
    function settings:flush() self.flushes = self.flushes + 1 end
    function settings:get_device_fingerprint() return "1234567890" end
    function settings:update_auth(credentials, options)
        options = options or {}
        if type(credentials.cookies) == "table" then
            self.store.cookies = options.replace_cookies and copy(credentials.cookies)
                or Cookie.merge(self.store.cookies or {}, credentials.cookies)
        end
        for _i, key in ipairs({ "api_key", "wr_ticket", "wr_wrpa" }) do
            if type(credentials[key]) == "string" then self.store[key] = credentials[key] end
        end
        if type(credentials.account) == "table" then self.store.account = copy(credentials.account) end
        if type(credentials.eink) == "table" then self.store.eink = copy(credentials.eink) end
        if options.flush ~= false then self:flush() end
        return true
    end
    return settings
end

-- A scripted transport for the e-ink client: each request takes the next response { code, body }.
local requests, responses = {}, {}
local function new_client(settings)
    return {
        settings = settings,
        request = function(_self, opts)
            requests[#requests + 1] = opts
            local response = table.remove(responses, 1) or { 200, "{}" }
            return response[2], response[1], {}
        end,
        json_encode = function(_self, data) return encode(data) end,
        json_decode = function(_self, text) return decode(text) end,
    }
end

local EINK = { vid = "900000", accessToken = "tokenAAA", refreshToken = "refresh1", deviceId = "eink334691225001",
    installId = "eink31002", authorized_at = 1795800000 }

-- The cookies of the derived login.
local jar = DerivedLogin.cookies(EINK, "1234567890")
expect(jar.wr_vid == "900000" and jar.wr_skey == "tokenAAA" and jar.wr_ql == "0" and jar.wr_fp == "1234567890",
    "derived cookies")
expect(jar.wr_rt == nil, "no web refresh token in the derived cookies")
expect(Cookie.has_login_cookie(jar), "an 8-character e-ink token counts as the web login")

-- Which login is derived.
local function derived_store()
    return {
        account = { name = "读者", user_vid = "900000", login_method = "eink", login_time = 1795800000 },
        cookies = copy(jar), api_key = "key", eink = copy(EINK),
    }
end
expect(DerivedLogin.active(new_settings(derived_store())), "the e-ink login is derived")
local web_store = derived_store()
web_store.account.login_method = "qr"
expect(not DerivedLogin.active(new_settings(web_store)), "a web login is not derived")
local other_store = derived_store()
other_store.eink.vid = "900001"
expect(not DerivedLogin.active(new_settings(other_store)), "an e-ink record of another account is not this login")
local no_eink = derived_store()
no_eink.eink = nil
expect(not DerivedLogin.active(new_settings(no_eink)), "no e-ink record, no derived login")

-- sync: a derived login takes the new token into the cookies (flushed by the caller).
local settings = new_settings(derived_store())
expect(DerivedLogin.sync(settings, { vid = "900000", accessToken = "tokenBBB" }), "synced")
expect(settings.store.cookies.wr_skey == "tokenBBB" and settings.store.cookies.wr_fp == "1234567890",
    "the new token in the cookies, the rest kept")
expect(settings.flushes == 0, "sync leaves the flush to the caller")
settings = new_settings(web_store)
local web_skey = settings.store.cookies.wr_skey
expect(not DerivedLogin.sync(settings, { vid = "900000", accessToken = "tokenBBB" }) and
    settings.store.cookies.wr_skey == web_skey, "a web login keeps its own cookies")

-- A renewal of the e-ink token (POST /login with the refresh token) keeps the cookies in step.
settings = new_settings(derived_store())
local client = new_client(settings)
local eink = EinkClient:new{ client = client, settings = settings, now = function() return 1795832792 end }
responses = { { 200, encode({ vid = 900000, accessToken = "tokenCCC", refreshToken = "refresh1" }) } }
local renewed = DerivedLogin.renew(client)
expect(type(renewed) == "table" and renewed.succ == 1, "renew answers like a web renewal")
expect(requests[#requests].url == "https://i.weread.qq.com/login" and decode(requests[#requests].body).refreshToken == "refresh1",
    "renewed with the e-ink refresh token")
expect(settings.store.eink.accessToken == "tokenCCC" and settings.store.cookies.wr_skey == "tokenCCC"
    and settings.store.cookies.wr_vid == "900000", "the e-ink record and the cookies hold the new token")
expect(settings.flushes >= 1, "saved")
-- Any other e-ink call that renews (the client's own retry) keeps the cookies in step too.
responses = {
    { 401, "{}" },
    { 200, encode({ vid = 900000, accessToken = "tokenDDD", refreshToken = "refresh1" }) },
    { 200, encode({ succ = 1 }) },
}
eink:request("GET", "/config", { synckey = 0 })
expect(settings.store.cookies.wr_skey == "tokenDDD", "an e-ink renewal elsewhere updates the web cookie")
-- A web login's e-ink authorization renews without touching the web cookies.
settings = new_settings(copy(web_store))
client = new_client(settings)
responses = { { 200, encode({ vid = 900000, accessToken = "tokenEEE", refreshToken = "refresh1" }) } }
EinkClient:new{ client = client, settings = settings }:refresh()
expect(settings.store.eink.accessToken == "tokenEEE" and settings.store.cookies.wr_skey == web_skey,
    "the web login's cookies stay")

-- A refused renewal reads as an expired login (the relogin question), and the record is marked.
settings = new_settings(derived_store())
client = new_client(settings)
responses = { { 401, "{}" } }
local ok, err = pcall(DerivedLogin.renew, client)
expect(not ok and ErrorText.kind(err) == "login_expired", "a refused renewal is an expired login: " .. tostring(err))
expect(settings.store.eink.expired_at ~= nil, "the authorization is marked expired")
-- A rate-limited renewal says to wait (the code travels with the message).
settings = new_settings(derived_store())
client = new_client(settings)
responses = { { 200, encode({ errcode = -2014, errmsg = "请求过于频繁" }) } }
ok, err = pcall(DerivedLogin.renew, client)
expect(not ok and ErrorText.kind(err) == "rate_limited" and settings.store.eink.expired_at == nil,
    "a rate-limited renewal: " .. tostring(err))
-- Other failures stay what they are (no relogin question for a network error).
settings = new_settings(derived_store())
client = new_client(settings)
client.request = function() return nil, nil, nil end
ok, err = pcall(DerivedLogin.renew, client)
expect(not ok and ErrorText.kind(err) ~= "login_expired" and settings.store.eink.expired_at == nil,
    "a network error is not an expired login: " .. tostring(err))

-- adopt: a web login that can no longer renew moves to the same account's e-ink authorization.
local legacy = {
    account = { name = "读者", user_vid = "900000", login_method = "qr", login_time = 1795000000 },
    cookies = { wr_vid = "900000", wr_skey = "webSKEY1", wr_rt = "webRT", wr_fp = "555", wr_ql = "0", wr_gid = "12345" },
    api_key = "key", eink = copy(EINK),
}
settings = new_settings(copy(legacy))
expect(DerivedLogin.adopt(settings), "adopted")
expect(settings.store.account.login_method == "eink" and settings.store.account.user_vid == "900000"
    and settings.store.account.name == "读者", "now the derived login, same account and name")
local cookies = settings.store.cookies
expect(cookies.wr_skey == "tokenAAA" and cookies.wr_vid == "900000" and cookies.wr_fp == "555"
    and cookies.wr_rt == nil and cookies.wr_gid == nil, "derived cookies, the installation's wr_fp kept")
expect(settings.store.api_key == "key" and settings.flushes >= 1, "the API key stays; saved")
expect(DerivedLogin.active(settings), "derived after adopting")
local expired = copy(legacy)
expired.eink.expired_at = 1795830000
expect(not DerivedLogin.adopt(new_settings(expired)), "not with a refused authorization")
local other = copy(legacy)
other.eink.vid = "900001"
expect(not DerivedLogin.adopt(new_settings(other)), "not with another account's authorization")
local none = copy(legacy)
none.eink = nil
expect(not DerivedLogin.adopt(new_settings(none)), "not without an authorization")
expect(not DerivedLogin.adopt(new_settings(derived_store())), "a derived login is not adopted again")

print("derived_login_spec: " .. checks .. " checks passed")
