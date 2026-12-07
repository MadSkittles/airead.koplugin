--[[--
A background worker (a forked child) never writes the settings file: capture() turns its flushes
into nothing and records the auth it renewed; KOReader's own process merges that back only when
its own web auth did not change meanwhile (fingerprint). A login made from the e-ink
authorization (airead.lib.derived_login) renews the e-ink record together with the web cookies:
the record goes back with them. What the child did not change itself (its fork-time copy of the
e-ink record or the account) never goes back, so it cannot overwrite what the parent renewed.
]]

local M = {}

local function table_setting(settings, key)
    local value = settings:get(key, nil)
    return type(value) == "table" and value or nil
end

local function eink_token(settings)
    local eink = table_setting(settings, "eink")
    return eink and tostring(eink.accessToken or "") or ""
end

local function login_method(settings)
    local account = table_setting(settings, "account")
    return account and tostring(account.login_method or "") or ""
end

local function auth_fingerprint(settings)
    if not settings or type(settings.get) ~= "function" then return "" end
    local cookies = settings:get("cookies", {}) or {}
    local keys = {}
    for key in pairs(cookies) do keys[#keys + 1] = tostring(key) end
    table.sort(keys)
    local parts = {}
    for _, key in ipairs(keys) do
        parts[#parts + 1] = key .. "=" .. tostring(cookies[key])
    end
    parts[#parts + 1] = "ticket=" .. tostring(settings:get("wr_ticket", ""))
    parts[#parts + 1] = "wrpa=" .. tostring(settings:get("wr_wrpa", ""))
    -- The e-ink record is not part of it: a derived login renews it together with wr_skey (so the
    -- cookies show the change), and for a web login the parent's e-ink renewal does not conflict
    -- with the child's web cookies (only what the child changed goes back).
    return table.concat(parts, ";")
end

function M.capture(settings)
    local changed = false
    settings.flush = function() end
    local readable = type(settings.get) == "function"
    local eink_before = readable and eink_token(settings) or ""
    local login_before = readable and login_method(settings) or ""
    local update_auth = settings.update_auth
    if type(update_auth) == "function" then
        settings.update_auth = function(object, credentials, options)
            changed = true
            options = options or {}
            options.flush = false
            return update_auth(object, credentials, options)
        end
    end
    return function()
        if not changed or not readable then return nil end
        local auth = {
            cookies = settings:get("cookies", {}),
            wr_ticket = settings:get("wr_ticket", ""),
            wr_wrpa = settings:get("wr_wrpa", ""),
        }
        if eink_token(settings) ~= eink_before then auth.eink = table_setting(settings, "eink") end
        if login_method(settings) ~= login_before then auth.account = table_setting(settings, "account") end
        return auth
    end
end

function M.fingerprint(settings)
    return auth_fingerprint(settings)
end

function M.merge(settings, expected_fingerprint, auth)
    if type(auth) ~= "table" then return false end
    if not settings or type(settings.update_auth) ~= "function" then return false end
    if auth_fingerprint(settings) ~= expected_fingerprint then return false end
    settings:update_auth(auth, { replace_cookies = true })
    return true
end

return M
