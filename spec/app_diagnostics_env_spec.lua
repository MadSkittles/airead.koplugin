-- The diagnostics log's picture of an install, written at start and on top of an export: where it
-- runs (platform, whether background work can use child processes), the kind of login and the
-- switches that change what runs; the export adds what waits to be sent and WeRead's cooldown.
-- The network coming and going is written, and its coming back starts the check for UI stalls.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end, nextTick = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.lib.background_worker"] = function() return { can_fork = function() return false end } end

local Diagnostics = require("airead.lib.diagnostics")
Diagnostics.environment = function(version) return { version = version, platform = "android", device = "Phone" } end
local records, watched = {}, {}
Diagnostics.record = function(event, fields) records[#records + 1] = { event = event, fields = fields or {} } end
Diagnostics.watch = function(reason) watched[#watched + 1] = reason end
local RateLimit = require("airead.lib.rate_limit")
RateLimit.until_time = function() return 1120 end
RateLimit.now = function() return 1000 end

local App = require("airead.ui.app_controller")
local values = {
    account = { login_method = "eink" },
    sync = { pull_on_open = true, upload_on_close = false },
    read_report = { enabled = true, mode = "auto" },
    cache = { auto_prefetch_next_chapter = true, prefetch_chapter_count = 10, show_annotations = true },
    update = { auto_check = true, channel = "" },
    open_app_on_start = true,
    pending_write_books = { ["1"] = true, ["2"] = true },
}
local host = setmetatable({
    version = "1.2.0-beta.14",
    settings = {
        get = function(_self, key, default)
            if values[key] == nil then return default end
            return values[key]
        end,
        peek = function(_self, key) return values[key] end,
        is_cookie_configured = function() return true end,
        is_api_configured = function() return true end,
    },
    progress_sync = { pending_count = function() return 3 end },
    library_db = { loadOfflineReading = function() return { {}, {} } end },
}, { __index = App })

local env = host:diagnosticsEnvironment()
expect(env.version == "1.2.0-beta.14" and env.platform == "android" and env.fork == false
    and env.login == "eink", "where it runs and the login")
expect(env.sync_open == true and env.sync_close == false and env.report == "auto" and env.prefetch == 10
    and env.annotations == true and env.open_on_start == true and env.auto_update == true
    and env.channel == "default", "the switches")

local header = host:diagnosticsExportHeader()
expect(header.platform == "android" and header.pending_writes == 2 and header.pending_progress == 3
    and header.backlog == 2 and header.rate_limited_s == 120, "what waits at export time")

-- Logged out: the login says so; switches off read as off.
values.account, values.read_report, values.cache.auto_prefetch_next_chapter = {}, { enabled = false }, false
host.settings.is_cookie_configured = function() return false end
host.settings.is_api_configured = function() return false end
env = host:diagnosticsEnvironment()
expect(env.login == "none" and env.report == "off" and env.prefetch == 0, "logged out, switches off")

host:onNetworkConnected()
host:onNetworkDisconnected()
expect(records[1].event == "network" and records[1].fields.result == "connected"
    and records[2].event == "network" and records[2].fields.result == "disconnected", "the network's changes")
expect(watched[1] == "network", "the network back starts the stall check")

print(("app_diagnostics_env_spec: %d checks"):format(checks))
