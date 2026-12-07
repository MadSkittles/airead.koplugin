--[[--
一次扫码登录: the web login made from the e-ink authorization. The e-ink app's access token is
accepted by weread.qq.com as the web session (wr_vid = vid, wr_skey = accessToken): progress,
chapter content, the reading-time report and the Skills API key all work with it, and it lasts
as long as on the e-ink host (about 1.5 h; scripts/verify_token_reuse.py, 2026-12-07). The web
token is not accepted the other way round, so the e-ink login is the one kept.

A derived login (account.login_method "eink") keeps cookies.wr_vid / wr_skey equal to the e-ink
record's vid / accessToken: every renewal of the e-ink token (POST /login with the refresh token,
airead.lib.eink_client) updates them, and an expired web session renews through it instead of
/web/login/renewal. Renewing while the token is still valid returns the same token, and the
refresh token does not change, so renewals in two processes agree.
]]

local DerivedLogin = {}

local function nonempty(value) return type(value) == "string" and value ~= "" end

local function table_setting(settings, key)
    local value = settings:get(key, nil)
    return type(value) == "table" and value or nil
end

--- The web cookies of a derived login: the e-ink account and token, and this installation's
--- device fingerprint (wr_fp). No wr_rt: the session renews through the e-ink refresh token.
function DerivedLogin.cookies(credentials, fingerprint)
    return {
        wr_vid = tostring(credentials.vid),
        wr_skey = credentials.accessToken,
        wr_ql = "0",
        wr_fp = fingerprint,
    }
end

--- Whether the web login is derived from this device's e-ink authorization.
function DerivedLogin.active(settings)
    local account, eink = table_setting(settings, "account") or {}, table_setting(settings, "eink")
    return account.login_method == "eink" and eink ~= nil and nonempty(tostring(eink.vid or ""))
        and tostring(eink.vid) == tostring(account.user_vid or "")
end

--- A derived login takes a renewed e-ink token into its cookies; the caller flushes. False for a
--- web login (its own cookies stay).
function DerivedLogin.sync(settings, credentials)
    if not DerivedLogin.active(settings) then return false end
    settings:update_auth({ cookies = { wr_vid = tostring(credentials.vid), wr_skey = credentials.accessToken } },
        { flush = false })
    return true
end

--- A web login (QR) that can no longer renew moves to the same account's e-ink authorization:
--- derived cookies (keeping the installation's wr_fp), login_method "eink". False when there is
--- no usable authorization of that account.
function DerivedLogin.adopt(settings)
    local account, eink = table_setting(settings, "account") or {}, table_setting(settings, "eink")
    if account.login_method ~= "qr" or not eink or eink.expired_at ~= nil then return false end
    if not (nonempty(eink.accessToken) and nonempty(eink.refreshToken)) then return false end
    local cookies = table_setting(settings, "cookies") or {}
    local vid = tostring(account.user_vid or cookies.wr_vid or "")
    if vid == "" or tostring(eink.vid) ~= vid then return false end
    local fingerprint = cookies.wr_fp
    if not nonempty(fingerprint) and settings.get_device_fingerprint then
        fingerprint = settings:get_device_fingerprint()
    end
    local updated = {}
    for key, value in pairs(account) do updated[key] = value end
    updated.login_method, updated.user_vid = "eink", vid
    settings:update_auth({ cookies = DerivedLogin.cookies(eink, fingerprint), account = updated },
        { replace_cookies = true })
    return true
end

--- Renew the web session of a derived login: renew the e-ink token (the record and the cookies
--- follow). A refusal reads as an expired web login (the relogin question); other failures stay
--- as they are. Answers like a web renewal.
function DerivedLogin.renew(client)
    local EinkClient = require("airead.lib.eink_client")
    local eink = EinkClient:new{ client = client, settings = client.settings }
    local ok, err = pcall(eink.refresh, eink)
    if not ok then
        if EinkClient.is_auth_error(err) then
            error("Cookie renewal failed: the e-ink login was refused (-2012)", 0)
        end
        error(err, 0)
    end
    return { succ = 1 }
end

return DerivedLogin
