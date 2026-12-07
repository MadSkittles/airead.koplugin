--[[--
The end of a login, shared by the web QR login (airead.lib.qr_login) and 一次扫码登录
(airead.ui.eink_login): with the new session (its cookies, plus the X-Vid / X-Skey headers the
web client sends) read the account name and the Skills API key, then keep them together. What a
previous account left waiting is dropped (airead.lib.account_data), and so is its e-ink
authorization: kept, it would claim rewards or remove books for that other account.
]]

local Cookie = require("airead.lib.cookie")
local I18n = require("airead.lib.i18n")
local WeRead = require("airead.lib.protocol")

local function _(text) return I18n.tr(text) end

local LoginFinish = {}

local BASE_URL = "https://weread.qq.com"
local SKILLS_PAGE_URL = BASE_URL .. "/r/weread-skills"
LoginFinish.USER_INFO_URL = BASE_URL .. "/api/userInfo"
LoginFinish.API_KEY_URL = BASE_URL .. "/api/skills/apikeyGet?only_show=1"

local function header_value(headers, name)
    if type(headers) ~= "table" then return nil end
    local target = name:lower()
    for key, value in pairs(headers) do
        if type(key) == "string" and key:lower() == target then return value end
    end
    return nil
end

local function default_sleep(seconds)
    local ok_socket, socket = pcall(require, "socket")
    if ok_socket and socket.sleep then socket.sleep(seconds) end
end

--- One read with the new session; HTTP 401 (the session not accepted yet, right after the scan)
--- is tried again, up to three times. request_json(url, opts, stage) -> data, headers, raising on
--- failure (QRLogin:_request_json). Returns the data and the cookies with the answer's merged in.
function LoginFinish.authenticated_get(request_json, url, cookies, vid, token, stage, sleep)
    sleep = sleep or default_sleep
    for attempt = 1, 3 do
        local ok, data, response_headers, transport_error = pcall(request_json, url, {
            method = "GET",
            timeout = { 10, 20 },
            headers = {
                ["Accept"] = "application/json, text/plain, */*",
                ["Referer"] = SKILLS_PAGE_URL,
                ["Cookie"] = Cookie.to_header(cookies),
                ["X-Vid"] = vid,
                ["X-Skey"] = token,
            },
        }, stage)
        -- No answer at all (the connection failed): not a missing API key.
        if ok and data == nil then error(stage .. " failed: " .. tostring(transport_error or "no answer"), 0) end
        if ok then
            local set_cookie = header_value(response_headers, "set-cookie")
            if set_cookie then cookies = Cookie.merge_set_cookie(cookies or {}, set_cookie) end
            return data, cookies
        end
        if not tostring(data):find("HTTP 401", 1, true) or attempt == 3 then error(data, 0) end
        sleep(0.5)
    end
end

--- request_json for details() through the plugin's client: a GET without the saved cookies (the
--- new session's are in the headers), raising on HTTP errors; nil and the reason when nothing
--- answered (like QRLogin:_request_json).
function LoginFinish.json_requester(client)
    return function(url, opts, stage)
        opts.url = url
        opts.skip_cookie = true
        local text, code, headers, status = client:request(opts)
        if not code then return nil, headers, status or "request failed" end
        if code < 200 or code >= 300 then error(tostring(stage) .. " failed: HTTP " .. tostring(code), 0) end
        local data = client:decode_http_json(text, { method = opts.method or "GET", url = url, code = code,
            headers = headers })
        if type(data) ~= "table" then error("WeRead returned an invalid JSON response", 0) end
        return data, headers
    end
end

local function no_api_key_text()
    return _("No official API key was returned. This account has not enabled WeRead Skill.\n\nOpen WeRead app → Me → Settings → WeRead Skill → Get API Key, then scan again.")
end

--- Whether a login failed because the account has no Skills API key (another way of logging in
--- would not help).
function LoginFinish.is_missing_api_key(err)
    return tostring(err) == no_api_key_text()
end

--- The account name and the Skills API key of a new session: { name, api_key, cookies }. No API
--- key (the account has not enabled WeRead Skill) raises the message that says where to get one.
function LoginFinish.details(request_json, cookies, vid, token, sleep)
    sleep = sleep or default_sleep
    local user_info
    user_info, cookies = LoginFinish.authenticated_get(request_json,
        LoginFinish.USER_INFO_URL .. "?userVid=" .. WeRead.urlencode(vid), cookies, vid, token, "userInfo", sleep)
    local api_key = ""
    for attempt = 1, 3 do
        local api_result
        api_result, cookies = LoginFinish.authenticated_get(request_json, LoginFinish.API_KEY_URL, cookies, vid,
            token, "apikeyGet", sleep)
        api_key = type(api_result) == "table" and type(api_result.apikey) == "string" and api_result.apikey or ""
        if api_key ~= "" then break end
        if attempt < 3 then sleep(0.5) end
    end
    if api_key == "" then error(no_api_key_text(), 0) end
    return {
        name = type(user_info) == "table" and type(user_info.name) == "string" and user_info.name or "",
        api_key = api_key,
        cookies = cookies,
    }
end

--- Keep a completed login in one save (never half kept): login = { cookies, api_key, account =
--- { name, user_vid, login_method, login_time }, eink (the e-ink login's own record) }. Without
--- an e-ink record, one of another account is forgotten. host:onAiReadAccountChanged() closes
--- what showed the previous account.
function LoginFinish.save(settings, host, login)
    local vid = tostring(login.account.user_vid)
    local auth = {
        cookies = login.cookies,
        api_key = login.api_key,
        wr_ticket = "",
        wr_wrpa = "",
        account = login.account,
    }
    if type(login.eink) == "table" then
        auth.eink = login.eink
    else
        local eink = settings:get("eink", nil)
        if type(eink) == "table" and tostring(eink.vid or "") ~= vid then settings:set("eink", nil) end
    end
    settings:update_auth(auth, { replace_cookies = true })
    -- What waits to be sent belongs to the account that made it: another account drops it.
    require("airead.lib.account_data").claim(settings, vid)
    if host and host.onAiReadAccountChanged then host:onAiReadAccountChanged() end
end

return LoginFinish
