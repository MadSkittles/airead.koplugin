-- The end of a login, shared by the web QR login and 一次扫码登录: the account name and the Skills
-- API key read with the new session (Cookie plus X-Vid / X-Skey), then kept together; a previous
-- account's queued data and e-ink authorization do not stay with another account.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.lib.logger"] = function()
    local function noop() end
    local logger = { dbg = noop, info = noop, warn = noop, err = noop }
    logger.scoped = function() return logger end
    return logger
end
package.loaded["airead.lib.annotation_store"] = { new = function()
    return { clearKinds = function() return true end }
end }

local LoginFinish = require("airead.lib.login_finish")

local function header(opts, name)
    for key, value in pairs(opts.headers or {}) do
        if key:lower() == name:lower() then return value end
    end
end

-- request_json(url, opts, stage): the next scripted answer { data, headers } or an error text.
local function scripted(answers)
    local calls = {}
    local function request_json(url, opts, stage)
        calls[#calls + 1] = { url = url, opts = opts, stage = stage }
        local answer = table.remove(answers, 1)
        if type(answer) == "string" then error(answer, 0) end
        return answer[1], answer[2] or {}
    end
    return request_json, calls
end

-- details: user info, then the API key, both with the session's cookies and headers.
local request_json, calls = scripted({
    { { name = "读者" }, { ["set-cookie"] = "wr_name=reader; Path=/" } },
    { { apikey = "key-1" } },
})
local found = LoginFinish.details(request_json, { wr_vid = "900000", wr_skey = "tokenAAA", wr_fp = "123" },
    "900000", "tokenAAA", function() end)
expect(found.name == "读者" and found.api_key == "key-1", "name and API key")
expect(calls[1].url == "https://weread.qq.com/api/userInfo?userVid=900000"
    and calls[2].url == "https://weread.qq.com/api/skills/apikeyGet?only_show=1", "the two reads")
expect(header(calls[1].opts, "X-Vid") == "900000" and header(calls[1].opts, "X-Skey") == "tokenAAA"
    and header(calls[1].opts, "Cookie"):find("wr_skey=" .. "tokenAAA", 1, true), "the session's headers and cookies")
expect(found.cookies.wr_name == "reader" and found.cookies.wr_skey == "tokenAAA", "answer cookies merged in")
expect(header(calls[2].opts, "Cookie"):find("wr_name=reader", 1, true), "later reads carry them")

-- A session not accepted yet (HTTP 401) is tried again, up to three times.
request_json, calls = scripted({ "userInfo failed: HTTP 401", { { name = "读者" } }, { { apikey = "key-2" } } })
found = LoginFinish.details(request_json, { wr_vid = "1", wr_skey = "tokenAAA" }, "1", "tokenAAA", function() end)
expect(found.api_key == "key-2" and #calls == 3, "retried after HTTP 401")
request_json = scripted({ "userInfo failed: HTTP 500" })
local ok, err = pcall(LoginFinish.details, request_json, {}, "1", "tokenAAA", function() end)
expect(not ok and tostring(err):find("HTTP 500", 1, true), "other failures are not retried")

-- No API key after three reads: the account has not enabled WeRead Skill.
request_json = scripted({ { { name = "读者" } }, { {} }, { {} }, { {} } })
ok, err = pcall(LoginFinish.details, request_json, {}, "1", "tokenAAA", function() end)
expect(not ok and tostring(err):find("WeRead Skill", 1, true), "the API key message: " .. tostring(err))

-- save: the credentials and the account in one update; the previous account's data is dropped.
local function new_settings(values)
    local settings = { values = values, updates = {} }
    function settings:get(key, default) if self.values[key] == nil then return default end return self.values[key] end
    function settings:set(key, value) self.values[key] = value end
    function settings:flush() end
    function settings:update_auth(credentials, options)
        self.updates[#self.updates + 1] = { credentials = credentials, options = options }
        for key, value in pairs(credentials) do self.values[key] = value end
    end
    return settings
end
local changed = 0
local host = { onAiReadAccountChanged = function() changed = changed + 1 end }
local settings = new_settings({ data_owner_vid = "800000", pending_write_books = { ["7"] = true }, books = {},
    eink = { vid = "800000", accessToken = "old" } })
local account = { name = "读者", user_vid = "900000", login_method = "qr", login_time = 1795800000 }
LoginFinish.save(settings, host, { cookies = { wr_vid = "900000", wr_skey = "web" }, api_key = "key-1", account = account })
local update = settings.updates[1]
expect(update.options.replace_cookies and update.credentials.api_key == "key-1" and update.credentials.wr_ticket == ""
    and update.credentials.wr_wrpa == "" and update.credentials.account.user_vid == "900000", "one auth update")
expect(settings.values.eink == nil, "another account's e-ink authorization is forgotten")
expect(settings.values.data_owner_vid == "900000" and next(settings.values.pending_write_books) == nil,
    "the previous account's queued data is dropped")
expect(changed == 1, "the account change is announced")
-- The same account's authorization stays next to a web login.
settings = new_settings({ data_owner_vid = "900000", books = {}, eink = { vid = "900000", accessToken = "kept" } })
LoginFinish.save(settings, host, { cookies = {}, api_key = "key-1", account = account })
expect(settings.values.eink and settings.values.eink.accessToken == "kept", "the same account's authorization stays")
-- The e-ink login keeps its own record in the same single save as the rest.
settings = new_settings({ data_owner_vid = "800000", books = {}, eink = { vid = "800000", accessToken = "old" } })
local eink_account = { name = "读者", user_vid = "900000", login_method = "eink", login_time = 1795800000 }
LoginFinish.save(settings, host, { cookies = { wr_vid = "900000" }, api_key = "key-1", account = eink_account,
    eink = { vid = "900000", accessToken = "new" } })
expect(#settings.updates == 1 and settings.updates[1].credentials.eink.accessToken == "new"
    and settings.values.eink.accessToken == "new", "one save with the new record")

print("login_finish_spec: " .. checks .. " checks passed")
