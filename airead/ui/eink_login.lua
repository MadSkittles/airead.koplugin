--[[--
墨水屏客户端授权: the QR flow of the e-ink app protocol (airead.lib.eink_client). Shows WeChat's
QR code; the user scans it with the WeChat account of the current login; WeChat's long poll
runs in the login worker (a subprocess) so the UI stays responsive while it waits; on
confirmation the code is exchanged for the e-ink credentials.

EinkLogin:new(host, eink, worker):start(on_done)  -- on_done() after a successful authorization
host: isNetworkOnline(), showOffline(label), showBusy(text), closeBusy(), runOnlineTask(label, fn),
      showInfo(text), showTransientInfo(text, seconds)
]]

local Device = require("device")
local QRMessage = require("ui/widget/qrmessage")
local UIManager = require("ui/uimanager")
local EinkClient = require("airead.lib.eink_client")
local PluginUtil = require("airead.lib.plugin_util")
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

function EinkLogin:start(on_done)
    if not self.host:isNetworkOnline() then
        self.host:showOffline(_("E-ink client authorization"))
        return
    end
    self:cancel()
    local generation = self.generation
    self.on_done = on_done
    self.started_at = os.time()
    self.host:showBusy(_("Getting the authorization QR code…"))
    self.host:runOnlineTask(_("E-ink client authorization"), function()
        local ok, uuid = pcall(self.eink.qr_uuid, self.eink)
        self.host:closeBusy()
        if generation ~= self.generation then return end
        if not ok then
            logger.warn("e-ink QR failed:", short(uuid))
            self.host:showInfo(T(_("E-ink client authorization failed:\n%1"), short(uuid)))
            return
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
                self.host:showTransientInfo(_("Authorization cancelled."), 2)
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
            self.host:showInfo(T(_("E-ink client authorization failed:\n%1"), short(result)))
            return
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
            self.host:showInfo(_("The authorization was not confirmed on the phone."))
        end
    end)
end

function EinkLogin:_finish(code, generation)
    self.host:showBusy(_("Authorizing…"))
    self.host:runOnlineTask(_("E-ink client authorization"), function()
        local ok, result = pcall(self.eink.login, self.eink, code)
        self.host:closeBusy()
        if generation ~= self.generation then return end
        if not ok then
            logger.warn("e-ink login failed:", short(result))
            local message = tostring(result):find("another WeRead account", 1, true)
                and _("Please scan with the same WeChat account as the current login.") or short(result)
            self.host:showInfo(T(_("E-ink client authorization failed:\n%1"), message))
            return
        end
        logger.info("e-ink client authorized")
        local on_done = self.on_done
        self.on_done = nil
        if on_done then on_done() end
    end)
end

return EinkLogin
