-- Woken where the Wi-Fi is gone, the link still looks up for a while and every name lookup on
-- KOReader's thread waits for the resolver: the reader froze. What the network was before a
-- suspend says nothing after it, so the probe's answer is forgotten on suspend and on resume
-- (and when KOReader connects: spec/app_reconnect_spec.lua).
package.path = "./?.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    local quiet = { info = function() end, warn = function() end, err = function() end, dbg = function() end }
    quiet.scoped = function() return quiet end
    return quiet
end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["ui/uimanager"] = function() return { scheduleIn = function() end } end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end, T = function(text) return text end, display_error = tostring,
        file_exists = function() return false end, log_error = tostring,
        reader_open_perf = function() return 0 end,
    }
end
local invalidated = 0
package.preload["airead.lib.net_probe"] = function()
    return { invalidate = function() invalidated = invalidated + 1 end }
end

local Lifecycle = require("airead.lib.reader_lifecycle")
local host = setmetatable({
    progress_sync = {
        on_suspend = function() end,
        on_resume = function() end,
    },
    read_report = { on_suspend = function() end, on_resume = function() end },
}, { __index = Lifecycle })

host:onSuspend()
expect(invalidated == 1, "suspend forgets the network")
host:onResume()
expect(invalidated == 2, "resume too")

print(("wake_network_spec: %d checks"):format(checks))
