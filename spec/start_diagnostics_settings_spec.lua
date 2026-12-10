-- The diagnostics log's picture of the install, written when the plugin starts, only reads the
-- settings. KOReader saves a default given to the first read of a key: in 1.2.0-beta.14 it read the
-- progress switches with an empty table as the default, before anything else had read them, so a
-- new install kept {} and synced no progress (both switches are on by default).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local values
-- As KOReader's LuaSettings: a default given to the first read of a key is saved.
local store = {
    readSetting = function(_self, key, default)
        if values[key] == nil and default then values[key] = default end
        return values[key]
    end,
    saveSetting = function(_self, key, value) values[key] = value end,
    delSetting = function(_self, key) values[key] = nil end,
    has = function(_self, key) return values[key] ~= nil end,
    flush = function() end,
}
package.preload["datastorage"] = function()
    return { getFullDataDir = function() return "/data" end, getSettingsDir = function() return "/settings" end }
end
package.preload["luasettings"] = function() return { open = function() return store end } end
package.preload["airead.lib.mock_environment"] = function()
    return { active = function() return { enabled = false } end }
end
package.preload["libs/libkoreader-lfs"] = function()
    return { attributes = function() return "directory" end, mkdir = function() return true end }
end
package.preload["airead.lib.book_store"] = function()
    return { load = function() return {} end, save = function() return true, {} end,
        is_minimal_index = function() return true end, cache_dir = function() return "/cache" end }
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
    local logger = { info = function() end, warn = function() end, err = function() end, dbg = function() end }
    logger.scoped = function() return logger end
    return logger
end
package.preload["airead.lib.background_worker"] = function() return { can_fork = function() return false end } end

local Settings = require("airead.lib.settings")
local Diagnostics = require("airead.lib.diagnostics")
Diagnostics.environment = function(version) return { version = version } end
local App = require("airead.ui.app_controller")
local ProgressSync = require("airead.lib.progress_sync")

-- A new install: nothing saved yet but what the settings set up themselves when they open.
values = { auth_schema_version = Settings.AUTH_SCHEMA_VERSION }
local settings = Settings:new()
local host = setmetatable({ version = "1.2.0", settings = settings }, { __index = App })
local env = host:diagnosticsEnvironment()
expect(env.sync_open == true and env.sync_close == true, "the log shows the switches' defaults: both on")
expect(env.report == "off" and env.auto_update == false and env.channel == "default" and env.login == "none",
    "and the other defaults")
expect(values.sync == nil and values.read_report == nil and values.update == nil and values.account == nil
    and values.open_app_on_start == nil, "nothing is saved")
local config = ProgressSync._config({ settings = settings })
expect(config.pull_on_open == true and config.upload_on_close == true, "a new install syncs progress")

-- What is saved is what the log shows.
values.sync = { pull_on_open = false, upload_on_close = true }
values.update = { auto_check = true, channel = "pre-release" }
env = host:diagnosticsEnvironment()
expect(env.sync_open == false and env.sync_close == true and env.auto_update == true and env.channel == "pre-release",
    "saved settings")

print(("start_diagnostics_settings_spec: %d checks"):format(checks))
