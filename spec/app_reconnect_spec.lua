-- Wi-Fi back: everything that waited goes out quietly — other books' progress, queued notes,
-- offline reading time — and the open book's progress is checked if it could not be before
-- (a session started offline no longer stays unverified and loses its reading time).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, _delay, fn) fn() end, nextTick = function(_self, fn) fn() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
local calls = {}
package.preload["airead.lib.net_probe"] = function()
    return { invalidate = function() calls[#calls + 1] = "forget the network" end }
end

local App = require("airead.ui.app_controller")
local host = setmetatable({
    appFlushPendingProgress = function() calls[#calls + 1] = "progress" end,
    syncAllWeReadWrites = function() calls[#calls + 1] = "notes" end,
    startReadingTimeBackfill = function() calls[#calls + 1] = "reading time" end,
    progress_sync = { recheck_if_unverified = function() calls[#calls + 1] = "open book" end },
    -- The reader's top bar shows the Wi-Fi: at once, not at the next page turn.
    chromeWifiChanged = function() calls[#calls + 1] = "top bar" end,
}, { __index = App })
host:onNetworkConnected()
expect(table.concat(calls, ",") == "forget the network,top bar,progress,notes,reading time,open book",
    table.concat(calls, ","))
calls = {}
host:onNetworkDisconnected()
expect(table.concat(calls, ",") == "top bar", "Wi-Fi gone: the top bar shows it (" .. table.concat(calls, ",") .. ")")
print(("app_reconnect_spec: %d checks"):format(checks))
