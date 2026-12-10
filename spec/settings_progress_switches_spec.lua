-- 1.0.0 had both progress switches (打开时拉取进度, 关闭时上传进度) off by default, and KOReader
-- saves a default into the settings file the first time it is read. 1.1.0 turned them on by
-- default, but the saved table kept them off: books on a device upgraded from 1.0.0 never went
-- to their cloud position. Once, both off becomes both on; one off was a choice and stays.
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
        if values[key] == nil and default ~= nil then values[key] = default end
        return values[key]
    end,
    saveSetting = function(_self, key, value) values[key] = value end,
    delSetting = function(_self, key) values[key] = nil end,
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
local Settings = require("airead.lib.settings")

local function start(sync)
    values = { auth_schema_version = Settings.AUTH_SCHEMA_VERSION, sync = sync }
    return Settings:new()
end

-- Saved by 1.0.0: both off. Turned on, once.
local settings = start({ pull_on_open = false, upload_on_close = false, ask_on_conflict = true,
    upload_interval_minutes = 0 })
expect(settings:get("sync").pull_on_open == true and settings:get("sync").upload_on_close == true, "both on")
expect(settings:get("sync").ask_on_conflict == true and settings:get("sync").upload_interval_minutes == 0,
    "the other sync settings stay")
-- Turned off again afterwards: that is a choice, kept at the next start.
values.sync.pull_on_open, values.sync.upload_on_close = false, false
Settings:new()
expect(values.sync.pull_on_open == false and values.sync.upload_on_close == false, "only once")

-- Only one off: a choice, left alone.
start({ pull_on_open = false, upload_on_close = true })
expect(values.sync.pull_on_open == false and values.sync.upload_on_close == true, "one off stays")
start({ pull_on_open = true, upload_on_close = false })
expect(values.sync.pull_on_open == true and values.sync.upload_on_close == false, "the other one off stays")

-- Nothing saved yet: the defaults (both on) apply.
settings = start(nil)
expect(settings:get("sync").pull_on_open == true and settings:get("sync").upload_on_close == true, "defaults")

-- A new install: the progress sync is the first to read the switches (when a book opens), and
-- what it reads is saved. It read them with an empty table as the default, so a new install kept
-- {} and synced nothing although both switches are on by default.
local ProgressSync = require("airead.lib.progress_sync")
settings = start(nil)
local config = ProgressSync._config({ settings = settings })
expect(config.pull_on_open == true and config.upload_on_close == true, "a new install syncs progress")
expect(values.sync.pull_on_open == true and values.sync.upload_on_close == true, "and keeps the defaults")
-- The App's 阅读设置 page reads them the same way.
package.preload["ui/uimanager"] = function() return { show = function() end, scheduleIn = function() end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
local AppSettings = require("airead.ui.app_settings")
settings = start(nil)
local page = setmetatable({ settings = settings }, { __index = AppSettings })
expect(page:progressPullOn() and page:progressUploadOn(), "the App page shows both on")
expect(values.sync.pull_on_open == true, "and keeps the defaults too")

-- Kept {} by an earlier version (the switches never set): both on, once; other sync settings stay.
start({})
expect(values.sync.pull_on_open == true and values.sync.upload_on_close == true, "an empty table: both on")
start({ upload_interval_minutes = 5 })
expect(values.sync.pull_on_open == true and values.sync.upload_on_close == true
    and values.sync.upload_interval_minutes == 5, "no switch set: both on, the interval stays")
-- A switch set (and the other one shown off since): left as it is.
start({ upload_on_close = false })
expect(values.sync.pull_on_open == nil and values.sync.upload_on_close == false, "one set: left alone")
start({ pull_on_open = true })
expect(values.sync.pull_on_open == true and values.sync.upload_on_close == nil, "the other set: left alone")
-- A new install of 1.2.0-beta.14: both repairs done (nothing to repair yet), then its start's
-- diagnostics saved {} before anything else read the switches. An empty table is never a choice:
-- both on at the next start, whenever it was saved.
values = { auth_schema_version = Settings.AUTH_SCHEMA_VERSION, progress_switches_fixed = true,
    progress_switches_defaulted = true, sync = {} }
settings = Settings:new()
expect(values.sync.pull_on_open == true and values.sync.upload_on_close == true, "a new install of beta.14: both on")
expect(ProgressSync._config({ settings = settings }).pull_on_open == true, "and it syncs progress again")
start({})
values.sync = {}
Settings:new()
expect(values.sync.pull_on_open == true and values.sync.upload_on_close == true, "an empty table saved later: both on")
-- Both turned off since: a choice, kept.
values.sync = { pull_on_open = false, upload_on_close = false }
Settings:new()
expect(values.sync.pull_on_open == false and values.sync.upload_on_close == false, "both off by choice: kept")

print(("settings_progress_switches_spec: %d checks"):format(checks))
