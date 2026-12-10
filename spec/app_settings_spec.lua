-- App 设置 / 阅读设置: switches backed by KOReader and plugin settings.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local global = { screensaver_type = "random_image", highlight_drawing_style = "lighten" }
G_reader_settings = {
    readSetting = function(_self, key) return global[key] end,
    saveSetting = function(_self, key, value) global[key] = value end,
}
package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end, setDirty = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text, ...)
        local values = { ... }
        return (text:gsub("%%(%d)", function(index) return tostring(values[tonumber(index)]) end))
    end }
end

local dialogs = {}
package.preload["ui/widget/buttondialog"] = function()
    return { new = function(_self, options) dialogs[#dialogs + 1] = options; return options end }
end

package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_DARK_GRAY = 2, COLOR_LIGHT_GRAY = 3, COLOR_GRAY = 4 }
end
package.preload["device"] = function() return { screen = { scaleBySize = function(_self, value) return value end } } end
package.preload["ui/font"] = function()
    return { getFace = function(_self, name, size) return { name = name, size = size } end }
end
local Theme = require("airead.ui.app.theme")

local AppSettings = require("airead.ui.app_settings")
local Switches = require("airead.ui.annotation_switches")
local stored = { cache = { auto_prefetch_next_chapter = false } }
local host = setmetatable({
    settings = {
        get = function(_self, key, default) if stored[key] ~= nil then return stored[key] end return default end,
        set = function(_self, key, value) stored[key] = value end,
        flush = function() end,
    },
}, { __index = function(_t, key) return AppSettings[key] or Switches[key] end })

-- 封面壁纸: book cover as screensaver, restoring the previous screensaver when turned off.
expect(host:coverWallpaperOn() == false, "cover wallpaper off")
host:setCoverWallpaper(true)
expect(global.screensaver_type == "cover" and host:coverWallpaperOn(), "cover wallpaper on")
host:setCoverWallpaper(false)
expect(global.screensaver_type == "random_image", "previous screensaver restored")

-- 默认划线样式: 浅灰色块 (lighten) <-> 实线 (underscore).
expect(host:highlightStyleName() == "Gray block", "gray block")
host:toggleHighlightStyle()
expect(global.highlight_drawing_style == "underscore" and host:highlightStyleName() == "Solid line", "solid line")

-- 左侧点击下一页 and 正文首行缩进 (default for new books) live in the reader settings.
expect(host:leftTapNextOn() == false, "left tap off by default")
host:setLeftTapNext(true)
expect(host:leftTapNextOn() and stored.reader_chrome.left_tap_next == true, "left tap on")
expect(host:defaultIndentOn() == true, "indent default on")
host:setDefaultIndent(false)
expect(stored.reader_chrome.typeset_defaults.indent == false and not host:defaultIndentOn(), "indent default off")

-- 相邻章节预加载 is the open-source prefetch switch.
host:setPrefetch(true)
expect(stored.cache.auto_prefetch_next_chapter == true and host:prefetchOn(), "prefetch on")

-- 打开时拉取进度 / 关闭时上传进度: the progress sync switches of the original menu.
expect(host:progressPullOn() == false and host:progressUploadOn() == false, "no sync values stored yet")
host:setProgressPull(true)
host:setProgressUpload(true)
expect(stored.sync.pull_on_open == true and stored.sync.upload_on_close == true
    and host:progressPullOn() and host:progressUploadOn(), "progress sync on")
host:setProgressPull(false)
expect(stored.sync.pull_on_open == false and stored.sync.upload_on_close == true, "pull off, upload kept")

-- 相邻章节预加载: off, or how many chapters ahead (10 / 20 / 50 / 100; 章节版 files read ahead ten
-- chapters at a time at least).
host:setPrefetch(false)
expect(host:prefetchSubtitle() == "Off", host:prefetchSubtitle())
host:setPrefetch(true)
expect(host:prefetchCount() == 10 and host:prefetchSubtitle() == "Download the next 10 chapters in the background",
    host:prefetchSubtitle())
host:setPrefetchCount(50)
expect(stored.cache.prefetch_chapter_count == 50 and host:prefetchCount() == 50, "50 chapters ahead")
expect(host:prefetchSubtitle() == "Download the next 50 chapters in the background", host:prefetchSubtitle())
host:choosePrefetch(nil)
local prefetch_dialog = dialogs[#dialogs]
local prefetch_options = {}
for _i, row in ipairs(prefetch_dialog.buttons) do prefetch_options[#prefetch_options + 1] = row[1].text end
expect(table.concat(prefetch_options, ",") == "Off,10 chapters,20 chapters,✓ 50 chapters,100 chapters",
    table.concat(prefetch_options, ","))
prefetch_dialog.buttons[3][1].callback()
expect(host:prefetchOn() and host:prefetchCount() == 20, "20 chosen")
host:choosePrefetch(nil)
dialogs[#dialogs].buttons[1][1].callback()
expect(not host:prefetchOn(), "off chosen")
host:setPrefetch(true)

-- Rows of the reading settings page.
local rows = host:readingSettingsRows()
local titles = {}
for _i, row in ipairs(rows) do titles[#titles + 1] = row.title end
expect(table.concat(titles, ",") == "Cover as screensaver,Reading status bar,Corner long-press,Default highlight style,"
    .. "Underlines, thoughts and notes,Left tap turns to the next page,Body first-line indent,Two columns in landscape,Preload the next chapter,"
    .. "Pull progress on open,Upload progress on close",
    table.concat(titles, ","))
-- 划线想法与笔记 (the master switch), right after 默认划线样式: on by default, saved when changed.
local master_row = rows[5]
expect(master_row.title == "Underlines, thoughts and notes" and master_row.get() == true, "master switch row, on")
master_row.set(false)
expect(stored.cache.show_annotations == false and master_row.get() == false, "master switch off, saved")
master_row.set(true)
expect(stored.cache.show_annotations == true, "master switch on again")
expect(host:dualColumnOn(), "two columns on by default")
host:setDualColumn(false)
expect(not host:dualColumnOn() and stored.reader_chrome.dual_column == false, "two columns off")

-- 四角长按 page: one row per corner with its action; a chooser sets it.
local corners = { top_left = "none", top_right = "bookmark", bottom_left = "none", bottom_right = "refresh" }
host.chromeCornerActions = function() return corners end
host.chromeSetCornerAction = function(_self, corner, action) corners[corner] = action end
local refreshed = 0
local shell = { refresh = function() refreshed = refreshed + 1 end }
local corner_rows = host:cornerSettingsRows(shell)
local labels = {}
for _i, row in ipairs(corner_rows) do labels[#labels + 1] = row.title .. "=" .. row.subtitle_func() end
expect(table.concat(labels, ",") == "Top left=Not set,Top right=Add/remove bookmark,Bottom left=Not set,"
    .. "Bottom right=Full refresh", table.concat(labels, ","))
corner_rows[1].link()
local dialog = dialogs[#dialogs]
local choices = {}
for _i, row in ipairs(dialog.buttons) do choices[#choices + 1] = row[1].text end
expect(dialog.title == "Top left" and table.concat(choices, ",") == "✓ Not set,Add/remove bookmark,Full refresh",
    "chooser marks the current action: " .. table.concat(choices, ","))
dialog.buttons[3][1].callback()
expect(corners.top_left == "refresh" and refreshed == 1 and corner_rows[1].subtitle_func() == "Full refresh",
    "choice saved and shown")

-- 字体大小: App interface text (小 / 标准 / 大 / 特大), applied at once and saved.
expect(host:fontSizeName() == "Standard", "standard text size")
host:setAppFontScale(1.1)
expect(stored.app_ui.font_scale == 1.1 and Theme.fontScale() == 1.1 and host:fontSizeName() == "Large", "large text")
host:chooseAppFontScale(shell)
local font_dialog = dialogs[#dialogs]
local options = {}
for _i, row in ipairs(font_dialog.buttons) do options[#options + 1] = row[1].text end
expect(table.concat(options, ",") == "Small,Standard,✓ Large,Extra large", table.concat(options, ","))
local before = refreshed
font_dialog.buttons[1][1].callback()
expect(stored.app_ui.font_scale == 0.9 and Theme.fontScale() == 0.9 and refreshed == before + 1, "small text chosen")
-- 版本更新: the version on the row (a found one too); the row opens its page: 检查更新 (offers
-- the found version, or checks now) and 更新通道 (Release or Pre-release, named like GitHub's;
-- the chooser marks the current one).
package.preload["airead.ui.app.toggle_page"] = function()
    return { new = function(_self, title, page_rows) return { title = title, rows = page_rows } end }
end
local pushed = {}
shell.push = function(_self, page) pushed[#pushed + 1] = page end
local update_calls, channel, auto_check = 0, "release", false
host.version = "1.0.0"
host.updater = {
    available_version = function() return nil end,
    show_cached_update = function() update_calls = update_calls + 1 end,
    channel = function() return channel end,
    set_channel = function(_self, value) channel = value end,
    auto_check_on = function() return auto_check end,
    set_auto_check = function(_self, on) auto_check = on end,
}
local version_row = host:versionUpdateRow(shell)
expect(version_row.title == "Version update" and version_row.subtitle_func() == "aiRead 1.0.0",
    tostring(version_row.subtitle_func()))
version_row.link()
local update_page = pushed[#pushed]
expect(update_page and update_page.title == "Version update" and #update_page.rows == 3,
    "the row opens the 版本更新 page")
local check_row, auto_row, channel_row = update_page.rows[1], update_page.rows[2], update_page.rows[3]
-- 每小时自动检查一次, as in the KOReader menu: a switch, saying what it does.
expect(auto_row.title == "Automatically check once an hour" and auto_row.get() == false
    and auto_row.subtitle == "Checks in the background when online, and tells you about a new version",
    tostring(auto_row.subtitle))
auto_row.set(true)
expect(auto_check == true and auto_row.get(), "turned on")
auto_row.set(false)
expect(auto_check == false and not auto_row.get(), "turned off")
expect(check_row.title == "Check for updates" and check_row.subtitle_func() == "aiRead 1.0.0",
    tostring(check_row.subtitle_func()))
check_row.link()
expect(update_calls == 1, "检查更新 checks for updates")
host.updater.available_version = function() return "1.0.1" end
expect(version_row.subtitle_func() == "aiRead 1.0.0 · v1.0.1 available"
    and check_row.subtitle_func() == "aiRead 1.0.0 · v1.0.1 available", "the found version shows on both")
check_row.link()
expect(update_calls == 2, "检查更新 offers the found version")
expect(channel_row.title == "Update channel" and channel_row.subtitle_func() == "Release · Releases only",
    tostring(channel_row.subtitle_func()))
channel_row.link()
local chooser = dialogs[#dialogs]
expect(chooser.title == "Update channel" and chooser.buttons[1][1].text == "✓ Release"
    and chooser.buttons[2][1].text == "Pre-release", "the chooser marks the current channel")
local refreshes = refreshed
chooser.buttons[2][1].callback()
expect(channel == "pre-release" and refreshed == refreshes + 1, "Pre-release chosen, the page shows it")
expect(channel_row.subtitle_func() == "Pre-release · Also the pre-releases before a release",
    tostring(channel_row.subtitle_func()))

-- 启动时打开 aiRead: KOReader opens the App when it starts; off until turned on.
expect(host:openOnStartOn() == false, "open on start is off by default")
local start_row = host:openOnStartRow()
expect(start_row.title == "Open aiRead on startup"
    and start_row.subtitle == "Go straight to the aiRead bookshelf when KOReader starts", tostring(start_row.subtitle))
start_row.set(true)
expect(stored.open_app_on_start == true and start_row.get() == true and host:openOnStartOn(), "turned on and saved")
start_row.set(false)
expect(stored.open_app_on_start == false and start_row.get() == false, "turned off again")

-- 系统设置: the device's quick settings, then 启动时打开 aiRead; every row says what it does (a
-- row without a description sits high in its band).
package.preload["ui/event"] = function()
    return { new = function(_self, name) return { name = name } end }
end
local Device = require("device")
Device.hasFrontlight = function() return true end
Device.hasWifiToggle = function() return true end
host.chromeDeviceActions = require("airead.ui.reader_chrome").chromeDeviceActions
local system_titles = {}
for _i, row in ipairs(host:systemSettingsRows()) do
    system_titles[#system_titles + 1] = row.title
    expect(type(row.subtitle) == "string" and row.subtitle ~= "", row.title .. ": no description")
    expect(row.link or (row.get and row.set), row.title .. ": neither a link nor a switch")
end
expect(table.concat(system_titles, ",") == "Brightness,Night mode,Wi-Fi,Refresh screen,Open aiRead on startup",
    table.concat(system_titles, ","))

-- 设置 page: its rows in order, the reference page's and 更多设置, on one page (更新通道 is on
-- the 版本更新 page, 启动时打开 aiRead in 系统设置); the account row names the account, or says
-- what it is for while logged out (the stored name is then empty).
local function settings_rows()
    local page = host:appSettingsPage()
    local page_titles, account = {}, nil
    for _i, row in ipairs(page.rows) do
        page_titles[#page_titles + 1] = row.title
        if row.title == "Account" then account = row.subtitle end
    end
    return table.concat(page_titles, ","), account
end
stored.account = { name = "" }
local page_titles, account_subtitle = settings_rows()
expect(page_titles == "Reading settings,System settings,Font size,Clear cache,Account,Version update,More settings",
    page_titles)
expect(account_subtitle == "Login status and account", tostring(account_subtitle))
stored.account = { name = "书友" }
account_subtitle = select(2, settings_rows())
expect(account_subtitle == "Current account: 书友", tostring(account_subtitle))
print(("app_settings_spec: %d checks"):format(checks))
