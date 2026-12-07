-- WeRead e-ink app protocol (墨水屏客户端授权): QR login, signed /login, authenticated
-- requests and one token renewal. Shapes from the open-source references (觅阅 MiuRead,
-- weread-omni) and scripts/verify_eink_protocol.py (ticket, QR and poll on the real service).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Crypto = require("airead.lib.crypto")
local EinkClient = require("airead.lib.eink_client")

-- Bodies travel as Lua literals here (the client only uses the transport's codec), so the
-- spec runs on plain LuaJIT without a JSON module.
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

-- A scripted transport: each request takes the next response { code, body }.
local requests, responses = {}, {}
local fake_client = {
    request = function(_self, opts)
        requests[#requests + 1] = opts
        local response = table.remove(responses, 1) or { 200, "{}" }
        return response[2], response[1], {}
    end,
    json_encode = function(_self, data) return encode(data) end,
    json_decode = function(_self, text) return decode(text) end,
}
local store = {}
local settings = {
    get = function(_self, key, default) if store[key] == nil then return default end return store[key] end,
    set = function(_self, key, value) store[key] = value end,
    flush = function() end,
}
local function json(value) return encode(value) end
local function last_body() return decode(requests[#requests].body) end
local function header(opts, name)
    for key, value in pairs(opts.headers or {}) do
        if key:lower() == name:lower() then return value end
    end
end

local byte = 0
local eink = EinkClient:new{
    client = fake_client, settings = settings, now = function() return 1795832792 end,
    random_bytes = function(count)
        local out = {}
        for index = 1, count do byte = (byte + 37) % 256 out[index] = string.char(byte) end
        return table.concat(out)
    end,
}

-- QR: ticket, then the WeChat open-platform QR connect.
responses = {
    { 200, json({ signature = "sig/1", timeStamp = "1795832700", expires_in = 7200 }) },
    { 200, json({ errcode = 0, uuid = "uuid-1", appname = "微信读书" }) },
}
expect(eink:qr_uuid() == "uuid-1", "uuid")
expect(requests[1].url == "https://i.weread.qq.com/wxticket?nonceStr=weread" and requests[1].skip_cookie,
    "ticket request without web cookies: " .. tostring(requests[1].url))
expect(header(requests[1], "User-Agent"):find("wr_eink", 1, true) and header(requests[1], "appver"), "e-ink headers")
expect(header(requests[1], "accessToken") == nil, "no token before the login")
local connect = requests[2].url
expect(connect:find("^https://open.weixin.qq.com/connect/sdk/qrconnect%?") and connect:find("appid=wxab9b71ad2b90ff34", 1, true)
    and connect:find("signature=sig%2F1", 1, true) and connect:find("timestamp=1795832700", 1, true), "qrconnect url: " .. connect)
expect(EinkClient.qr_url("uuid-1") == "https://open.weixin.qq.com/connect/confirm?uuid=uuid-1", "QR content")

-- Polling: 408 waiting, 404 scanned, 405 confirmed with the code, 402 expired, others declined.
responses = { { 200, json({ wx_errcode = 408 }) } }
local poll = eink:poll("uuid-1")
expect(poll.state == "waiting" and poll.last == 408, "waiting")
expect(requests[#requests].url == "https://long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid=uuid-1", "poll url")
responses = { { 200, json({ wx_errcode = 404 }) } }
expect(eink:poll("uuid-1", 408).state == "scanned" and requests[#requests].url:find("&last=408", 1, true), "scanned")
responses = { { 200, json({ wx_errcode = 405, wx_code = "code-1" }) } }
local confirmed = eink:poll("uuid-1", 404)
expect(confirmed.state == "confirmed" and confirmed.code == "code-1", "confirmed")
responses = { { 200, json({ wx_errcode = 402 }) } }
expect(eink:poll("uuid-1").state == "expired", "expired")
responses = { { 200, json({ wx_errcode = 403 }) } }
expect(eink:poll("uuid-1").state == "declined", "declined")

-- Login: the signed body, then the credentials are kept.
responses = { { 200, json({ vid = 12345, accessToken = "token-1", refreshToken = "refresh-1", user = { name = "读者" } }) } }
local credentials = eink:login("code-1")
local body = last_body()
expect(requests[#requests].url == "https://i.weread.qq.com/login" and requests[#requests].method == "POST", "login request")
expect(body.code == "code-1" and body.deviceName == "BOOX" and body.deviceType == 3 and body.isFromQrcode == 1
    and body.appFirstInstall == 1 and body.isAutoLogout == 0, "login fields")
expect(body.deviceId:match("^eink334691225%d+$") and #body.deviceId == 13 + 19, "device id: " .. tostring(body.deviceId))
expect(body.installId:match("^eink31%d+$") and #body.installId == 6 + 26, "install id")
expect(body.timestamp == 1795832792000 and body.random >= 1 and body.random <= 999, "timestamp and random")
expect(body.signature == Crypto.sha256_hex("1795832792000" .. body.deviceId .. tostring(body.random)), "login signature")
expect(credentials.vid == "12345" and credentials.accessToken == "token-1" and credentials.name == "读者", "credentials")
expect(store.eink and store.eink.refreshToken == "refresh-1" and store.eink.deviceId == body.deviceId, "kept in settings")
expect(eink:authorized(), "authorized")

-- Requests carry vid + accessToken; an expired token (-2012) is renewed once, then retried.
responses = { { 200, json({ readingTime = 60 }) } }
local value = eink:request("POST", "/weekly/exchange", { isExchangeAward = 0 })
expect(value.readingTime == 60 and header(requests[#requests], "vid") == "12345"
    and header(requests[#requests], "accessToken") == "token-1", "authenticated request")
expect(last_body().isExchangeAward == 0 and requests[#requests].skip_cookie, "JSON body, no web cookies")
local before = #requests
responses = {
    { 200, json({ errCode = -2012, errMsg = "登录超时" }) },
    { 200, json({ vid = 12345, accessToken = "token-2" }) },
    { 200, json({ readingTime = 120 }) },
}
value = eink:request("POST", "/weekly/exchange", { isExchangeAward = 0 })
local refresh = decode(requests[before + 2].body)
expect(requests[before + 2].url == "https://i.weread.qq.com/login" and refresh.refreshToken == "refresh-1"
    and refresh.kickType == 1 and refresh.inBackground == 0 and refresh.deviceId == body.deviceId, "token renewal")
expect(refresh.signature == Crypto.sha256_hex(string.format("%d", refresh.timestamp) .. refresh.deviceId
    .. tostring(refresh.random)), "renewal signature")
expect(value.readingTime == 120 and header(requests[before + 3], "accessToken") == "token-2", "retried with the new token")
expect(store.eink.accessToken == "token-2" and store.eink.refreshToken == "refresh-1", "renewed token kept")
-- A renewal that fails for another reason (rate limit, network) is not retried and changes nothing.
before = #requests
responses = { { 401, json({ errcode = -2012, errmsg = "登录超时" }) }, { 200, json({ errCode = -10102 }) } }
expect(not pcall(eink.request, eink, "POST", "/weekly/exchange", {}) and #requests == before + 2,
    "a failed renewal is not retried again")
responses = { { 401, json({ errcode = -2012 }) }, {} }
expect(not pcall(eink.request, eink, "POST", "/weekly/exchange", {}), "renewal offline")
expect(eink:authorized() and not eink:expired() and store.eink.expired_at == nil, "still authorized")
responses = { { 200, json({ errCode = -10102, errMsg = "请求频率超限" }) } }
before = #requests
local ok_limited, limited = pcall(eink.request, eink, "POST", "/weekly/exchange", {})
expect(not ok_limited and #requests == before + 1 and tostring(limited):find("rate", 1, true), "rate limit: no renewal")
expect(not EinkClient.is_auth_error(limited), "a rate limit is no authorization error")

-- A background worker must not renew (only the parent process writes the settings): no_refresh
-- fails with an authorization error the parent recognizes.
responses = { { 200, json({ errCode = -2012 }) } }
before = #requests
local ok_child, child_err = pcall(eink.request, eink, "POST", "/weekly/exchange", {}, { no_refresh = true })
expect(not ok_child and #requests == before + 1 and EinkClient.is_auth_error(child_err), "no renewal in a worker")
expect(store.eink.accessToken == "token-2", "credentials untouched")

-- The service answers some refusals with HTTP 499 and an errcode in the body: -2041 (verification
-- needed, e.g. a public account's article list) is told apart from other failures.
responses = { { 499, json({ errcode = -2041, errmsg = "-2041" }) } }
local ok_verify, verify_err = pcall(eink.request, eink, "GET", "/mp/chapters", { bookId = "MP_WXS_1" })
expect(not ok_verify and EinkClient.is_verify_error(verify_err) and not EinkClient.is_auth_error(verify_err),
    "HTTP 499 with -2041 is a verification refusal")
responses = { { 500, "oops" } }
local ok_500, err_500 = pcall(eink.request, eink, "GET", "/mp/chapters", {})
expect(not ok_500 and tostring(err_500):find("HTTP 500", 1, true) and not EinkClient.is_verify_error(err_500),
    "other HTTP errors stay plain errors")

-- check(): a light read (GET /config, short timeouts) says whether the authorization still works,
-- renewing an expired token once; nil when it cannot tell (offline, rate limited).
before = #requests
responses = { { 200, json({ synckey = 1 }) } }
expect(eink:check() == true and #requests == before + 1, "valid")
local checked = requests[#requests]
expect(checked.url == "https://i.weread.qq.com/config?synckey=0" and checked.method == "GET"
    and header(checked, "accessToken") == "token-2", "the check reads /config: " .. tostring(checked.url))
expect(type(checked.timeout) == "table" and checked.timeout[1] <= 5 and checked.timeout[2] <= 10, "short timeouts")
responses = { { 401, json({ errcode = -2012, errmsg = "登录超时" }) }, { 200, json({ vid = 12345, accessToken = "token-3" }) },
    { 200, json({ synckey = 1 }) } }
expect(eink:check() == true and store.eink.accessToken == "token-3", "valid after renewing the token")
responses = { {} }
local unknown, why = eink:check()
expect(unknown == nil and why ~= nil and eink:authorized(), "offline: unknown, still authorized")

-- A refused renewal (the service answers HTTP 401 with errcode -2013 鉴权失败 for a revoked or
-- expired authorization; scripts/verify_eink_protocol.py auth-check) marks the authorization
-- expired. The credentials stay (a new scan keeps this device's ids) but nothing is sent with
-- them any more.
before = #requests
responses = { { 401, json({ errcode = -2012, errmsg = "登录超时" }) },
    { 401, json({ errcode = -2013, errmsg = "鉴权失败", errlog = "x" }) } }
local ok_refused, refused = pcall(eink.request, eink, "POST", "/weekly/exchange", {})
expect(not ok_refused and EinkClient.is_auth_error(refused) and #requests == before + 2, "refused renewal")
expect(eink:expired() and not eink:authorized() and store.eink.expired_at == 1795832792, "marked expired")
expect(eink:credentials() and eink:credentials().deviceId == body.deviceId, "the credentials stay")
before = #requests
local ok_after, after_err = pcall(eink.request, eink, "GET", "/config", {})
expect(not ok_after and EinkClient.is_auth_error(after_err) and #requests == before, "nothing sent once expired")
expect(eink:check() == false and #requests == before, "the check knows without asking")

-- A new scan keeps this device's ids (WeRead lists the same BOOX) and clears the mark.
responses = { { 200, json({ vid = 12345, accessToken = "token-4", refreshToken = "refresh-4" }) } }
eink:login("code-4")
local again = last_body()
expect(again.deviceId == body.deviceId and again.installId == body.installId, "same device ids")
expect(eink:authorized() and not eink:expired() and store.eink.expired_at == nil
    and store.eink.accessToken == "token-4", "authorized again")

-- Revoking forgets the credentials on this device.
eink:forget()
expect(not eink:authorized() and store.eink == nil, "forgotten")
expect(not pcall(eink.request, eink, "POST", "/weekly/exchange", {}), "requests need the authorization")

-- The scan must be made with the account of the web login; another account is refused.
store.cookies = { wr_vid = "999" }
responses = { { 200, json({ vid = 12345, accessToken = "token-x", refreshToken = "refresh-x" }) } }
local ok_other, other = pcall(eink.login, eink, "code-2")
expect(not ok_other and tostring(other):find("another", 1, true) and store.eink == nil, "another account is refused")
responses = { { 200, json({ vid = 999, accessToken = "token-y", refreshToken = "refresh-y" }) } }
expect(eink:login("code-3").vid == "999", "the same account is accepted")

-- 一次扫码登录: exchange takes any account and keeps nothing (the login keeps it with the rest);
-- this device's ids stay.
local kept_device = store.eink.deviceId
responses = { { 200, json({ vid = 12345, accessToken = "token-z", refreshToken = "refresh-z", user = { name = "另一位读者" } }) } }
local exchanged = eink:exchange("code-5")
expect(exchanged.vid == "12345" and exchanged.accessToken == "token-z" and exchanged.refreshToken == "refresh-z"
    and exchanged.name == "另一位读者", "credentials of whichever account scanned")
expect(exchanged.deviceId == kept_device and last_body().code == "code-5", "same device, the scanned code")
expect(store.eink.vid == "999" and store.eink.accessToken == "token-y", "nothing kept by exchange")
eink:store(exchanged)
expect(store.eink.vid == "12345" and store.eink.accessToken == "token-z", "kept by store")
print(("eink_client_spec: %d checks"):format(checks))
