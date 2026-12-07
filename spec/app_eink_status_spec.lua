-- 墨水屏客户端授权 status: the account page checks it quietly with the service; an authorization
-- the service refused shows as expired, and the e-ink features ask for a new scan (then carry on)
-- instead of showing the error.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local shown = {}
package.preload["ui/uimanager"] = function()
    return { show = function(_self, widget) shown[#shown + 1] = widget end, close = function() end,
        scheduleIn = function() end, nextTick = function() end }
end
local function widget_module(kind)
    return function()
        return { new = function(_self, args) args.kind = kind return args end }
    end
end
package.preload["ui/widget/confirmbox"] = widget_module("confirm")
package.preload["ui/widget/buttondialog"] = widget_module("dialog")
package.preload["airead.ui.app.widgets"] = function() return { toast = function() end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end

local App = require("airead.ui.app_controller")

local EXPIRED = "e-ink authorization expired: HTTP 401"
local state = "authorized" -- "none" | "authorized" | "expired"
local check_calls, failing = 0, false
local eink = {
    authorized = function() return state == "authorized" end,
    expired = function() return state == "expired" end,
    credentials = function() return state ~= "none" and { authorized_at = 1795832792 } or nil end,
    check = function()
        check_calls = check_calls + 1
        return true
    end,
    request = function(_self, _method, path)
        if failing then
            -- The renewal was refused: the client marks the authorization expired.
            state = "expired"
            error(EXPIRED, 0)
        end
        if path == "/weekly/exchange" then
            return { readingTime = 600, readingDay = 2, readtimeAwards = {}, readdayAwards = {} }
        end
        return { succ = 1 }
    end,
}
local scans = 0
local values = {}
local host = setmetatable({
    settings = {
        is_api_configured = function() return false end,
        get = function(_self, key, default) if values[key] == nil then return default end return values[key] end,
    },
    runOnlineTask = function(_self, _label, task) task() return true end,
    fetchAppAccountData = function() return {} end,
    einkClient = function() return eink end,
    einkLogin = function()
        return { start = function(_self, on_done)
            scans = scans + 1
            state = "authorized"
            failing = false
            on_done()
        end }
    end,
    showBusy = function() end,
    closeBusy = function() end,
}, { __index = App })

-- The account page row.
expect(host:appEinkSubtitle() == "Authorized · %1", host:appEinkSubtitle())
state = "expired"
expect(host:appEinkSubtitle() == "Expired · scan again to authorize", host:appEinkSubtitle())
state = "none"
expect(host:appEinkSubtitle() == "Not authorized · for rewards, removing books and WeChat articles",
    host:appEinkSubtitle())

-- Opening the account page checks the authorization with the service (only when it is there).
state = "authorized"
local account
host:loadAppAccount(function(value) account = value end)
expect(account and check_calls == 1, "checked when the account page loads")
state = "expired"
host:loadAppAccount(function() end)
state = "none"
host:loadAppAccount(function() end)
expect(check_calls == 1, "no check without a working authorization")

-- An expired authorization says so when it is asked for again.
state = "expired"
host:showAppEinkAuthorization(nil, "The weekly reading rewards need the e-ink client authorization.")
local prompt = shown[#shown]
expect(prompt.kind == "confirm" and prompt.text:find("^The e%-ink client authorization has expired%."),
    "the prompt says it expired: " .. tostring(prompt.text))
expect(prompt.ok_text == "Scan to authorize", "scan again")
-- The new scan keeps this device: no word of a device added to WeRead's login devices.
expect(prompt.text:find("Please scan with the same WeChat account as the current login.", 1, true)
    and not prompt.text:find("BOOX", 1, true), "same account, no new device: " .. tostring(prompt.text))

-- A feature that finds the authorization refused asks for a new scan, then tries again.
state, failing = "authorized", true
local results = {}
local before = #shown
host:loadAppRewards(function(model, err) results[#results + 1] = { model = model, err = err } end)
expect(#results == 1 and results[1].model == nil, "the page learns the load failed")
expect(#shown == before + 1 and shown[#shown].kind == "confirm"
    and shown[#shown].text:find("^The e%-ink client authorization has expired%."), "asks for a new scan")
shown[#shown].ok_callback()
expect(scans == 1 and #results == 2 and results[2].model ~= nil, "after the scan the rewards load again")

-- Other failures keep their message and ask for nothing.
state, failing = "authorized", false
eink.request = function() error("e-ink request failed: HTTP 500", 0) end
before = #shown
host:loadAppRewards(function() end)
expect(#shown == before, "a server error does not ask for a scan")
expect(host:appEinkExpiredAfter("e-ink request failed: HTTP 500") == nil, "not an authorization failure")
state = "expired"
expect(host:appEinkExpiredAfter(EXPIRED) ~= nil, "an authorization failure once expired")

-- 移出书架 stops at the first refusal and asks for a new scan; the selection is kept for the retry.
state, failing = "authorized", true
local sent, finished = 0, nil
eink.request = function(_self, _method, path)
    sent = sent + 1
    if failing then
        state = "expired"
        error(EXPIRED, 0)
    end
    return { succ = 1 }
end
host.fetchAndCacheShelf = function() return { books = {}, archives = {} } end
host.applyShelfSnapshot = function() end
before = #shown
host:appRemoveBooksFromShelf({ { bookId = "1" }, { bookId = "2" } }, function(removed, failed)
    finished = { removed, failed }
end)
expect(sent == 1 and finished == nil, "stops at the first refusal, without a result")
expect(#shown == before + 1 and shown[#shown].text:find("^The e%-ink client authorization has expired%."),
    "asks for a new scan")
shown[#shown].ok_callback()
expect(sent == 3 and finished and finished[1] == 2 and finished[2] == 0, "after the scan both books are removed")
expect(host:appShowsEinkAuthorization(), "a web login has its authorization row")

-- 一次扫码登录: the authorization is the login itself. No separate row; a refusal asks to log in
-- again (the login scan) and then carries on; while it works, a feature just goes on.
values.account = { login_method = "eink", user_vid = "900000" }
values.eink = { vid = "900000" }
expect(not host:appShowsEinkAuthorization(), "no authorization row with the e-ink login")
local logins, authorization_scans = 0, scans
host.startLogin = function(_self, on_login)
    logins = logins + 1
    state, failing = "authorized", false
    if on_login then on_login() end
end
eink.request = function()
    if failing then
        state = "expired"
        error(EXPIRED, 0)
    end
    return { readingTime = 600, readingDay = 2, readtimeAwards = {}, readdayAwards = {} }
end
state, failing = "authorized", true
local loaded = 0
before = #shown
host:loadAppRewards(function(model) if model then loaded = loaded + 1 end end)
local ask = shown[#shown]
expect(#shown == before + 1 and ask.ok_text == "Scan again" and ask.text:find("login has expired", 1, true),
    "asks to log in again: " .. tostring(ask.text))
expect(host:appEinkExpiredAfter(EXPIRED) == "Your WeRead login has expired. Scan the QR code again to log in.",
    "the page says the login expired")
ask.ok_callback()
expect(logins == 1 and loaded == 1 and scans == authorization_scans,
    "logged in again with the login scan (not the authorization scan), then the rewards load")
local went_on = false
host:showAppEinkAuthorization(function() went_on = true end)
expect(went_on and logins == 1 and #shown == before + 2, "no question while the login works")
print(("app_eink_status_spec: %d checks"):format(checks))
