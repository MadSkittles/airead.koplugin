--[[--
App 设置 and 阅读设置 pages (plugin mixin), reference style. Switches are backed by
KOReader settings (封面壁纸 = cover screensaver, 默认划线样式 = highlight drawer) and the
plugin's reader settings (左侧点击下一页, 正文首行缩进 default, 相邻章节预加载, 四角长按).
Everything else stays reachable through 更多设置 (the full plugin menu).
]]

local UIManager = require("ui/uimanager")
local CornerModel = require("airead.lib.app.corner_model")
local PluginUtil = require("airead.lib.plugin_util")

local _ = PluginUtil.tr
local T = PluginUtil.T

local M = {}

local function chrome(self)
    local value = self.settings:get("reader_chrome", nil)
    return type(value) == "table" and value or {}
end

local function save_chrome(self, value)
    self.settings:set("reader_chrome", value)
    self.settings:flush()
end

function M:coverWallpaperOn()
    return G_reader_settings:readSetting("screensaver_type") == "cover"
end

--- Book cover as screensaver; turning it off restores the previous screensaver.
function M:setCoverWallpaper(on)
    local current = G_reader_settings:readSetting("screensaver_type")
    if on then
        if current ~= "cover" then
            local value = chrome(self)
            value.previous_screensaver = current
            save_chrome(self, value)
        end
        G_reader_settings:saveSetting("screensaver_type", "cover")
    elseif current == "cover" then
        G_reader_settings:saveSetting("screensaver_type", chrome(self).previous_screensaver or "disable")
    end
end

function M:highlightStyleName()
    return G_reader_settings:readSetting("highlight_drawing_style") == "underscore" and _("Solid line")
        or _("Gray block")
end

--- 默认划线样式: 浅灰色块 (lighten) <-> 实线 (underscore); applies to books opened next.
function M:toggleHighlightStyle()
    local solid = G_reader_settings:readSetting("highlight_drawing_style") == "underscore"
    G_reader_settings:saveSetting("highlight_drawing_style", solid and "lighten" or "underscore")
end

function M:leftTapNextOn()
    return chrome(self).left_tap_next == true
end

function M:setLeftTapNext(on)
    local value = chrome(self)
    value.left_tap_next = on and true or false
    save_chrome(self, value)
end

function M:defaultIndentOn()
    local defaults = chrome(self).typeset_defaults
    return not (type(defaults) == "table" and defaults.indent == false)
end

function M:setDefaultIndent(on)
    local value = chrome(self)
    value.typeset_defaults = type(value.typeset_defaults) == "table" and value.typeset_defaults or {}
    value.typeset_defaults.indent = on and true or false
    save_chrome(self, value)
end

function M:dualColumnOn()
    return chrome(self).dual_column ~= false
end

function M:setDualColumn(on)
    local value = chrome(self)
    value.dual_column = on and true or false
    save_chrome(self, value)
end

function M:prefetchOn()
    local cache = self.settings:get("cache", {})
    return type(cache) == "table" and cache.auto_prefetch_next_chapter == true
end

local function sync_settings(self)
    -- With the defaults: KOReader saves the default of a first read (see ProgressSync:_config).
    local sync = self.settings:get("sync")
    return type(sync) == "table" and sync or {}
end

local function set_sync(self, key, on)
    local sync = sync_settings(self)
    sync[key] = on and true or false
    self.settings:set("sync", sync)
    self.settings:flush()
end

--- 打开时拉取进度: open books where another device left off. Reading-time reports carry the
--- position, so they only go out once this check has run.
function M:progressPullOn() return sync_settings(self).pull_on_open == true end
function M:setProgressPull(on) set_sync(self, "pull_on_open", on) end

--- 关闭时上传进度: send the position to WeRead when the book closes.
function M:progressUploadOn() return sync_settings(self).upload_on_close == true end
function M:setProgressUpload(on) set_sync(self, "upload_on_close", on) end

-- 相邻章节预加载: how many chapters after the one being read are kept downloaded.
local PREFETCH_COUNTS = { 10, 20, 50, 100 }

local function prefetch_count_label(count)
    return T(_("%1 chapters"), count)
end

function M:prefetchCount()
    local cache = self.settings:get("cache", {})
    local count = type(cache) == "table" and tonumber(cache.prefetch_chapter_count) or nil
    -- 章节版 files read ahead ten chapters at a time at least.
    return math.max(10, math.floor(count or 10))
end

function M:setPrefetchCount(count)
    local cache = self.settings:get("cache", {})
    cache = type(cache) == "table" and cache or {}
    cache.prefetch_chapter_count = count
    self.settings:set("cache", cache)
    self.settings:flush()
end

function M:prefetchSubtitle()
    if not self:prefetchOn() then return _("Off") end
    local count = self:prefetchCount()
    return T(_("Download the next %1 chapters in the background"), count)
end

--- 相邻章节预加载 chooser: off, or 10 / 20 / 50 / 100 chapters ahead (turning it on asks first,
--- as the switch did: it uses a background process, network and storage).
function M:choosePrefetch(shell)
    local on, current = self:prefetchOn(), self:prefetchCount()
    local dialog
    local function choose(count)
        UIManager:close(dialog)
        local function apply()
            if count then self:setPrefetchCount(count) end
            self:setPrefetch(count ~= nil)
            if shell then shell:refresh() end
        end
        if count == nil or on then return apply() end
        UIManager:show(require("ui/widget/confirmbox"):new{
            text = _("Automatic prefetch runs in a background process and uses extra network and storage. Enable it?"),
            ok_text = _("Confirm"),
            ok_callback = apply,
        })
    end
    local buttons = { { { text = (on and "" or "✓ ") .. _("Off"), callback = function() choose(nil) end } } }
    for _i, count in ipairs(PREFETCH_COUNTS) do
        buttons[#buttons + 1] = { {
            text = ((on and count == current) and "✓ " or "") .. prefetch_count_label(count),
            callback = function() choose(count) end,
        } }
    end
    dialog = require("ui/widget/buttondialog"):new{ title = _("Preload the next chapter"), buttons = buttons }
    UIManager:show(dialog)
end

--- 相邻章节预加载 (the open-source switch; turning it off stops running prefetch).
function M:setPrefetch(on)
    local cache = self.settings:get("cache", {})
    cache = type(cache) == "table" and cache or {}
    cache.auto_prefetch_next_chapter = on and true or false
    self.settings:set("cache", cache)
    self.settings:flush()
    if not on then
        -- Underlines and thoughts follow 划线想法与笔记 instead (airead.ui.annotation_switches).
        if self.downloader and self.downloader.cancelPrefetch then
            pcall(self.downloader.cancelPrefetch, self.downloader, "setting_disabled")
        end
    end
end

------------------------------------------------------------------------------
-- 字体大小: the App interface text (小 / 标准 / 大 / 特大); reading typesetting is separate.

local function font_size_label(scale)
    if scale < 1 then return _("Small") end
    if scale == 1 then return _("Standard") end
    if scale < 1.2 then return _("Large") end
    return _("Extra large")
end

function M:appFontScale()
    local value = self.settings:get("app_ui", nil)
    return type(value) == "table" and tonumber(value.font_scale) or 1
end

function M:setAppFontScale(scale)
    local value = self.settings:get("app_ui", nil)
    value = type(value) == "table" and value or {}
    value.font_scale = scale
    self.settings:set("app_ui", value)
    self.settings:flush()
    require("airead.ui.app.theme").setFontScale(scale)
end

function M:fontSizeName()
    return font_size_label(require("airead.ui.app.theme").fontScale())
end

function M:chooseAppFontScale(shell)
    local Theme = require("airead.ui.app.theme")
    local current = Theme.fontScale()
    local dialog
    local buttons = {}
    for _i, scale in ipairs(Theme.FONT_SCALES) do
        buttons[#buttons + 1] = { {
            text = (scale == current and "✓ " or "") .. font_size_label(scale),
            callback = function()
                UIManager:close(dialog)
                self:setAppFontScale(scale)
                if shell then shell:refresh() end
            end,
        } }
    end
    dialog = require("ui/widget/buttondialog"):new{ title = _("Font size"), buttons = buttons }
    UIManager:show(dialog)
end

------------------------------------------------------------------------------
-- 四角长按 page: one row per corner (its action as subtitle); a chooser sets the action.

local function corner_label(corner)
    if corner == "top_left" then return _("Top left") end
    if corner == "top_right" then return _("Top right") end
    if corner == "bottom_left" then return _("Bottom left") end
    return _("Bottom right")
end

local function corner_action_label(action)
    if action == "bookmark" then return _("Add/remove bookmark") end
    if action == "refresh" then return _("Full refresh") end
    return _("Not set")
end

function M:chooseCornerAction(corner, shell)
    local current = self:chromeCornerActions()[corner]
    local dialog
    local buttons = {}
    for _i, action in ipairs(CornerModel.ACTIONS) do
        buttons[#buttons + 1] = { {
            text = (action == current and "✓ " or "") .. corner_action_label(action),
            callback = function()
                UIManager:close(dialog)
                self:chromeSetCornerAction(corner, action)
                if shell then shell:refresh() end
            end,
        } }
    end
    dialog = require("ui/widget/buttondialog"):new{ title = corner_label(corner), buttons = buttons }
    UIManager:show(dialog)
end

function M:cornerSettingsRows(shell)
    local rows = {}
    for _i, corner in ipairs(CornerModel.CORNERS) do
        rows[#rows + 1] = {
            title = corner_label(corner),
            subtitle_func = function() return corner_action_label(self:chromeCornerActions()[corner]) end,
            link = function() self:chooseCornerAction(corner, shell) end,
        }
    end
    return rows
end

function M:readingSettingsRows(shell)
    return {
        { title = _("Cover as screensaver"), subtitle = _("The cover of the book you read last on the lock screen"),
            get = function() return self:coverWallpaperOn() end,
            set = function(value) self:setCoverWallpaper(value) end },
        { title = _("Reading status bar"), subtitle = _("Time, battery, Wi-Fi, page numbers and title bar"),
            link = function()
                if shell and self.statusSettingsPage then shell:push(self:statusSettingsPage()) end
            end },
        { title = _("Corner long-press"), subtitle = _("Shortcut actions for a 1-second hold on a corner"),
            link = function()
                if not shell then return end
                -- Tighter than the other settings pages (reference video): 142 px rows.
                local Theme = require("airead.ui.app.theme")
                shell:push(require("airead.ui.app.toggle_page"):new(_("Corner long-press"), self:cornerSettingsRows(shell), {
                    description = _("Hold a corner of the page for 1 second, then let go. Dragging or letting go early cancels; elsewhere a long press still selects text."),
                    header_h = Theme.ref(110),
                    row = { height = Theme.ref(140), text_top = Theme.ref(3) },
                }))
            end },
        { title = _("Default highlight style"), subtitle_func = function() return self:highlightStyleName() end,
            link = function() self:toggleHighlightStyle() end },
        -- 划线想法与笔记: the master switch (airead.ui.annotation_switches).
        { title = _("Underlines, thoughts and notes"),
            subtitle = _("Friends' underlines and thoughts and your notes in the text, downloaded when a book opens"),
            get = function() return self:annotationsMasterOn() end,
            set = function(value) self:setAnnotationsMasterOn(value) end },
        { title = _("Left tap turns to the next page"), subtitle = _("Tap the left side of the page to go forward"),
            get = function() return self:leftTapNextOn() end,
            set = function(value) self:setLeftTapNext(value) end },
        { title = _("Body first-line indent"), subtitle = _("Default for new books; books already opened keep theirs"),
            get = function() return self:defaultIndentOn() end,
            set = function(value) self:setDefaultIndent(value) end },
        { title = _("Two columns in landscape"), subtitle = _("Two columns when the screen is wide, one when it is tall"),
            get = function() return self:dualColumnOn() end,
            set = function(value) self:setDualColumn(value) end },
        { title = _("Preload the next chapter"), subtitle_func = function() return self:prefetchSubtitle() end,
            link = function() self:choosePrefetch(shell) end },
        { title = _("Pull progress on open"),
            subtitle = _("Open books where you left off on other devices; reading time is reported after this check"),
            get = function() return self:progressPullOn() end,
            set = function(value) self:setProgressPull(value) end },
        { title = _("Upload progress on close"), subtitle = _("Send where you stopped to WeRead when the book closes"),
            get = function() return self:progressUploadOn() end,
            set = function(value) self:setProgressUpload(value) end },
    }
end

--- 启动时打开 aiRead: KOReader opens the App (书架) when it starts into its file manager
--- (see main.lua); not when it starts into a book.
function M:openOnStartOn()
    return self.settings:get("open_app_on_start") == true
end

function M:setOpenOnStart(on)
    self.settings:set("open_app_on_start", on == true)
    self.settings:flush()
end

function M:openOnStartRow()
    return {
        title = _("Open aiRead on startup"),
        subtitle = _("Go straight to the aiRead bookshelf when KOReader starts"),
        get = function() return self:openOnStartOn() end,
        set = function(value) self:setOpenOnStart(value) end,
    }
end

--- 设置 → 系统设置: the device's quick settings (airead.ui.reader_chrome), then 启动时打开
--- aiRead. Every row says what it does.
function M:systemSettingsRows()
    local rows = {}
    for _i, action in ipairs(self:chromeDeviceActions()) do
        rows[#rows + 1] = { title = action.label, subtitle = action.description, link = action.callback }
    end
    rows[#rows + 1] = self:openOnStartRow()
    return rows
end

-- The running version, and one found by an earlier check.
local function version_subtitle(self)
    local version = tostring(self.version or "")
    local available = self.updater and self.updater:available_version()
    return available and T(_("aiRead %1 · v%2 available"), version, available) or "aiRead " .. version
end

--- 设置 → 版本更新 (this project's GitHub Releases): the version on the row (a found one too);
--- the row opens the 版本更新 page.
function M:versionUpdateRow(shell)
    return {
        title = _("Version update"),
        subtitle_func = function() return version_subtitle(self) end,
        link = function()
            if shell then shell:push(self:versionUpdatePage(shell))
            else self.updater:show_cached_update() end
        end,
    }
end

--- The 版本更新 page, like the KOReader menu's update settings: 检查更新 (offers a version
--- found earlier, or checks now), 每小时自动检查一次 and 更新通道.
function M:versionUpdatePage(shell)
    return require("airead.ui.app.toggle_page"):new(_("Version update"), {
        { title = _("Check for updates"), subtitle_func = function() return version_subtitle(self) end,
            link = function() self.updater:show_cached_update() end },
        { title = _("Automatically check once an hour"),
            subtitle = _("Checks in the background when online, and tells you about a new version"),
            get = function() return self.updater:auto_check_on() end,
            set = function(on) self.updater:set_auto_check(on) end },
        self:updateChannelRow(shell),
    })
end

-- An update channel by its GitHub name, and what it brings.
local function update_channel_label(channel)
    if channel == "pre-release" then return _("Pre-release"), _("Also the pre-releases before a release") end
    return _("Release"), _("Releases only")
end

--- 版本更新 → 更新通道: Release (releases only) or Pre-release (the pre-releases before each
--- release as well), named like GitHub's.
function M:updateChannelRow(shell)
    return {
        title = _("Update channel"),
        subtitle_func = function()
            local name, what = update_channel_label(self.updater and self.updater:channel())
            return name .. " · " .. what
        end,
        link = function() self:chooseUpdateChannel(shell) end,
    }
end

function M:chooseUpdateChannel(shell)
    local current = self.updater and self.updater:channel()
    local dialog
    local buttons = {}
    for _i, channel in ipairs({ "release", "pre-release" }) do
        buttons[#buttons + 1] = { {
            text = (channel == current and "✓ " or "") .. update_channel_label(channel),
            callback = function()
                UIManager:close(dialog)
                if channel ~= current then self.updater:set_channel(channel) end
                if shell then shell:refresh() end
            end,
        } }
    end
    dialog = require("ui/widget/buttondialog"):new{ title = _("Update channel"), buttons = buttons }
    UIManager:show(dialog)
end

------------------------------------------------------------------------------
-- 同步阅读数据 → 阅读时间上报 as an App page (the original menu's switches, interval, target
-- book and status).

--- Rows of the 阅读时间上报 page: 阅读统计 (airead.ui.app.reading_stats_page), then the settings.
function M:readingTimeRows(shell)
    local function rr() return self.settings:get("read_report") end
    return {
        { title = _("Reading statistics"), subtitle = _("Reading time on this device and on WeRead"),
            link = function() if shell then shell:push(self:appReadingStatsPage()) end end },
        { title = _("Enable reading time report"), subtitle = _("Report reading time to WeRead while you read"),
            get = function() return rr().enabled == true end,
            set = function(value)
                self:setReadReportEnabled(value)
                if shell then shell:refresh() end
            end },
        { title = _("Only report when reading"),
            subtitle = _("When off, a book you chose is also reported while it is closed"),
            get = function() return rr().report_on_open ~= false end,
            set = function(value) self:setReadReportOnlyWhileReading(value) end },
        { title = _("Report interval"),
            subtitle_func = function() return T(_("%1 seconds"), tonumber(rr().interval_seconds) or 30) end,
            link = function() self:chooseReadReportInterval(shell) end },
        { title = _("Report target"), subtitle_func = function() return self:readReportTargetText() end,
            link = function() self:chooseReadReportTarget(shell) end },
        { title = _("Report status"), subtitle_func = function() return self:readReportStatusText() end,
            link = function() self:onShowAiReadReportStatus() end },
    }
end

function M:chooseReadReportInterval(shell)
    local current = tonumber(self.settings:get("read_report").interval_seconds) or 30
    local dialog
    local buttons = {}
    for _i, seconds in ipairs({ 30, 60 }) do
        buttons[#buttons + 1] = { {
            text = (seconds == current and "✓ " or "") .. T(_("%1 seconds"), seconds),
            callback = function()
                UIManager:close(dialog)
                self:setReadReportInterval(seconds)
                if shell then shell:refresh() end
            end,
        } }
    end
    dialog = require("ui/widget/buttondialog"):new{ title = _("Report interval"), buttons = buttons }
    UIManager:show(dialog)
end

--- Report target: the book being read, or a book picked from the App shelf.
function M:chooseReadReportTarget(shell)
    local dialog
    dialog = require("ui/widget/buttondialog"):new{
        title = _("Report target"),
        buttons = {
            { {
                text = _("Auto-associate with the book you are reading"),
                callback = function()
                    UIManager:close(dialog)
                    self:setReadReportAuto()
                    if shell then shell:refresh() end
                end,
            } },
            { {
                text = _("Choose a book…"),
                callback = function()
                    UIManager:close(dialog)
                    if shell then shell:push(self:readReportBookPage(shell)) end
                end,
            } },
        },
    }
    UIManager:show(dialog)
end

--- Books on the App shelf to report reading time for (公众号 are not books).
function M:readReportBookPage(shell)
    local TogglePage = require("airead.ui.app.toggle_page")
    local rows = {}
    local snapshot = self:getAppShelfSnapshot() or {}
    for _i, book in ipairs(snapshot.books or {}) do
        local id = tostring(book.bookId or book.book_id or "")
        if id ~= "" and id:sub(1, 7) ~= "MP_WXS_" then
            rows[#rows + 1] = { title = book.title or id, subtitle = book.author or "",
                link = function()
                    self:setReadReportBook(book)
                    shell:pop()
                    shell:refresh()
                end }
        end
    end
    return TogglePage:new(_("Select a book to report reading time"), rows)
end

--- 我的 → 设置 (pushed on the App shell).
function M:appSettingsPage()
    local TogglePage = require("airead.ui.app.toggle_page")
    local shell = self.app_shell
    local account = self.settings:get("account", {})
    -- Logged out, the stored name is empty: the row then says what it is for.
    local name = type(account) == "table" and account.name ~= "" and account.name or nil
    return TogglePage:new(_("Settings"), {
        { title = _("Reading settings"), subtitle = _("Cover, status bar, gestures and reading preferences"),
            link = function() shell:push(TogglePage:new(_("Reading settings"), self:readingSettingsRows(shell))) end },
        { title = _("System settings"), subtitle = _("Brightness, night mode, Wi-Fi and startup"),
            link = function() shell:push(TogglePage:new(_("System settings"), self:systemSettingsRows())) end },
        -- Order and texts of the reference page (1.0.0 video), then 更多设置: one page. The
        -- chooser marks the current size.
        { title = _("Font size"), subtitle = _("Interface text; reading typesetting is set while reading"),
            link = function() self:chooseAppFontScale(shell) end },
        { title = _("Clear cache"), subtitle = _("Images, articles and downloaded books"),
            link = function() shell:push(require("airead.ui.app.cache_page"):new(self)) end },
        { title = _("Account"), subtitle = name and T(_("Current account: %1"), name) or _("Login status and account"),
            link = function() self:showAppAccount() end },
        self:versionUpdateRow(shell),
        { title = _("More settings"), subtitle = _("All aiRead plugin settings"),
            link = function()
                if not self:showAppMenuEntry(_("Settings")) then self:showInfo(_("Settings are not available here.")) end
            end },
    })
end

return M
