-- Shared dialog, network-task, and account UI helpers.
local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local logger = require("airead.lib.logger")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")

local Crypto = require("airead.lib.crypto")
local Diagnostics = require("airead.lib.diagnostics")
local ErrorText = require("airead.lib.error_text")
local PluginUtil = require("airead.lib.plugin_util")
local _ = PluginUtil.tr
local T = PluginUtil.T
local log_error = PluginUtil.log_error
local display_error = PluginUtil.display_error
local unpack_args = PluginUtil.unpack_args

local M = {}

--- The web login expired for good (renewing it failed): ask once per login whether to scan the
--- QR code again (觅阅's 重新扫码 / 稍后); once logged in, retry() runs what was interrupted.
--- Logging in again with the same account keeps every book, note and setting
--- (airead.lib.account_data). False when this login was asked about already: the caller shows
--- the error in plain words instead.
function M:offerWeReadRelogin(retry)
    local cookies = self.settings:get("cookies", {})
    cookies = type(cookies) == "table" and cookies or {}
    -- Only a hash of the expired login is kept, never its values.
    local stamp = tostring(Crypto.fnv1a32(tostring(cookies.wr_skey or "") .. "|" .. tostring(cookies.wr_vid or "")))
    if self.settings:get("relogin_asked", nil) == stamp then return false end
    self.settings:set("relogin_asked", stamp)
    self.settings:flush()
    UIManager:show(ConfirmBox:new{
        text = _("Your WeRead login has expired. Scan the QR code again to log in? Your books, notes and settings stay as they are."),
        ok_text = _("Scan again"),
        cancel_text = _("Later"),
        ok_callback = function() self:startLogin(retry) end,
    })
    return true
end

--- 一次扫码登录: the e-ink QR scan makes the whole login (airead.ui.eink_login); on_login runs
--- after it. A failure there offers the web QR login (startWebLogin). Logged out (a first login),
--- a few words come first: what to scan, and the Skills API key it needs, with the web QR login
--- as the other way; scanning again for an expired login goes straight to the QR code.
function M:startLogin(on_login)
    if self.settings:is_cookie_configured() then
        return self:einkLogin():start(on_login, { login = true })
    end
    local dialog
    local function choose(start)
        return function()
            UIManager:close(dialog)
            start()
        end
    end
    dialog = require("ui/widget/buttondialog"):new{
        title = _("Log in with WeChat: scan the QR code shown next and confirm the login on the phone. WeRead then lists this device as an e-ink reader (BOOX) under its login devices.\n\nBefore scanning, get an API key in the WeRead app: Me → Settings → WeRead Skill → Get API Key."),
        title_align = "left",
        buttons = {
            { { text = _("Scan to log in"), callback = choose(function()
                self:einkLogin():start(on_login, { login = true })
            end) } },
            { { text = _("Web QR login"), callback = choose(function() self:startWebLogin(on_login) end) } },
            { { text = _("Cancel"), callback = choose(function() end) } },
        },
    }
    UIManager:show(dialog)
end

--- The web QR login: the fallback when the e-ink login cannot be used (账户管理 → 网页版扫码登录).
function M:startWebLogin(on_login)
    self.qr_login:start(on_login)
end

--- Whether a login was made by scanning (the e-ink login, or the web QR login).
function M:isScanLogin()
    local account = self.settings:get("account", {})
    return type(account) == "table" and (account.login_method == "eink" or account.login_method == "qr")
        and tonumber(account.login_time or 0) > 0
end

--- A failed network task: the relogin question for an expired login, else the error in plain words.
function M:showNetworkFailure(label, err, retry)
    if ErrorText.kind(err) == "login_expired" and self:offerWeReadRelogin(retry) then return end
    self:showInfo(T(_("%1 failed:\n%2"), label, display_error(err)))
end

function M:safeCallback(label, callback)
    return function(...)
        local args = { ... }
        local ok, err = xpcall(function()
            return callback(unpack_args(args))
        end, debug.traceback)
        if not ok then
            self:closeBusy()
            logger.err("action failed:", label, log_error(err))
            self:showInfo(T(_("%1 failed:\n%2"), label, display_error(err)))
        end
    end
end

function M:showInfo(text)
    UIManager:show(InfoMessage:new{
        text = text,
    })
end

function M:showTransientInfo(text, timeout)
    UIManager:show(InfoMessage:new{
        text = text,
        timeout = timeout or 2,
    })
end

function M:showBusy(text)
    self:closeBusy()
    self.busy_message = InfoMessage:new{
        text = text,
        dismissable = false,
    }
    UIManager:show(self.busy_message)
    self:refreshUI()
end

function M:closeBusy()
    if self.busy_message then
        UIManager:close(self.busy_message)
        self.busy_message = nil
        self:refreshUI()
    end
end

function M:refreshUI()
    if UIManager.forceRePaint then
        local ok, err = pcall(function()
            UIManager:forceRePaint()
        end)
        if not ok then
            logger.warn("forceRePaint failed:", log_error(err))
        end
    end
end

function M:showInputDialog(dialog)
    UIManager:show(dialog)
    if dialog.onShowKeyboard then
        local ok, err = pcall(function()
            dialog:onShowKeyboard()
        end)
        if not ok then
            logger.warn("failed to show keyboard:", log_error(err))
        end
    end
end

function M:isNetworkOnline()
    -- The LAN server may be reachable without Internet/DNS connectivity.
    if self.settings and self.settings.mock_endpoint then return self:isNetworkConnected() end
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok or not NetworkMgr or not NetworkMgr.isOnline then
        return true
    end
    local ok_online, online = pcall(function()
        return NetworkMgr:isOnline()
    end)
    if not ok_online then
        logger.warn("network status check failed:", log_error(online))
        return true
    end
    return online == true
end

-- Non-blocking connectivity check (interface link state only). Unlike
-- isNetworkOnline() it never resolves DNS, so it is safe on the UI loop.
function M:isNetworkConnected()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok or not NetworkMgr or not NetworkMgr.isConnected then
        return self.settings and self.settings.mock_endpoint and true or self:isNetworkOnline()
    end
    local ok_connected, connected = pcall(function()
        return NetworkMgr:isConnected()
    end)
    if not ok_connected then
        logger.warn("network link check failed:", log_error(connected))
        return true
    end
    return connected == true
end

function M:showOffline(label)
    self:closeBusy()
    logger.warn("network unavailable:", label)
    self:showInfo(T(_("%1 failed:\n%2"), label, _("No network connection. Please connect Wi-Fi and try again.")))
end

-- An online check that takes this long is written to the diagnostics log even when it passed.
local SLOW_ONLINE_CHECK_SECONDS = 2

--- Whether background work may use the network now, without waiting: the link, then a recent
--- answer of airead.lib.net_probe (its name lookup runs in a child process). A mock server on the
--- LAN has no name to look up: the link decides.
function M:backgroundNetworkReady()
    if not self:isNetworkConnected() then return false end
    if self.settings and self.settings.mock_endpoint then return true end
    return require("airead.lib.net_probe").usable()
end

--- options.silent_offline: no offline notice; options.task: a code for the diagnostics log;
--- options.background: work nobody waits for (sync, checks): it never makes KOReader wait on a
--- name lookup (backgroundNetworkReady) and counts as offline until the network is known usable.
function M:runOnlineTask(label, callback, delay, options)
    local task = options and options.task
    local asked_at = os.time()
    local online
    if options and options.background then
        online = self:backgroundNetworkReady()
    else
        online = self:isNetworkOnline()
    end
    local waited = os.time() - asked_at
    -- The check looks a host name up on KOReader's own thread: a slow one froze the reader.
    if not online or waited >= SLOW_ONLINE_CHECK_SECONDS then
        Diagnostics.record("online_check", { result = online == true, seconds = waited, task = task,
            background = options and options.background or nil })
    end
    if not online then
        if not (options and options.silent_offline) then
            Diagnostics.record("offline_notice", { task = task })
            self:showOffline(label)
        end
        return false
    end
    UIManager:scheduleIn(delay or 0.1, function()
        local ok, err = xpcall(callback, debug.traceback)
        if not ok then
            Diagnostics.record("task_failed", { task = task, kind = ErrorText.kind(err) or "error" })
            self:closeBusy()
            logger.err("network task failed:", label, log_error(err))
            self:showNetworkFailure(label, err, function() self:runOnlineTask(label, callback, delay, options) end)
        end
    end)
    return true
end

function M:runNetworkAction(label, action)
    self:runOnlineTask(label, function()
        local ok, result = pcall(action)
        if ok then
            self:showInfo(result or label)
        else
            logger.err("network action failed:", label, log_error(result))
            self:showNetworkFailure(label, result, function() self:runNetworkAction(label, action) end)
        end
    end)
end

function M:showList(title, items, empty_text, options)
    if not items or #items == 0 then
        self:showInfo(empty_text or _("No items."))
        return
    end
    options = options or {}
    local menu = Menu:new{
        title = title,
        item_table = items,
        is_borderless = true,
        title_bar_fm_style = true,
        items_per_page = options.items_per_page,
        subtitle = options.subtitle,
    }
    UIManager:show(menu)
    if options.initial_page and options.initial_page > 1
        and type(menu.onGotoPage) == "function" then
        UIManager:scheduleIn(0.1, function()
            if menu and type(menu.onGotoPage) == "function" then
                menu:onGotoPage(options.initial_page)
            end
        end)
    end
    return menu
end

function M:requireLogin(require_cookie, require_api_key)
    local missing_cookie = require_cookie and not self.settings:is_cookie_configured()
    local missing_api_key = require_api_key and not self.settings:is_api_configured()
    if not missing_cookie and not missing_api_key then
        return true
    end
    -- Logged out, the login's own words say what is needed (startLogin).
    if self.settings:is_cookie_configured() then
        self:showTransientInfo(_("Please scan the QR code to log in first."), 2)
    end
    UIManager:scheduleIn(0.2, function()
        self:startLogin()
    end)
    return false
end

function M:refreshLoginMenu()
    local menu = self._login_menu_instance
    if menu and type(menu.updateItems) == "function" then
        local ok, err = pcall(function()
            menu:updateItems()
        end)
        if not ok then
            logger.warn("refresh login menu failed:", log_error(err))
        end
    end
    self:refreshUI()
end

function M:renewCookieWithUI()
    if not self:requireLogin(true, false) then
        return
    end
    self:runNetworkAction(_("Renew cookie"), function()
        self.client:renew_cookie()
        logger.info("cookie renewed")
        return _("WeRead cookie renewed.")
    end)
end

function M:showAccountStatus()
    local account = self.settings:get("account", {})
    local account_name = type(account.name) == "string" and account.name or ""
    if account_name == "" then
        account_name = (self.settings:is_cookie_configured() or self.settings:is_api_configured())
            and _("Unknown account") or _("Not logged in")
    end
    local login_method = account.login_method == "eink" and _("QR login")
        or account.login_method == "qr" and _("Web QR login") or _("Unknown")
    local cookie_status = self.settings:is_cookie_configured() and _("configured") or _("missing")
    local api_status = self.settings:is_api_configured() and _("configured") or _("missing")
    local text = T(
        _("Account: %1\nLogin method: %2\nCookie: %3\nOfficial API key: %4\nCache directory:\n%5"),
        account_name,
        login_method,
        cookie_status,
        api_status,
        BD.dirpath(self.settings.cache_dir)
    )
    if not self.settings:is_cookie_configured() then return self:showInfo(text) end
    -- Logged in: scanning again (an expired login, another account) needs no 清除账号数据.
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = _("Scan again"),
        cancel_text = _("Close"),
        ok_callback = function() self:startLogin() end,
    })
end

function M:confirmClearAccount()
    UIManager:show(ConfirmBox:new{
        text = _("Clear WeRead cookie and API key? Cached books will remain."),
        ok_text = _("Clear"),
        ok_callback = self:safeCallback(_("Clear"), function()
            self.qr_login:cancel()
            if self._eink_login then self._eink_login:cancel() end
            self.read_report:stop("account_cleared")
            self.settings:reset_account()
            if self.onAiReadAccountChanged then
                self:onAiReadAccountChanged()
            end
            self:refreshLoginMenu()
            self:showInfo(_("WeRead account data cleared."))
        end),
    })
end

return M
