--[[--
WeRead e-ink app protocol (墨水屏客户端授权): what the web login cannot reach, such as the
weekly reading rewards, goes through the WeRead e-ink app's own API (host i.weread.qq.com,
app 2.1.2). The plugin authorizes as one e-ink device ("BOOX") with a second scan of the same
WeChat account; the web login stays as it is.

Login, headers and token renewal follow two open-source clients of the same protocol:
觅阅 MiuRead (AGPL-3.0, miuread/shelf_client.lua) and weread-omni (MIT, src/auth/qrlogin.ts).
The steps before the scan were checked on the real service with
scripts/verify_eink_protocol.py.

  qr_uuid()       GET /wxticket, then WeChat's open-platform QR connect -> uuid
  qr_url(uuid)    the QR content, scanned with WeChat
  poll(uuid)      WeChat long poll: waiting / scanned / confirmed (code) / expired / declined
  login(code)     POST /login (signed with sha256(timestamp .. deviceId .. random)); the
                  credentials { vid, accessToken, refreshToken, deviceId, installId } are kept
                  in the settings key "eink"
  exchange(code)  the same without keeping them, for any account; store(credentials) keeps
                  them (一次扫码登录, airead.lib.derived_login: the web login is made from them)
  request(...)    authenticated call (vid + accessToken headers); an expired token is renewed
                  once (POST /login with the refreshToken) and the call is retried once
  check()         whether the authorization still works (a light GET /config)

A renewal the service refuses (HTTP 401, errcode -2013 鉴权失败: the authorization was revoked
or ran out; scripts/verify_eink_protocol.py auth-check) marks the kept credentials expired
(expired_at): nothing is sent with them any more, and a new scan keeps this device's ids.
]]

local Crypto = require("airead.lib.crypto")
local DerivedLogin = require("airead.lib.derived_login")
local WeRead = require("airead.lib.protocol")

local EinkClient = {}
EinkClient.__index = EinkClient

EinkClient.BASE = "https://i.weread.qq.com"
EinkClient.APP_ID = "wxab9b71ad2b90ff34"
EinkClient.DEVICE_NAME = "BOOX"
local SETTINGS_KEY = "eink"
local QR_SCOPE = "snsapi_userinfo,snsapi_timeline,snsapi_friend"
local HEADERS = {
    baseapi = "30",
    appver = "2.1.2.10245900",
    basever = "2.1.2.10245900",
    osver = "11",
    channelId = "900",
    ["User-Agent"] = "WeRead/2.1.2 WRBrand/Onyx wr_eink Dalvik/2.1.0 (Linux; U; Android 11; BOOX Build/onyx)",
}
-- Session errors that a token renewal fixes; rate limits are never retried.
local AUTH_ERRORS = { [-2011] = true, [-2012] = true }
local RATE_ERRORS = { [-10102] = true, [-2014] = true }
local POLL_TIMEOUT = { 40, 45 }
-- The status check runs while a page waits for it.
local CHECK_TIMEOUT = { 5, 8 }

local function default_random_bytes(count)
    local source = io.open("/dev/urandom", "rb")
    if source then
        local bytes = source:read(count)
        source:close()
        if bytes and #bytes == count then return bytes end
    end
    local out = {}
    for index = 1, count do out[index] = string.char(math.random(0, 255)) end
    return table.concat(out)
end

--- opts = { client (airead.lib.client), settings, now, random_bytes } (the last two for tests)
function EinkClient:new(opts)
    opts = opts or {}
    return setmetatable({
        client = assert(opts.client, "client required"),
        settings = assert(opts.settings, "settings required"),
        now = opts.now or os.time,
        random_bytes = opts.random_bytes or default_random_bytes,
    }, self)
end

function EinkClient.headers(credentials)
    local headers = {}
    for key, value in pairs(HEADERS) do headers[key] = value end
    if credentials then
        headers.vid = tostring(credentials.vid)
        headers.accessToken = credentials.accessToken
    end
    return headers
end

function EinkClient.qr_url(uuid)
    return "https://open.weixin.qq.com/connect/confirm?uuid=" .. WeRead.urlencode(uuid)
end

local function nonempty(value) return type(value) == "string" and value ~= "" end

--- The kept credentials (expired ones too), or nil when this device was never authorized.
function EinkClient:credentials()
    local value = self.settings:get(SETTINGS_KEY, nil)
    if type(value) ~= "table" then return nil end
    if nonempty(value.vid) and nonempty(value.accessToken) and nonempty(value.refreshToken)
        and nonempty(value.deviceId) then
        return value
    end
    return nil
end

--- Authorized and not refused by the service.
function EinkClient:authorized()
    local credentials = self:credentials()
    return credentials ~= nil and credentials.expired_at == nil
end

--- The service refused the authorization (a new scan is needed).
function EinkClient:expired()
    local credentials = self:credentials()
    return credentials ~= nil and credentials.expired_at ~= nil
end

function EinkClient:_mark_expired(current)
    local marked = {}
    for key, value in pairs(current) do marked[key] = value end
    marked.expired_at = math.floor(self.now())
    self.settings:set(SETTINGS_KEY, marked)
    self.settings:flush()
end

--- Forget the authorization on this device (取消授权).
function EinkClient:forget()
    self.settings:set(SETTINGS_KEY, nil)
    self.settings:flush()
end

function EinkClient:_digits(count)
    local bytes = self.random_bytes(count)
    local out = {}
    for index = 1, count do
        -- The first digit stays below 9, like the e-ink app's own ids.
        out[index] = tostring(bytes:byte(index) % (index == 1 and 9 or 10))
    end
    return table.concat(out)
end

function EinkClient:_login_body(device_id)
    local timestamp = math.floor(self.now()) * 1000
    local bytes = self.random_bytes(2)
    local random = (bytes:byte(1) * 256 + bytes:byte(2)) % 999 + 1
    return {
        deviceId = device_id,
        deviceName = EinkClient.DEVICE_NAME,
        deviceType = 3,
        timestamp = timestamp,
        random = random,
        trackId = "",
        signature = Crypto.sha256_hex(string.format("%d", timestamp) .. device_id .. tostring(random)),
    }
end

-- One HTTP call. Returns data, or nil + kind ("auth" | "rate" | "verify" | "error") + message.
function EinkClient:_call(method, url, body, credentials, timeout)
    local headers = EinkClient.headers(credentials)
    local opts = { url = url, method = method, headers = headers, skip_cookie = true, timeout = timeout or { 10, 20 } }
    if body ~= nil then
        opts.body = self.client:json_encode(body)
        headers["Content-Type"] = "application/json; charset=UTF-8"
    end
    local text, code = self.client:request(opts)
    if not code then return nil, "error", "network error" end
    if code == 401 then return nil, "auth", "HTTP 401" end
    local ok, data = pcall(self.client.json_decode, self.client, text)
    if code < 200 or code >= 300 then
        -- Refusals such as -2041 (verification needed) come as HTTP 499 with the code in the body.
        local refused = ok and type(data) == "table" and tonumber(data.errCode or data.errcode)
        if refused == -2041 then return nil, "verify", "HTTP " .. tostring(code) .. " (-2041)" end
        return nil, "error", "HTTP " .. tostring(code) .. (refused and (" (" .. tostring(refused) .. ")") or "")
    end
    if not ok or type(data) ~= "table" then return nil, "error", "invalid response" end
    local errcode = tonumber(data.errCode or data.errcode)
    if errcode and errcode ~= 0 then
        local message = tostring(data.errMsg or data.errmsg or errcode)
        if AUTH_ERRORS[errcode] then return nil, "auth", message end
        -- With the code, so the reader is told to wait or to verify (airead.lib.error_text).
        if RATE_ERRORS[errcode] then return nil, "rate", message .. " (" .. tostring(errcode) .. ")" end
        if errcode == -2041 then return nil, "verify", message .. " (" .. tostring(errcode) .. ")" end
        return nil, "error", message .. " (" .. tostring(errcode) .. ")"
    end
    return data
end

local KIND_TEXT = {
    auth = "e-ink authorization expired",
    rate = "e-ink request rate limited",
    verify = "e-ink request needs verification",
    error = "e-ink request failed",
}

local function fail(kind, message)
    error((KIND_TEXT[kind] or KIND_TEXT.error) .. ": " .. tostring(message or ""), 0)
end

--- Whether an error raised by this client means the authorization expired (renewal needed).
function EinkClient.is_auth_error(err)
    return tostring(err or ""):sub(1, #KIND_TEXT.auth) == KIND_TEXT.auth
end

--- Whether the service refused a request until a verification (-2041) is done.
function EinkClient.is_verify_error(err)
    return tostring(err or ""):sub(1, #KIND_TEXT.verify) == KIND_TEXT.verify
end

--- Steps 1-2 of the login: a WeChat QR id for this authorization.
function EinkClient:qr_uuid()
    local ticket, kind, message = self:_call("GET", EinkClient.BASE .. "/wxticket?nonceStr=weread")
    if not ticket then fail(kind, message) end
    if not nonempty(ticket.signature) or ticket.timeStamp == nil then fail("error", "no QR ticket") end
    local url = "https://open.weixin.qq.com/connect/sdk/qrconnect?appid=" .. EinkClient.APP_ID
        .. "&noncestr=weread&timestamp=" .. WeRead.urlencode(tostring(ticket.timeStamp))
        .. "&scope=" .. WeRead.urlencode(QR_SCOPE)
        .. "&signature=" .. WeRead.urlencode(ticket.signature)
    local connect
    connect, kind, message = self:_call("GET", url)
    if not connect then fail(kind, message) end
    if tonumber(connect.errcode) ~= 0 or not nonempty(connect.uuid) then fail("error", "no QR code from WeChat") end
    return connect.uuid
end

--- One WeChat long poll: { state = "waiting" | "scanned" | "confirmed" | "expired" | "declined",
-- code (confirmed), last (pass back to the next poll) }.
function EinkClient:poll(uuid, last)
    local url = "https://long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid=" .. WeRead.urlencode(uuid)
    if last then url = url .. "&last=" .. WeRead.urlencode(tostring(last)) end
    local data, kind, message = self:_call("GET", url, nil, nil, POLL_TIMEOUT)
    if not data then fail(kind, message) end
    local code = tonumber(data.wx_errcode)
    if code == 405 then
        if not nonempty(data.wx_code) then fail("error", "WeChat confirmed without a code") end
        return { state = "confirmed", code = data.wx_code }
    elseif code == 408 then
        return { state = "waiting", last = code }
    elseif code == 404 then
        return { state = "scanned", last = code }
    elseif code == 402 then
        return { state = "expired" }
    end
    return { state = "declined" }
end

function EinkClient:_web_vid()
    local cookies = self.settings:get("cookies", {})
    local vid = type(cookies) == "table" and cookies.wr_vid
    return vid ~= nil and tostring(vid) ~= "" and tostring(vid) or nil
end

function EinkClient:_credentials(data, device_id, install_id, previous)
    local vid = data.vid ~= nil and tostring(data.vid) or (previous and previous.vid)
    local refresh = data.refreshToken or (previous and previous.refreshToken)
    if not nonempty(vid) or not nonempty(data.accessToken) or not nonempty(refresh) then
        fail("error", "the login returned incomplete credentials")
    end
    local user = type(data.user) == "table" and data.user or {}
    return {
        vid = vid,
        accessToken = data.accessToken,
        refreshToken = refresh,
        deviceId = device_id,
        installId = install_id,
        name = nonempty(user.name) and user.name or (previous and previous.name) or nil,
        authorized_at = previous and previous.authorized_at or math.floor(self.now()),
    }
end

--- Keep credentials as this device's authorization. A web login derived from it (一次扫码登录,
-- airead.lib.derived_login) takes the token into its cookies in the same save.
function EinkClient:store(credentials)
    self.settings:set(SETTINGS_KEY, credentials)
    DerivedLogin.sync(self.settings, credentials)
    self.settings:flush()
    return credentials
end

--- Step 4 without keeping anything: exchange WeChat's code for this device's e-ink credentials,
-- of whichever account scanned (一次扫码登录 keeps them with the login). A device authorized
-- before keeps its ids, as 觅阅 does: WeRead lists the same device.
function EinkClient:exchange(code)
    local kept = self:credentials()
    local device_id = kept and kept.deviceId or ("eink334691225" .. self:_digits(19))
    local install_id = kept and nonempty(kept.installId) and kept.installId or ("eink31" .. self:_digits(26))
    local body = self:_login_body(device_id)
    body.code = code
    body.appFirstInstall = 1
    body.installId = install_id
    body.isAutoLogout = 0
    body.isFromQrcode = 1
    local data, kind, message = self:_call("POST", EinkClient.BASE .. "/login", body)
    if not data then fail(kind, message) end
    return self:_credentials(data, device_id, install_id, nil)
end

--- Step 4 of 授权墨水屏客户端 next to a web login: the credentials, of the same account as the web
-- login, kept.
function EinkClient:login(code)
    local credentials = self:exchange(code)
    local web_vid = self:_web_vid()
    if web_vid and credentials.vid ~= web_vid then
        fail("error", "scanned with another WeRead account than the current login")
    end
    return self:store(credentials)
end

--- Renew the access token with the refresh token (once per failed call).
function EinkClient:refresh()
    local current = self:credentials()
    if not current then fail("auth", "not authorized") end
    if current.expired_at then fail("auth", "refused by the service, scan again") end
    local body = self:_login_body(current.deviceId)
    body.refreshToken = current.refreshToken
    body.inBackground = 0
    body.kickType = 1
    body.refCgi = ""
    local data, kind, message = self:_call("POST", EinkClient.BASE .. "/login", body)
    if not data then
        -- Refused (not offline or rate limited): the authorization is gone until a new scan.
        if kind == "auth" then self:_mark_expired(current) end
        fail(kind, message)
    end
    if data.vid ~= nil and tostring(data.vid) ~= current.vid then fail("error", "renewal returned another account") end
    return self:store(self:_credentials(data, current.deviceId, current.installId, current))
end

local function query_string(params)
    local keys, parts = {}, {}
    for key in pairs(params) do keys[#keys + 1] = key end
    table.sort(keys)
    for _i, key in ipairs(keys) do
        parts[#parts + 1] = WeRead.urlencode(key) .. "=" .. WeRead.urlencode(tostring(params[key]))
    end
    return table.concat(parts, "&")
end

--- An authenticated call to the e-ink API: GET with `params` as the query, POST with a JSON body.
-- opts.no_refresh: on an expired authorization fail (EinkClient.is_auth_error) instead of renewing;
-- for background workers, which must not write the settings. opts.timeout: { connect, total }.
function EinkClient:request(method, path, params, opts)
    local credentials = self:credentials()
    if not credentials then fail("auth", "not authorized") end
    if credentials.expired_at then fail("auth", "refused by the service, scan again") end
    local url, body = EinkClient.BASE .. path, nil
    if method == "GET" then
        if params and next(params) then url = url .. "?" .. query_string(params) end
    else
        body = params or {}
    end
    local timeout = opts and opts.timeout
    local data, kind, message = self:_call(method, url, body, credentials, timeout)
    if not data and kind == "auth" and not (opts and opts.no_refresh) then
        credentials = self:refresh()
        data, kind, message = self:_call(method, url, body, credentials, timeout)
    end
    if not data then fail(kind, message) end
    return data
end

--- Whether the authorization still works, asked with a light read (GET /config; an expired token
-- is renewed once): true; false when the service refused it (now marked expired); nil and the
-- error when that could not be told (offline, rate limited, ...).
function EinkClient:check()
    if not self:authorized() then return false end
    local ok, err = pcall(self.request, self, "GET", "/config", { synckey = 0 }, { timeout = CHECK_TIMEOUT })
    if ok then return true end
    if self:expired() then return false end
    return nil, err
end

return EinkClient
