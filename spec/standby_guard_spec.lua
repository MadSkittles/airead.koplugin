-- The standby guard keeps long downloads running. On a Kindle it no longer holds the device
-- "active" (preventScreenSaver made the Kindle draw its own clock, Wi-Fi and battery over
-- KOReader): the screen locks as usual and only the deep suspend is cancelled, each time powerd
-- gets ready for it, while a download runs (as 觅阅 does). Messages wait until the device is
-- awake, so nothing appears over the lock screen.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local commands = {}
local real_execute = os.execute
rawset(os, "execute", function(command) commands[#commands + 1] = command return 0 end)
local function ran(fragment)
    for _i, command in ipairs(commands) do
        if command:find(fragment, 1, true) then return true end
    end
    return false
end

local prevented, scheduled = 0, {}
package.preload["ui/uimanager"] = function()
    return {
        preventStandby = function() prevented = prevented + 1 end,
        allowStandby = function() prevented = prevented - 1 end,
        scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end,
    }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
local shared = {}
package.preload["pluginshare"] = function() return shared end
local lipc_calls, lipc_works = {}, true
package.preload["liblipclua"] = function()
    return { init = function()
        if not lipc_works then return nil end
        return {
            set_int_property = function(_self, service, property, value)
                lipc_calls[#lipc_calls + 1] = service .. " " .. property .. " " .. tostring(value)
            end,
            close = function() end,
        }
    end }
end

-- A Kindle: KOReader's own readyToSuspend books the RTC wakeup before the deep suspend.
local suspended = 0
local kindle = {
    isKindle = function() return true end, isKobo = function() return false end,
    isCervantes = function() return false end,
    readyToSuspend = function() suspended = suspended + 1 end,
}
package.loaded["device"] = kindle

local Guard = require("airead.lib.standby_guard")
local token = Guard.acquire()
expect(prevented == 1, "KOReader's standby is held")
expect(not ran("preventScreenSaver"), "the Kindle is no longer held active: " .. table.concat(commands, " | "))

kindle:readyToSuspend(10)
expect(suspended == 0 and lipc_calls[1] == "com.lab126.powerd abortSuspend 1",
    "a download running: the deep suspend is cancelled")
lipc_works = false
kindle:readyToSuspend(10)
expect(suspended == 0 and ran("lipc-set-prop -i com.lab126.powerd abortSuspend 1"), "without liblipclua: the command")

Guard.release(token)
expect(prevented == 0 and not ran("preventScreenSaver"), "released without touching the screensaver flag")
kindle:readyToSuspend(10)
expect(suspended == 1, "no download: the Kindle suspends as usual")

-- Cancelling failed: the Kindle suspends (a download resumes after the wake).
local token2 = Guard.acquire()
rawset(os, "execute", function(command) commands[#commands + 1] = command return 1 end)
kindle:readyToSuspend(10)
expect(suspended == 2, "a failed cancel lets the suspend happen")
rawset(os, "execute", function(command) commands[#commands + 1] = command return 0 end)
Guard.release(token2)

-- At start, a flag an older version may have left set is cleared.
commands = {}
Guard.recover()
expect(ran("preventScreenSaver 0"), "a stale preventScreenSaver flag is cleared at start")

-- Kobo keeps the shared auto-suspend pause.
package.loaded["device"] = {
    isKindle = function() return false end, isKobo = function() return true end,
    isCervantes = function() return false end,
}
local kobo = Guard.acquire()
expect(shared.pause_auto_suspend == true, "Kobo: auto-suspend paused")
Guard.release(kobo)
expect(shared.pause_auto_suspend == false, "Kobo: resumed")

-- Messages wait until the device is awake.
local device = { screen_saver_mode = false }
package.loaded["device"] = device
local shown = 0
Guard.when_awake(function() shown = shown + 1 end)
expect(shown == 1 and #scheduled == 0, "awake: at once")
device.screen_saver_mode = true
scheduled = {}
Guard.when_awake(function() shown = shown + 1 end)
expect(shown == 1 and #scheduled == 1, "locked: later")
table.remove(scheduled, 1)()
expect(shown == 1 and #scheduled == 1, "still locked: still waiting")
device.screen_saver_mode = false
table.remove(scheduled, 1)()
expect(shown == 2, "shown once awake")

rawset(os, "execute", real_execute)
print(("standby_guard_spec: %d checks"):format(checks))
