-- Shared standby guard for long-running plugin jobs.
--
-- KOReader's UIManager API is the public coordination point and is always
-- used. Some platforms do not implement Device:setAutoStandby, however, so
-- retain the platform fallback that actually blocks their native suspend
-- mechanism. The module-level counter makes the fallback safe when book and
-- annotation downloads overlap.
--
-- Kindle (as 觅阅 does): the device is not held "active" any more. With
-- powerd's preventScreenSaver set, the Kindle drew its own clock, Wi-Fi and
-- battery over KOReader every minute. Now the screen locks as usual during a
-- long download, and only the deep suspend that would stop it is cancelled,
-- each time powerd gets ready for it. Messages wait until the device is awake
-- (Guard.when_awake), so nothing appears over the lock screen.

local UIManager = require("ui/uimanager")
local logger = require("airead.lib.logger")

local Guard = {}
local active_count = 0

-- How often a message waiting for the device to wake checks again.
local AWAKE_POLL_SECONDS = 2

local function platform_services()
    return require("device"), require("pluginshare")
end

--- Cancel the deep suspend powerd is about to start (it then stays on the lock screen).
local function abort_kindle_suspend()
    local ok_lipc, lipc = pcall(require, "liblipclua")
    if ok_lipc and type(lipc) == "table" and type(lipc.init) == "function" then
        local ok_handle, handle = pcall(lipc.init, "com.github.koreader.airead.hold")
        if ok_handle and handle then
            local ok = pcall(handle.set_int_property, handle, "com.lab126.powerd", "abortSuspend", 1)
            pcall(handle.close, handle)
            if ok then return true end
        end
    end
    local result = os.execute("lipc-set-prop -i com.lab126.powerd abortSuspend 1")
    return result == 0 or result == true
end

--- Wrap the Kindle's readyToSuspend once: while a job runs, cancel the deep suspend and skip
-- KOReader's suspend bookkeeping for this cycle (no suspend happens); otherwise, or when the
-- cancel fails, the Kindle suspends as usual (downloads resume after the wake).
local function hold_kindle_awake(Device)
    if Device.__airead_suspend_hold or type(Device.readyToSuspend) ~= "function" then return end
    local original = Device.readyToSuspend
    Device.readyToSuspend = function(self, ...)
        if active_count > 0 then
            local cancelled = abort_kindle_suspend()
            logger.info("standby guard: deep suspend", cancelled and "cancelled" or "not cancelled",
                "while a download runs")
            if cancelled then return false end
        end
        return original(self, ...)
    end
    Device.__airead_suspend_hold = true
end

local function prevent_platform_standby()
    local Device, PluginShare = platform_services()
    if Device:isKindle() then
        hold_kindle_awake(Device)
    end
    if Device:isCervantes() or Device:isKobo() then
        PluginShare.pause_auto_suspend = true
    end
end

local function allow_platform_standby()
    local Device, PluginShare = platform_services()
    if Device:isCervantes() or Device:isKobo() then
        PluginShare.pause_auto_suspend = false
    end
end

function Guard.acquire()
    local token = { active = true }
    active_count = active_count + 1
    UIManager:preventStandby()
    if active_count == 1 then prevent_platform_standby() end
    return token
end

function Guard.release(token)
    if not token or not token.active then return false end
    token.active = false
    if active_count <= 0 then return false end
    active_count = active_count - 1
    UIManager:allowStandby()
    if active_count == 0 then allow_platform_standby() end
    return true
end

function Guard.recover()
    -- Earlier versions set preventScreenSaver during downloads, and powerd keeps it if
    -- KOReader is killed: clear it once at start. Other platforms use an in-process shared flag
    -- that may belong to another component.
    local Device = require("device")
    if active_count == 0 and Device:isKindle() then
        os.execute("lipc-set-prop com.lab126.powerd preventScreenSaver 0")
    end
end

--- Run `fn` now, or once the device is awake again when it shows its lock screen: a message,
--- a question or an opened book must not appear over the lock screen.
function Guard.when_awake(fn)
    local ok, Device = pcall(require, "device")
    if not (ok and type(Device) == "table" and Device.screen_saver_mode) then return fn() end
    local function retry()
        if Device.screen_saver_mode then
            UIManager:scheduleIn(AWAKE_POLL_SECONDS, retry)
            return
        end
        fn()
    end
    UIManager:scheduleIn(AWAKE_POLL_SECONDS, retry)
end

return Guard
