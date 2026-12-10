-- Entry-point smoke test. All KOReader services are replaced with deterministic
-- fakes, while main.lua and the composition helper remain real.

package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then
        error(message or ("check " .. checks .. " failed"))
    end
end

local old_namespace_sentinel = {}
for _, module_name in ipairs({
    "lib.client",
    "lib.downloader",
    "lib.settings",
    "ui.common",
    "ui.menu",
}) do
    package.loaded[module_name] = old_namespace_sentinel
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, value) return { name, value } end }
end
package.preload["logger"] = function()
    return {
        info = function() end,
        warn = function() end,
        err = function() end,
    }
end
-- One-shot work for the first tick of KOReader's UI loop (run by the spec).
local ticks = {}
package.preload["ui/uimanager"] = function()
    return { nextTick = function(_self, fn) ticks[#ticks + 1] = fn end }
end
package.preload["ui/widget/container/widgetcontainer"] = function()
    local base = {
        inherited_from_widget_container = function()
            return true
        end,
    }
    function base:extend(fields)
        fields.__index = fields
        return setmetatable(fields, { __index = self })
    end
    return base
end

local settings_values = {
    read_report = {
        enabled = false,
        mode = "manual",
        book_id = "",
        report_on_open = true,
    },
}
local fake_settings = {
    data_dir = "/tmp/airead-plugin-load",
    get = function(_self, key, default)
        local value = settings_values[key]
        if value == nil then return default end
        return value
    end,
    peek = function(_self, key) return settings_values[key] end,
    is_cookie_configured = function() return false end,
    is_api_configured = function() return false end,
}

local migrations_ran = false
local migration_runs, recoveries = 0, 0
local dispatcher_registered = false
local menu_registered = false
local bookshelf_opened = false
local backup_cleaned = false

package.preload["airead.lib.client"] = function()
    return { new = function(_self, settings) return { settings = settings } end }
end
local adoptions = 0
package.preload["airead.lib.account_data"] = function()
    return { adopt = function() adoptions = adoptions + 1 end, matches = function() return true end }
end
local diagnostic_records = {}
package.preload["airead.lib.diagnostics"] = function()
    return {
        configure = function() end,
        environment = function(version) return { version = version, device = "Emulator" } end,
        record = function(event, fields) diagnostic_records[#diagnostic_records + 1] = { event, fields } end,
        watch = function(reason) diagnostic_records[#diagnostic_records + 1] = { "watch", { reason = reason } } end,
        unwatch = function() end,
        begin = function() return {} end,
        finish = function() return 0 end,
        in_main_process = function() return true end,
        now_ms = function() return 0 end,
        mark = function() return 0 end,
        since = function() return nil end,
    }
end
local cover_installs = {}
package.preload["apps/filemanager/filemanagerbookinfo"] = function() return { name = "BookInfo" } end
package.preload["airead.ui.book_cover_fallback"] = function()
    return { install = function(target) cover_installs[#cover_installs + 1] = target return true end }
end
package.preload["airead.lib.background_worker"] = function()
    return { new = function(_self, options) return { options = options } end }
end
package.preload["airead.lib.downloader"] = function()
    return {
        new = function(_self, options)
            options.recover = function() recoveries = recoveries + 1 end
            return options
        end,
    }
end
local settings_opened = 0
package.preload["airead.lib.settings"] = function()
    return { new = function()
        settings_opened = settings_opened + 1
        return fake_settings
    end }
end
package.preload["airead.lib.updater"] = function()
    return {
        new = function(_self, options)
            options.cleanup_backup = function()
                backup_cleaned = true
                return true
            end
            return options
        end,
    }
end
package.preload["airead.ui.updater"] = function()
    return {
        new = function(_self, options)
            options.schedule_auto_check = function() end
            return options
        end,
    }
end
package.preload["airead.lib.migrations"] = function()
    return {
        run = function(settings, client)
            migration_runs = migration_runs + 1
            migrations_ran = settings == fake_settings
                and client.settings == fake_settings
        end,
    }
end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
    }
end
package.preload["airead.lib.qr_login"] = function()
    return { new = function() return { kind = "qr_login" } end }
end
package.preload["airead.lib.read_report"] = function()
    return {
        new = function(_self, options)
            options.maybe_start = function() end
            return options
        end,
    }
end
package.preload["airead.lib.progress_sync"] = function()
    return { new = function(_self, options) return options end }
end
package.preload["airead.ui.progress_sync_dialog"] = function()
    return {
        show_choice = function() end,
        notify = function() end,
    }
end
package.preload["airead.lib.reader_lifecycle"] = function()
    return {
        inherited_feature = function()
            return "reader_lifecycle"
        end,
    }
end

package.preload["airead.ui.common"] = function()
    return {
        showInfo = function() end,
        showTransientInfo = function() end,
        refreshUI = function() end,
        refreshShelfCacheIndicators = function() end,
        openFile = function() end,
        safeCallback = function(_self, _label, fn) return fn end,
        requireLogin = function() return true end,
        runOnlineTask = function(_self, _label, fn) return fn() end,
        isNetworkConnected = function() return true end,
        backgroundNetworkReady = function() return "probe" end,
    }
end
package.preload["airead.ui.menu"] = function()
    return {
        onDispatcherRegisterActions = function()
            dispatcher_registered = true
        end,
    }
end
package.preload["airead.ui.cache"] = function()
    return {}
end
package.preload["airead.ui.read_report"] = function()
    return { startReadingTimeBackfill = function() end }
end
package.preload["airead.ui.library"] = function()
    return {
        ensureChaptersLoaded = function() return {} end,
        showBookshelf = function()
            bookshelf_opened = true
            return true
        end,
    }
end
package.preload["airead.ui.annotations_controller"] = function()
    return {}
end
package.preload["airead.ui.range_reader"] = function()
    return {}
end
package.preload["airead.ui.reader_navigation"] = function()
    return {
        detectWeReadBook = function() return nil end,
        getChapterInfoFromFile = function() return nil end,
        openProgressTargetChapter = function() return false end,
    }
end

local Plugin = dofile("main.lua")
local plugin = setmetatable({
    ui = {
        menu = {
            registerToMainMenu = function(_self, registered_plugin)
                menu_registered = registered_plugin ~= nil
            end,
        },
    },
}, { __index = Plugin })
plugin:init()

expect(plugin.name == "airead", "plugin metadata was not loaded")
expect(plugin.updater.disabled == nil, "the update channel must be enabled")
expect(plugin:inherited_from_widget_container(),
    "KOReader WidgetContainer inheritance was broken")
expect(plugin:inherited_feature() == "reader_lifecycle",
    "feature mixins were not composed")
expect(plugin.settings == fake_settings, "settings service was not initialized")
expect(plugin.client.settings == fake_settings, "client did not receive settings")
expect(plugin.downloader.settings == fake_settings,
    "downloader did not receive settings")
expect(plugin.qr_login.kind == "qr_login", "QR login service was not initialized")
expect(plugin.read_report.is_online() == "probe",
    "the reading report must not look a name up on KOReader's thread (airead.lib.net_probe)")
expect(migrations_ran, "migrations did not run during initialization")
expect(dispatcher_registered, "dispatcher actions were not registered")
expect(menu_registered, "plugin was not registered in KOReader's main menu")
expect(backup_cleaned,
    "successful plugin initialization did not clean the update backup")
expect(plugin:launch() == true and bookshelf_opened,
    "standard third-party launcher entry did not open the bookshelf")
expect(type(plugin.openBookshelf) == "function",
    "stable bookshelf entry point was not exposed")
expect(package.loaded["airead.lib.client"] ~= nil,
    "namespaced client module was not loaded")
expect(package.loaded["airead.ui.menu"] ~= nil,
    "namespaced menu module was not loaded")

for _, module_name in ipairs({
    "lib.client",
    "lib.downloader",
    "lib.settings",
    "ui.common",
    "ui.menu",
}) do
    expect(package.loaded[module_name] == old_namespace_sentinel,
        "main.lua touched legacy module key " .. module_name)
end

-- Another instance (each FileManager and ReaderUI makes one) does not redo the startup work:
-- the download recovery would remove a download still running in the first one.
local second = setmetatable({
    ui = { menu = { registerToMainMenu = function() end } },
}, { __index = Plugin })
second:init()
expect(migration_runs == 1 and recoveries == 1,
    "startup work once per process: " .. migration_runs .. " migrations, " .. recoveries .. " recoveries")
-- One settings object per process: work started in one instance ends in the next (an upload
-- answered after its book closed), and an object of its own would write back what it read before.
expect(settings_opened == 1 and second.settings == plugin.settings,
    "settings opened once per process: " .. settings_opened)

-- Progress uploads go to the read report's child process with everything progress sync gives:
-- the pending flush's check (is the cloud newer?) must reach the child, or a position read
-- elsewhere since would be overwritten.
local handed
plugin.read_report.upload_position_async = function(_self, ...) handed = { ... } end
local check = function() end
local done = function() end
plugin.progress_sync.upload_position_async("42", { percent = 5 }, 0, done, { check = check })
expect(handed and handed[1] == "42" and handed[4] == done and handed[5] and handed[5].check == check,
    "the upload's options reach the read report")
-- Installs from before data owners were kept: the account logged in at start owns what waits.
expect(adoptions == 1, "data owner adopted once per process: " .. adoptions)
-- The lock screen's cover for chapter files: KOReader's cover lookup wrapped once per process.
expect(#cover_installs == 1 and cover_installs[1].name == "BookInfo", "cover fallback installed once")
-- The diagnostics log starts each KOReader session with the versions and the device.
local starts = 0
for _i, entry in ipairs(diagnostic_records) do
    if entry[1] == "plugin_start" then
        starts = starts + 1
        expect(entry[2].version == Plugin.version and entry[2].device == "Emulator", "start line fields")
    end
end
expect(starts == 1, "one start line per process: " .. starts)
-- And with the install's picture (login, switches) and the check for a freeze while starting.
local start_entry, start_watch
for _i, entry in ipairs(diagnostic_records) do
    if entry[1] == "plugin_start" then start_entry = entry[2] end
    if entry[1] == "watch" and entry[2].reason == "start" then start_watch = true end
end
expect(start_entry and start_entry.login ~= nil and start_entry.sync_open ~= nil and start_watch,
    "start line: the install's picture, and the stall check")

-- 启动时打开 aiRead (我的 → 设置): off by default. On, a KOReader that starts into its file
-- manager opens the App on the first tick, once per process; one that starts into a book (or
-- reopens the last one) does not.
expect(#ticks == 0, "off by default: nothing is opened at start")
local function start_process(ui)
    settings_values.open_app_on_start = true
    local Fresh = dofile("main.lua") -- a new KOReader process
    local opened = 0
    local function instance_for(target_ui)
        local instance = setmetatable({ ui = target_ui }, { __index = Fresh })
        instance.openAiReadApp = function() opened = opened + 1 end
        instance:init()
        return instance
    end
    instance_for(ui)
    return instance_for, function() return opened end
end
local menu_owner = { registerToMainMenu = function() end }
local another_instance, opened = start_process({ menu = menu_owner })
expect(#ticks == 1, "the App waits for the first tick: " .. #ticks)
ticks[1]()
expect(opened() == 1, "started into the file manager: the App opens")
another_instance({ menu = menu_owner })
expect(#ticks == 1, "later file managers of the same process do not open it again")
ticks = {}
start_process({ menu = menu_owner, document = {} })
expect(#ticks == 0, "started into a book: the App stays closed")
settings_values.open_app_on_start = nil

print(("plugin_load_spec: %d checks"):format(checks))
