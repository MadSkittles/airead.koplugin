-- On Android the background work runs in child processes as on other devices: KOReader forks
-- there too (cover extraction, cancellable lookups), and the reading-time report always did.
-- Without them the App's covers never downloaded (no worker, no other way), and the open book's
-- progress check, chapter prefetch and other background work ran on KOReader's own thread.
package.path = "./?.lua;" .. package.path
local checks = 0
local function expect(value, message)
    checks = checks + 1
    if not value then error(message or ("check " .. checks .. " failed"), 2) end
end

local forks = 0
package.preload["ffi/util"] = function()
    return {
        isAndroid = function() return true end,
        runInSubProcess = function() forks = forks + 1 return 4242, 7 end,
        isSubProcessDone = function() return false end,
        terminateSubProcess = function() end,
        readAllFromFD = function() return "" end,
        writeToFD = function() end,
        usleep = function() end,
    }
end
package.preload["ffi/posix_h"] = function() return true end
package.preload["ui/uimanager"] = function() return { scheduleIn = function() end } end
package.preload["json"] = function() return { encode = tostring, decode = function() return nil end } end
local temp_dir = "/tmp/airead-android-workers-spec"
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path, field)
            if path == temp_dir then return field and "directory" or { mode = "directory" } end
            return nil
        end,
        mkdir = function() return true end,
    }
end

local BackgroundWorker = require("airead.lib.background_worker")
local worker = BackgroundWorker:new{ temp_dir = temp_dir }
expect(worker:available(), "a background worker can start on Android")

local NetProbe = require("airead.lib.net_probe")
local scheduled = {}
NetProbe.configure{ scheduler = { scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end },
    now = function() return 1000 end }
expect(NetProbe.usable() == false and forks == 1,
    "the network check looks the name up in a child process on Android, without waiting")

print(("android_workers_spec: %d checks"):format(checks))
