--[[--
The QR flow of the e-ink app protocol (airead.lib.eink_client). Shows WeChat's QR code; WeChat's
long poll runs in the login worker (a subprocess) so the UI stays responsive while it waits; on
confirmation the code is exchanged for the e-ink credentials. Two uses:

- 一次扫码登录 (opts.login): the login itself, of whichever account scans. The web login is made
  from the credentials (airead.lib.derived_login), the name and the Skills API key are read with
  it (airead.lib.login_finish), and everything is kept together. A failure offers the web QR login.
- 授权墨水屏客户端 (no opts): next to a web login, scanned with the same WeChat account.

EinkLogin:new(host, eink, worker):start(on_done, opts)  -- on_done() after success
host: isNetworkOnline(), showOffline(label), showBusy(text), closeBusy(), runOnlineTask(label, fn),
      showInfo(text), showTransientInfo(text, seconds); for the login also settings, client,
      refreshLoginMenu(), startWebLogin(on_done), onAiReadAccountChanged()
]]

local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local DerivedLogin = require("airead.lib.derived_login")
local EinkClient = require("airead.lib.eink_client")
local LoginFinish = require("airead.lib.login_finish")
local PluginUtil = require("airead.lib.plugin_util")
local QRMessage = require("ui/widget/qrmessage")
local UIManager = require("ui/uimanager")
local logger = require("airead.lib.logger")

local _ = PluginUtil.tr
local T = PluginUtil.T

local SESSION_SECONDS = 300
local WORKER_TIMEOUT_SECONDS = 60

local EinkLogin = {}
EinkLogin.__index = EinkLogin

function EinkLogin:new(host, eink, worker)
    return setmetatable({ host = host, eink = eink, worker = worker, generation = 0 }, self)
end

local function short(err)
    local text = tostring(err or ""):gsub("[%c]+", " ")
    return #text > 200 and (text:sub(1, 200) .. "...") or text
end

function EinkLogin:_close_dialog()
    local dialog = self.dialog
    self.dialog = nil
    if dialog then
        self.closing = true
        UIManager:close(dialog)
        self.closing = false
    end
end

function EinkLogin:cancel()
    self.generation = self.generation + 1
    if self.poll_request and self.worker then pcall(self.worker.cancel, self.worker, self.poll_request, "cancelled") end
    self.poll_request = nil
    self:_close_dialog()
end

function EinkLogin:_label()
    return self.login and _("QR login") or _("E-ink client authorization")
end

--- A failure, in words. The login offers the web QR login instead (with what waited for the
-- login), unless the account has no API key: the web login would have none either.
function EinkLogin:_failed(err)
    if not self.login then
        return self.host:showInfo(T(_("E-ink client authorization failed:\n%1"), short(err)))
    end
    if LoginFinish.is_missing_api_key(err) then return self.host:showInfo(tostring(err)) end
    local on_done = self.on_done
    self.on_done = nil
    UIManager:show(ConfirmBox:new{
        text = T(_("QR login failed:\n%1"), short(err)) .. "\n\n"
            .. _("You can log in with the web QR code instead (without the weekly rewards, removing books and WeChat articles)."),
        ok_text = _("Use web login"),
        cancel_text = _("Close"),
        ok_callback = function() self.host:startWebLogin(on_done) end,
    })
end

--- opts.login: 一次扫码登录 (see the module comment); otherwise 授权墨水屏客户端.
function EinkLogin:start(on_done, opts)
    self.login = opts ~= nil and opts.login == true
    if not self.host:isNetworkOnline() then
        self.host:showOffline(self:_label())
        return
    end
    self:cancel()
    local generation = self.generation
    self.on_done = on_done
    self.started_at = os.time()
    self.host:showBusy(self.login and _("Getting login QR code...") or _("Getting the authorization QR code…"))
    self.host:runOnlineTask(self:_label(), function()
        local ok, uuid = pcall(self.eink.qr_uuid, self.eink)
        self.host:closeBusy()
        if generation ~= self.generation then return end
        if not ok then
            logger.warn("e-ink QR failed:", short(uuid))
            return self:_failed(uuid)
        end
        self:_show_qr(uuid, generation)
    end)
end

function EinkLogin:_show_qr(uuid, generation)
    local size = math.floor(math.min(Device.screen:getWidth(), Device.screen:getHeight()) * 0.72)
    local dialog
    dialog = QRMessage:new{
        text = EinkClient.qr_url(uuid),
        width = size,
        height = size,
        scale_factor = 0.9,
        dismiss_callback = function()
            if self.dialog == dialog then self.dialog = nil end
            if not self.closing and generation == self.generation then
                self:cancel()
                self.host:showTransientInfo(self.login and _("QR login cancelled.") or _("Authorization cancelled."), 2)
            end
        end,
    }
    self.dialog = dialog
    UIManager:scheduleIn(0.2, function()
        if generation == self.generation and self.dialog == dialog then UIManager:show(dialog) end
    end)
    UIManager:scheduleIn(0.5, function()
        if generation == self.generation then self:_poll(uuid, nil, generation) end
    end)
end

-- One long poll in the worker (in this process when the worker cannot start).
function EinkLogin:_request_poll(uuid, last, on_result)
    local worker = self.worker
    if worker and worker.available and worker:available() then
        local launched = false
        local started, request
        started, request = worker:start{
            kind = "eink_login_poll",
            queue = true,
            replace_active = true,
            timeout = WORKER_TIMEOUT_SECONDS,
            task = function() return self.eink:poll(uuid, last) end,
            on_done = function(result)
                if not launched then return end
                if self.poll_request == request then self.poll_request = nil end
                if type(result) == "table" and result.ok and type(result.value) == "table" then
                    on_result(true, result.value)
                else
                    on_result(false, type(result) == "table" and result.error or "poll failed")
                end
            end,
        }
        if started then
            launched = true
            self.poll_request = request
            return
        end
    end
    on_result(pcall(self.eink.poll, self.eink, uuid, last))
end

function EinkLogin:_poll(uuid, last, generation)
    if os.time() - (self.started_at or os.time()) > SESSION_SECONDS then
        self:cancel()
        self.host:showInfo(_("The QR code has expired. Please try again."))
        return
    end
    self:_request_poll(uuid, last, function(ok, result)
        if generation ~= self.generation then return end
        if not ok then
            if tostring(result):lower():find("timeout", 1, true) then
                UIManager:scheduleIn(0.5, function()
                    if generation == self.generation then self:_poll(uuid, last, generation) end
                end)
                return
            end
            self:cancel()
            return self:_failed(result)
        end
        if result.state == "waiting" or result.state == "scanned" then
            UIManager:scheduleIn(0.5, function()
                if generation == self.generation then self:_poll(uuid, result.last, generation) end
            end)
        elseif result.state == "confirmed" then
            self:_close_dialog()
            self:_finish(result.code, generation)
        elseif result.state == "expired" then
            self:cancel()
            self.host:showInfo(_("The QR code has expired. Please try again."))
        else
            self:cancel()
            self.host:showInfo(self.login and _("The login was not confirmed on the phone.")
                or _("The authorization was not confirmed on the phone."))
        end
    end)
end

--- 一次扫码登录 after the confirmation: the credentials, the web login made from them, its name
-- and API key, kept together (nothing is kept when any step fails). Returns the account.
function EinkLogin:_log_in(code, generation)
    local host = self.host
    local credentials = self.eink:exchange(code)
    local cookies = DerivedLogin.cookies(credentials, host.settings:get_device_fingerprint())
    local found = LoginFinish.details(LoginFinish.json_requester(host.client), cookies, credentials.vid,
        credentials.accessToken)
    if generation ~= self.generation then error("login cancelled", 0) end
    local account = {
        name = found.name ~= "" and found.name or credentials.name or "",
        user_vid = credentials.vid,
        login_method = "eink",
        login_time = os.time(),
    }
    LoginFinish.save(host.settings, host, { cookies = found.cookies, api_key = found.api_key, account = account,
        eink = credentials })
    return account
end

function EinkLogin:_finish(code, generation)
    self.host:showBusy(self.login and _("Logging in…") or _("Authorizing…"))
    self.host:runOnlineTask(self:_label(), function()
        local ok, result
        if self.login then
            ok, result = pcall(self._log_in, self, code, generation)
        else
            ok, result = pcall(self.eink.login, self.eink, code)
        end
        self.host:closeBusy()
        if generation ~= self.generation then return end
        if not ok then
            logger.warn("e-ink login failed:", short(result))
            if not self.login and tostring(result):find("another WeRead account", 1, true) then
                return self.host:showInfo(T(_("E-ink client authorization failed:\n%1"),
                    _("Please scan with the same WeChat account as the current login.")))
            end
            return self:_failed(result)
        end
        local on_done = self.on_done
        self.on_done = nil
        if not self.login then
            logger.info("e-ink client authorized")
            if on_done then on_done() end
            return
        end
        logger.info("e-ink login completed")
        self.host:refreshLoginMenu()
        -- After the App, if it showed, came back for the new account (the next tick).
        UIManager:scheduleIn(0.3, function()
            self.host:showInfo(T(_("WeRead login successful.\n\nAccount: %1\nCookie: %2\nOfficial API key: %3"),
                result.name ~= "" and result.name or _("Unknown account"), _("configured"), _("configured")))
        end)
        if on_done then UIManager:scheduleIn(0.5, on_done) end
    end)
end

return EinkLogin
