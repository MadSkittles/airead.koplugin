-- An expired web session renews by the kind of login: a derived login (一次扫码登录) through the
-- e-ink refresh token, a web login through /web/login/renewal; a web login that can no longer
-- renew moves to the same account's e-ink authorization (no new scan). A child process still
-- leaves the renewal to KOReader's own process.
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
    local noop = function() end
    return { dbg = noop, info = noop, warn = noop, err = noop }
end
package.preload["socketutil"] = function()
    return { set_timeout = function() end, reset_timeout = function() end, table_sink = function() end }
end
package.preload["socket.http"] = function() return { request = function() error("no network in this spec") end } end

local Client = require("airead.lib.client")
local Cookie = require("airead.lib.cookie")
local NetErrors = require("airead.lib.net_errors")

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
local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = copy(item) end
    return out
end

local function new_settings(store)
    local settings = { store = store }
    function settings:get(key, default) if self.store[key] == nil then return default end return self.store[key] end
    function settings:set(key, value) self.store[key] = value end
    function settings:flush() end
    function settings:merge_set_cookie() end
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
        return true
    end
    return settings
end

local EINK = { vid = "900000", accessToken = "tokenAAA", refreshToken = "refresh1", deviceId = "eink334",
    installId = "eink31", authorized_at = 1795800000 }
local function derived()
    return { account = { name = "读者", user_vid = "900000", login_method = "eink" }, api_key = "key",
        cookies = { wr_vid = "900000", wr_skey = "tokenAAA", wr_fp = "1234567890" }, eink = copy(EINK) }
end
local function web(with_eink)
    return { account = { name = "读者", user_vid = "900000", login_method = "qr" }, api_key = "key",
        cookies = { wr_vid = "900000", wr_skey = "webSKEY1", wr_rt = "webRT", wr_fp = "555" },
        eink = with_eink and copy(EINK) or nil }
end

-- A client whose web renewal and e-ink calls are scripted.
local function new_client(store, script)
    local client = Client:new(new_settings(store))
    client.web_renewals, client.eink_calls = 0, 0
    client.post_json = function(_self, url)
        expect(url == "https://weread.qq.com/web/login/renewal", "only the web renewal is posted: " .. tostring(url))
        client.web_renewals = client.web_renewals + 1
        if script.web_error then error(script.web_error, 0) end
        return { succ = 1 }, 200, {}
    end
    client.request = function(_self, opts)
        client.eink_calls = client.eink_calls + 1
        expect(opts.url == "https://i.weread.qq.com/login", "the e-ink renewal: " .. tostring(opts.url))
        if script.eink_status then return "{}", script.eink_status, {} end
        return encode({ vid = 900000, accessToken = script.token or "tokenNEW", refreshToken = "refresh1" }), 200, {}
    end
    client.json_encode = function(_self, data) return encode(data) end
    client.json_decode = function(_self, text) return assert(loadstring("return " .. text))() end
    return client
end

-- A derived login renews through the e-ink refresh token, not /web/login/renewal.
local store = derived()
local client = new_client(store, {})
local answer = client:renew_cookie()
expect(answer.succ == 1 and client.web_renewals == 0 and client.eink_calls == 1, "renewed through the e-ink login")
expect(store.cookies.wr_skey == "tokenNEW" and store.eink.accessToken == "tokenNEW", "the new token in both")

-- An expired session met by a read: renewed that way and the read retried once.
store = derived()
client = new_client(store, { token = "tokenRETRY" })
local reads = 0
local result = client:with_session_retry(function()
    reads = reads + 1
    if reads == 1 then return { errCode = -2012, errMsg = "登录超时" } end
    return { ok = true, skey = store.cookies.wr_skey }
end)
expect(result.ok and result.skey == "tokenRETRY" and reads == 2, "the retried read used the new token")

-- A web login renews as before.
store = web(true)
client = new_client(store, {})
expect(client:renew_cookie().succ == 1 and client.web_renewals == 1 and client.eink_calls == 0, "web renewal")
expect(store.account.login_method == "qr", "still the web login")

-- A web login that can no longer renew moves to the same account's e-ink authorization.
store = web(true)
client = new_client(store, { web_error = "Cookie renewal response did not include succ=1" })
expect(client:renew_cookie().succ == 1 and client.eink_calls == 1, "renewed through the e-ink login instead")
expect(store.account.login_method == "eink" and store.cookies.wr_skey == "tokenNEW" and store.cookies.wr_rt == nil
    and store.cookies.wr_fp == "555", "now the derived login")

-- Without an authorization the refusal stays (the relogin question follows).
store = web(false)
client = new_client(store, { web_error = "Cookie renewal response did not include succ=1" })
local ok, err = pcall(client.renew_cookie, client)
expect(not ok and tostring(err):find("succ=1", 1, true) and store.account.login_method == "qr", "refusal kept")

-- A network failure of the web renewal is not a reason to change the login.
store = web(true)
client = new_client(store, { web_error = "connection refused" })
ok, err = pcall(client.renew_cookie, client)
expect(not ok and tostring(err):find("connection refused", 1, true) and client.eink_calls == 0
    and store.account.login_method == "qr", "a network failure leaves the login as it is")

-- A refused e-ink renewal of a derived login reads as an expired login.
store = derived()
client = new_client(store, { eink_status = 401 })
ok, err = pcall(client.renew_cookie, client)
expect(not ok and require("airead.lib.error_text").kind(err) == "login_expired", "expired login: " .. tostring(err))

-- In a child process the renewal is still left to KOReader's own process.
store = derived()
client = new_client(store, {})
client.renewal_disabled = true
ok, err = pcall(client.renew_cookie, client)
expect(not ok and NetErrors.renewal_needed(err) and client.eink_calls == 0, "left to the parent")

print("client_derived_renewal_spec: " .. checks .. " checks passed")
