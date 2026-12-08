-- When the web login has expired for good (renewing it failed), the reader is asked once — not
-- shown the raw error — whether to scan the QR code again; after logging in, what was
-- interrupted runs again. The same expired login is not asked about twice (as 觅阅 does).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local shown, infos = {}, {}
package.preload["ui/bidi"] = function() return { dirpath = function(path) return path end } end
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_self, options) return options end }
end
package.preload["ui/widget/buttondialog"] = function()
    return { new = function(_self, options) return options end }
end
package.preload["ui/widget/infomessage"] = function() return {} end
package.preload["ui/widget/menu"] = function() return {} end
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, callback) callback() end,
        show = function(_self, widget) shown[#shown + 1] = widget end,
        close = function() end,
    }
end
package.preload["ui/network/manager"] = function() return { isOnline = function() return true end } end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        T = function(text, ...)
            local values = { ... }
            return (text:gsub("%%(%d)", function(index) return tostring(values[tonumber(index)]) end))
        end,
        log_error = tostring,
        display_error = function(err) return require("airead.lib.error_text").describe(err) end,
        unpack_args = function(args) return unpack(args) end,
    }
end

local Common = require("airead.ui.common")
local values = { cookies = { wr_skey = "XXX-old", wr_vid = "1" } }
local logins = {}
local host = setmetatable({
    settings = {
        get = function(_self, key, default) if values[key] == nil then return default end return values[key] end,
        set = function(_self, key, value) values[key] = value end,
        flush = function() end,
        -- An expired login still has its cookies (scanning again skips the first-login words).
        is_cookie_configured = function() return type(values.cookies) == "table" and values.cookies.wr_skey ~= nil end,
    },
    -- 一次扫码登录: every login question scans the e-ink QR code (the login mode).
    einkLogin = function()
        return { start = function(_self, on_login, opts)
            if opts and opts.login then logins[#logins + 1] = on_login or true end
        end }
    end,
    qr_login = { start = function() error("the web QR login is only the fallback") end },
    showInfo = function(_self, text) infos[#infos + 1] = text end,
    closeBusy = function() end,
}, { __index = Common })

local runs = 0
local function action()
    runs = runs + 1
    if runs == 1 or runs == 3 then error("Cookie renewal response did not include succ=1", 0) end
    return "已同步"
end

-- The login expired: one question instead of the raw error.
host:runNetworkAction("同步", action)
expect(#infos == 0 and #shown == 1, "asked, nothing raw shown")
expect(shown[1].ok_text == "Scan again" and shown[1].cancel_text == "Later", "重新扫码 / 稍后")
expect(shown[1].text:find("expired", 1, true) and not shown[1].text:find("succ=1", 1, true), shown[1].text)
-- 重新扫码: the QR login starts; once logged in, the action runs again.
shown[1].ok_callback()
expect(#logins == 1 and type(logins[1]) == "function", "QR login started with what to resume")
values.cookies = { wr_skey = "XXX-new", wr_vid = "1" }
logins[1]()
expect(runs == 2 and infos[#infos] == "已同步", "the interrupted action ran again")

-- The new login expires too: asked again (a different login).
host:runNetworkAction("同步", action)
expect(#shown == 2, "a new expired login is asked about")
-- 稍后, and it fails again with the same login: no second question, the plain sentence instead.
runs = 2
host:runNetworkAction("同步", action)
expect(#shown == 2, "the same expired login is not asked about twice")
expect(infos[#infos] == "同步 failed:\nYour WeRead login has expired. Scan the QR code again to log in.",
    tostring(infos[#infos]))

-- Other errors: shown in plain words, no question.
host:runNetworkAction("书架", function() error("connection refused", 0) end)
expect(#shown == 2 and infos[#infos] == "书架 failed:\nCould not reach WeRead. Check the network connection.",
    tostring(infos[#infos]))

-- runOnlineTask (the App's loads) asks the same way.
values.cookies = { wr_skey = "XXX-third", wr_vid = "1" }
host:runOnlineTask("书城", function() error("HTTP 401, error_code=-2012", 0) end)
expect(#shown == 3, "an online task asks too")

-- Logging in again does not need 清除账号数据 (which also drops the e-ink authorization): the
-- account status offers 重新扫码 while logged in.
host.settings.is_cookie_configured = function() return true end
host.settings.is_api_configured = function() return true end
host.settings.cache_dir = "/cache"
values.account = { name = "读者", login_method = "qr", login_time = 5 }
logins = {}
host:showAccountStatus()
local status = shown[#shown]
expect(status.ok_text == "Scan again" and status.text:find("读者", 1, true), "account status offers 重新扫码")
expect(status.text:find("Web QR login", 1, true), "a web login says so: " .. status.text)
status.ok_callback()
expect(#logins == 1, "QR login started without clearing the account")
values.account = { name = "读者", login_method = "eink", login_time = 5 }
host:showAccountStatus()
expect(shown[#shown].text:find("Login method: QR login", 1, true), "the e-ink login is the QR login: " .. shown[#shown].text)

-- Logged out, a login starts with a few words on what to scan and what it needs (the Skills API
-- key), and offers the web QR login; the QR code comes after 扫码登录.
host.settings.is_cookie_configured = function() return false end
host.showTransientInfo = function() end
local web_logins = 0
host.qr_login = { start = function() web_logins = web_logins + 1 end }
logins = {}
expect(host:requireLogin(true, false) == false, "not logged in")
local guide = shown[#shown]
expect(#logins == 0 and guide.title and guide.title:find("WeRead Skill", 1, true), "the guide first: "
    .. tostring(guide.title))
expect(guide.buttons[1][1].text == "Scan to log in" and guide.buttons[2][1].text == "Web QR login"
    and guide.buttons[3][1].text == "Cancel", "扫码登录 / 网页版扫码登录 / 取消")
guide.buttons[1][1].callback()
expect(#logins == 1, "the QR code after 扫码登录")
host:startLogin()
shown[#shown].buttons[2][1].callback()
expect(web_logins == 1 and #logins == 1, "or the web QR login")
-- Logged in (an expired login scanned again): straight to the QR code.
host.settings.is_cookie_configured = function() return true end
local before = #shown
host:startLogin()
expect(#logins == 2 and #shown == before, "no guide for scanning again")

print(("relogin_spec: %d checks"):format(checks))
