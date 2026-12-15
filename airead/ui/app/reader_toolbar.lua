--[[--
App-style reader toolbar (reference "阅读工具栏"): six equal cells at the bottom
(← 退出 / ☰ 目录 / 指南针 详情 / -○- 进度 / A 排版 / 设备), with the progress,
typesetting and device panels popping up above it. The page above stays visible;
a tap outside the toolbar closes it.

The host (plugin) provides state and actions:
  host:chromeState() -> { percent, eta_minutes, reading_minutes, notes, doc_fraction,
                          autoturn_on, autoturn_interval }
  host:chromeExit(), chromeShowToc(), chromeShowDiscover(), chromePrevChapter(), chromeNextChapter(),
  host:chromeSeek(fraction), chromeToggleAutoTurn(), chromeAdjustInterval(direction),
  host:chromeTypesetRows() -> { { key, label, value_text, fraction }, ... }, chromeAdjustTypeset(key, dir),
  host:chromeIndentOn(), chromeToggleIndent(), chromeFontName(), chromeShowFonts(), chromeShowStatusSettings(),
  host:chromeShowKOReaderConfig(),
  host:chromeDeviceActions() -> { { label, callback }, ... }
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")
local ToolbarModel = require("airead.lib.app.toolbar_model")
local T = require("ffi/util").template

local function _(text) return I18n.tr(text) end
local px = Theme.px
local Screen = Device.screen

-- Thick black progress bar with a round knob (tap to seek).
-- Progress bar as the reference panel draws it: a thick rounded bar, filled black up to
-- a white knob, with the previous / next chapter arrows inside its two ends.
local SeekBar = InputContainer:extend{ width = 0, height = 0, fraction = 0, on_seek = nil,
    on_prev = nil, on_next = nil }
local ARROW_ZONE = 52 -- design units at each end that go to the previous / next chapter

function SeekBar:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = { TapSeek = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } } }
end

function SeekBar:getSize() return Geom:new{ w = self.width, h = self.height } end

local function arrow_icon(name, size, white)
    return IconWidget:new{ file = Theme.icon(name), width = size, height = size, alpha = not white, invert = white }
end

function SeekBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local w, h = self.width, self.height
    local r = math.floor(h / 2)
    bb:paintRoundedRect(x, y, w, h, Theme.light, r)
    local knob_x = x + math.floor(math.max(0, math.min(1, self.fraction)) * (w - h))
    bb:paintRoundedRect(x, y, knob_x - x + h, h, Theme.black, r)
    -- Chapter arrows: centred 32 units from each end.
    local size = px(13)
    local left_cx, right_cx = x + px(32), x + w - px(32)
    local left_white = knob_x + r > left_cx
    local right_white = knob_x + r > right_cx
    if left_white then
        -- Inverted icons are painted on an opaque background: give them the bar's black.
        bb:paintRect(left_cx - math.floor(size / 2), y + math.floor((h - size) / 2), size, size, Theme.black)
    end
    arrow_icon("chevron-left-bold", size, left_white):paintTo(bb, left_cx - math.floor(size / 2), y + math.floor((h - size) / 2))
    if right_white then
        bb:paintRect(right_cx - math.floor(size / 2), y + math.floor((h - size) / 2), size, size, Theme.black)
    end
    arrow_icon("chevron-right-bold", size, right_white):paintTo(bb, right_cx - math.floor(size / 2), y + math.floor((h - size) / 2))
    -- Knob: white disc with a black ring.
    bb:paintCircle(knob_x + r, y + r, r - 2, Theme.black)
    bb:paintCircle(knob_x + r, y + r, r - 2 - math.max(1, px(1)), Theme.white)
end

function SeekBar:onTapSeek(_arg, ges)
    if not (ges and ges.pos) then return true end
    local offset = ges.pos.x - self.dimen.x
    local zone = px(ARROW_ZONE)
    if offset < zone and self.on_prev then
        UIManager:nextTick(self.on_prev)
    elseif offset > self.width - zone and self.on_next then
        UIManager:nextTick(self.on_next)
    elseif self.on_seek then
        local fraction = offset / math.max(1, self.width)
        UIManager:nextTick(function() self.on_seek(math.max(0, math.min(1, fraction))) end)
    end
    return true
end

-- Value bar of the typeset / device rows (display only), reference style: a 12 px
-- rounded track, black up to the value and light after it, with a white knob (34 px, 4 px
-- black ring). The widget is as tall as the knob.
local ValueBar = Widget:extend{ width = 0, height = 0, fraction = 0 }
function ValueBar:getSize() return Geom:new{ w = self.width, h = self.height } end
function ValueBar:paintTo(bb, x, y)
    local track = px(Theme.ref(12))
    local radius = math.floor(self.height / 2)
    local ring = math.max(2, px(2))
    local cy = y + radius
    local top = cy - math.floor(track / 2)
    local fill = math.floor(self.width * math.max(0, math.min(1, self.fraction)))
    bb:paintRoundedRect(x, top, self.width, track, Theme.light, math.floor(track / 2))
    if fill > 0 then bb:paintRoundedRect(x, top, fill, track, Theme.black, math.floor(track / 2)) end
    local knob_x = x + math.max(radius, math.min(self.width - radius, fill))
    bb:paintCircle(knob_x, cy, radius, Theme.black)
    bb:paintCircle(knob_x, cy, radius - ring, Theme.white)
end

local ReaderToolbar = InputContainer:extend{
    host = nil,
    panel = nil, -- nil | "progress" | "typeset" | "device"
}

function ReaderToolbar:init()
    self.screen_w, self.screen_h = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    self.covers_fullscreen = false
    self.ges_events = {
        TapOutsideToolbar = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = { CloseToolbar = { { Device.input.group.Back } } }
    end
    self:build()
end


function ReaderToolbar:cellAction(id)
    local host = self.host
    if id == "progress" or id == "typeset" or id == "device" then
        self.panel = self.panel ~= id and id or nil
        return self:refresh()
    end
    self:close()
    if id == "exit" then host:chromeExit()
    elseif id == "toc" then host:chromeShowToc()
    elseif id == "discover" then host:chromeShowDiscover()
    end
end

local INSET = 18 -- design units: the panel content and the toolbar row are inset this much

function ReaderToolbar:toolbarRow()
    local cells = ToolbarModel.cells(self.host._chrome_local == true)
    local cell_w = math.floor((self.screen_w - 2 * px(INSET)) / #cells)
    local h = px(Theme.ref(97)) -- toolbar row (97 px on the 1072 px reference)
    local row = HorizontalGroup:new{ align = "center", W.hspace(INSET) }
    for _i, cell in ipairs(cells) do
        local selected = self.panel == cell.id
        -- Selected: render on an opaque white background and invert -> white strokes on black.
        local icon = IconWidget:new{
            file = Theme.icon(cell.icon), width = px(30), height = px(30), alpha = not selected, invert = selected,
        }
        local content = FrameContainer:new{
            bordersize = 0, padding = 0, margin = 0,
            background = selected and Theme.black or Theme.white,
            CenterContainer:new{ dimen = Geom:new{ w = cell_w, h = h }, icon },
        }
        row[#row + 1] = W.tappable(content, function() self:cellAction(cell.id) end)
    end
    return row
end

local function stat_cell(width, big, small)
    return CenterContainer:new{
        dimen = Geom:new{ w = width, h = px(Theme.ref(141)) },
        VerticalGroup:new{
            align = "center",
            W.text(big, Theme.ref(50), { bold = true, max_width = width - px(8) }),
            W.vspace(Theme.ref(6)),
            W.text(small, Theme.font_sub, { max_width = width - px(8) }),
        },
    }
end

local function vrule(h)
    return LineWidget:new{ dimen = Geom:new{ w = math.max(1, px(1)), h = h }, background = Theme.light }
end

function ReaderToolbar:progressPanel(width)
    local state = self.host:chromeState()
    local col_w = math.floor((width - 2) / 3)
    local eta = state.eta_minutes and T(_("About %1 min to finish"), state.eta_minutes) or _("Reading progress")
    local stats = HorizontalGroup:new{
        align = "center",
        stat_cell(col_w, state.percent_text or "0%", eta),
        vrule(px(52)),
        stat_cell(col_w, state.reading_minutes and T(_("%1 min"), state.reading_minutes) or "—", _("Reading time")),
        vrule(px(52)),
        W.tappable(stat_cell(col_w, T(_("%1 notes"), state.notes or 0), _("Notes")), function()
            self:close()
            self.host:showWeReadNotes()
        end),
    }
    local seek = SeekBar:new{ width = width, height = px(29), fraction = state.doc_fraction or 0,
        on_seek = function(fraction) self.host:chromeSeek(fraction) self:refresh() end,
        on_prev = function() self:close() self.host:chromePrevChapter() end,
        on_next = function() self:close() self.host:chromeNextChapter() end }
    -- "翻页间隔  −      30 秒      +": minus right after the label, the value centred
    -- between the buttons, plus at the right edge.
    local label = W.text(_("Page turn interval"), Theme.font_body)
    local button_w = px(44)
    local value_w = math.max(0, width - label:getSize().w - px(14) - 2 * button_w)
    local interval = HorizontalGroup:new{
        align = "center",
        label,
        W.hspace(14),
        W.tappable(CenterContainer:new{ dimen = Geom:new{ w = button_w, h = px(44) }, W.icon("minus", 22) },
            function() self.host:chromeAdjustInterval(-1) self:refresh() end),
        CenterContainer:new{ dimen = Geom:new{ w = value_w, h = px(44) },
            W.text(T(_("%1 s"), state.autoturn_interval or 30), Theme.font_body) },
        W.tappable(CenterContainer:new{ dimen = Geom:new{ w = button_w, h = px(44) }, W.icon("plus", 22) },
            function() self.host:chromeAdjustInterval(1) self:refresh() end),
    }
    local toggle = W.pillButton(state.autoturn_on and _("Stop auto page turn") or _("Start auto page turn"),
        function()
            self.host:chromeToggleAutoTurn()
            self:close()
        end, { width = width, height = Theme.ref(80) })
    -- Spacing measured on the reference reader screenshot.
    local group = VerticalGroup:new{
        align = "left", stats, W.vspace(Theme.ref(29)), seek, W.vspace(Theme.ref(46)), interval, W.vspace(16), toggle,
    }
    if state.download_chapters then
        group[#group + 1] = W.vspace(10)
        group[#group + 1] = W.pillButton(_("Download chapters") .. "  ›", function()
            self:close()
            self.host:chromeDownloadAhead()
        end, { width = width, height = 42 })
    end
    if state.last_chapter then
        group[#group + 1] = W.vspace(10)
        group[#group + 1] = W.pillButton(state.finished and _("Unmark as finished") or _("Mark as finished"),
            function()
                self.host:chromeToggleFinished()
                self:refresh()
            end, { width = width, height = 42 })
    end
    return group
end

-- "名称  −  ━━━━○━━━  +  (50%)" rows of the typeset and device panels; adjust(key, ±1).
-- Sizes from the reference video (z02 typeset: 105 px rows, 184 px label column;
-- z15 device: 151 px rows, bold labels, 97 px label column, the value right-aligned in a
-- 106 px column). The −/+ cells are 84 px wide.
function ReaderToolbar:sliderRow(width, row, adjust, opts)
    opts = opts or {}
    local h = px(opts.height or Theme.ref(105))
    local label_w, button_w = px(opts.label_w or Theme.ref(184)), px(Theme.ref(84))
    local value_w = opts.values and px(Theme.ref(106)) or 0
    local bar_w = width - label_w - 2 * button_w - value_w
    local group = HorizontalGroup:new{
        align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = label_w, h = h },
            W.text(row.label, opts.label_size or Theme.font_row_title - 1,
                { bold = opts.label_bold, max_width = label_w }) },
        W.tappable(CenterContainer:new{ dimen = Geom:new{ w = button_w, h = h }, W.icon("minus", 22) },
            function() adjust(row.key, -1) self:refresh() end),
        ValueBar:new{ width = bar_w, height = px(Theme.ref(34)), fraction = row.fraction or 0 },
        W.tappable(CenterContainer:new{ dimen = Geom:new{ w = button_w, h = h }, W.icon("plus", 22) },
            function() adjust(row.key, 1) self:refresh() end),
    }
    if opts.values then
        group[#group + 1] = RightContainer:new{ dimen = Geom:new{ w = value_w, h = h },
            W.text(row.value_text or "", Theme.font_sub + 1) }
    end
    -- opts.hold(key): a long press anywhere on the row (the −/+ cells keep their taps).
    if opts.hold then return W.tappable(group, nil, function() opts.hold(row.key) end) end
    return group
end

--- Long press on a 排版 row: its value becomes the default for new books, as a long press in
--- KOReader's own bottom menu does.
function ReaderToolbar:makeTypesetDefault(key)
    local label, value = self.host:chromeSetTypesetDefault(key)
    if label then W.toast(T(_("Default for new books: %1 %2"), label, value)) end
end

-- A small labelled switch of the 排版 title row (划线想法, 首行缩进).
local function titleSwitch(label, on, callback, hold_callback)
    return W.tappable(HorizontalGroup:new{
        align = "center",
        W.text(label, Theme.ref(29)),
        W.hspace(Theme.ref(24)),
        W.switch(on, { small = true }),
        W.hspace(Theme.ref(3)),
    }, callback, hold_callback)
end

function ReaderToolbar:typesetPanel(width)
    local switches = HorizontalGroup:new{ align = "center" }
    -- 划线想法: this book's underlines, thoughts and notes in the text (airead.ui.annotation_switches),
    -- when the document belongs to a WeRead book. Off while the master switch is; a tap then says
    -- where to turn that on.
    local book = self.host.chromeBookAnnotations and self.host:chromeBookAnnotations()
    if book then
        switches[#switches + 1] = titleSwitch(_("Underlines and thoughts"), book.on and book.master, function()
            local changed, on, guided, why = self.host:toggleBookAnnotations()
            if why == "master_off" then
                W.toast(_("Turn on “Underlines, thoughts and notes” in Me → Settings → Reading settings first"))
            elseif changed and not guided then
                W.toast(on and _("Underlines shown in this book") or _("Underlines hidden in this book"))
            end
            self:refresh()
        end)
        switches[#switches + 1] = W.hspace(Theme.ref(48))
    end
    switches[#switches + 1] = titleSwitch(_("First-line indent"), self.host:chromeIndentOn(), function()
        self.host:chromeToggleIndent()
        self:refresh()
    end, function() self:makeTypesetDefault("indent") end)
    -- Proportions from the reference video (z02): a 96 px title row with a rule under it,
    -- six rows, then the two 84 px pill buttons.
    local group = VerticalGroup:new{
        align = "left",
        W.spread(width, W.text(_("Typesetting"), Theme.font_row_title, { bold = true }), switches,
            px(Theme.ref(96))),
        W.hline(width, Theme.light),
        W.vspace(Theme.ref(11)),
    }
    local adjust = function(key, delta) self.host:chromeAdjustTypeset(key, delta) end
    local hold = function(key) self:makeTypesetDefault(key) end
    for _i, row in ipairs(self.host:chromeTypesetRows()) do
        group[#group + 1] = self:sliderRow(width, row, adjust, { hold = hold })
    end
    -- "Noto Serif ›" (fonts) and "阅读状态栏 ›" as in the reference App, then KOReader's own
    -- bottom menu, for its settings and defaults.
    group[#group + 1] = W.vspace(Theme.ref(12))
    group[#group + 1] = W.pillButton(self.host:chromeFontName() .. "  ›", function() self.host:chromeShowFonts() end,
        { width = width, height = Theme.ref(84), size = Theme.font_body })
    group[#group + 1] = W.vspace(Theme.ref(10))
    group[#group + 1] = W.pillButton(_("Reading status bar") .. "  ›", function()
        self.host:chromeShowStatusSettings()
    end, { width = width, height = Theme.ref(84), size = Theme.font_body })
    group[#group + 1] = W.vspace(Theme.ref(10))
    group[#group + 1] = W.pillButton(_("KOReader typesetting") .. "  ›", function()
        self.host:chromeShowKOReaderConfig()
    end, { width = width, height = Theme.ref(84), size = Theme.font_body })
    return group
end

--- 设备控制: 亮度 / 色温 sliders (when the device has them), Wi-Fi and 夜间模式 switches.
-- Layout from the reference video (z15): a centred page-size title in a 119 px band,
-- then settings-style rows 153 px apart with rules between them; the last row ends on the
-- toolbar's own rule. The content is inset like the settings pages (DEVICE_INSET more).
local DEVICE_INSET = Theme.ref(12)

function ReaderToolbar:devicePanel(width)
    local inner = width - 2 * px(DEVICE_INSET)
    local rows = VerticalGroup:new{ align = "left" }
    local adjust = function(key, delta) self.host:chromeAdjustDevice(key, delta) end
    local sliders, switches = self.host:chromeDeviceRows(), self.host:chromeDeviceSwitches()
    for index, row in ipairs(sliders) do
        rows[#rows + 1] = self:sliderRow(inner, row, adjust, { values = true, height = Theme.ref(151),
            label_w = Theme.ref(97), label_size = Theme.font_row_title, label_bold = true })
        if index < #sliders or #switches > 0 then rows[#rows + 1] = W.hline(inner, Theme.light) end
    end
    self.wifi_shown = nil
    for index, switch in ipairs(switches) do
        if switch.key == "wifi" then self.wifi_shown = switch.on end
        rows[#rows + 1] = W.toggleRow(inner, switch.title, switch.subtitle, switch.on, function()
            self:toggleDeviceSwitch(switch.key)
        end, { rule = index < #switches })
    end
    return VerticalGroup:new{
        align = "left",
        CenterContainer:new{ dimen = Geom:new{ w = width, h = px(Theme.ref(116)) },
            W.text(_("Device controls"), Theme.font_page_title, { bold = true }) },
        W.vspace(Theme.ref(3)),
        HorizontalGroup:new{ W.hspace(DEVICE_INSET), rows },
    }
end

function ReaderToolbar:toggleDeviceSwitch(key)
    self.host:chromeToggleDeviceSwitch(key)
    self:refresh()
    if key == "wifi" then self:followWifi() end
end

-- A Wi-Fi tap only starts the change: a Kindle loads or unloads its Wi-Fi module first (KOReader
-- says NetworkConnected / NetworkDisconnected once done), Android only opens its Wi-Fi settings
-- (KOReader says Resume when it is back). Read once at the tap, the switch kept the old state and
-- the next tap painted the first change while starting another. The device panel follows the
-- device's Wi-Fi: on those events, and for a while after a tap or a return by looking twice a
-- second; it repaints only when the state differs from the switch shown.
local WIFI_LOOK_SECONDS = 0.5
local WIFI_LOOKS = 40

--- Repaint the device panel when the device's Wi-Fi state is not the one its switch shows.
function ReaderToolbar:syncWifi()
    if self.closed or self.panel ~= "device" then return false end
    for _i, switch in ipairs(self.host:chromeDeviceSwitches()) do
        if switch.key == "wifi" then
            if switch.on == self.wifi_shown then return false end
            self:refresh()
            -- The top bar's Wi-Fi icon too (reader_chrome).
            if self.host.chromeWifiChanged then self.host:chromeWifiChanged() end
            return true
        end
    end
    return false
end

function ReaderToolbar:followWifi()
    self.wifi_looks = WIFI_LOOKS
    if self.wifi_look then return end -- already looking: the count starts again
    self.wifi_look = function()
        if self.closed or self.panel ~= "device" then
            self.wifi_look = nil
            return
        end
        self:syncWifi()
        self.wifi_looks = self.wifi_looks - 1
        if self.wifi_looks > 0 then
            UIManager:scheduleIn(WIFI_LOOK_SECONDS, self.wifi_look)
        else
            self.wifi_look = nil
        end
    end
    UIManager:scheduleIn(WIFI_LOOK_SECONDS, self.wifi_look)
end

function ReaderToolbar:onNetworkConnected() self:syncWifi() end
function ReaderToolbar:onNetworkDisconnected() self:syncWifi() end

-- Back from Android's Wi-Fi settings (or awake again): the connection may still be settling.
function ReaderToolbar:onResume()
    if self.closed or self.panel ~= "device" then return end
    self:syncWifi()
    self:followWifi()
end

function ReaderToolbar:build()
    local width = self.screen_w
    local inner = width - 2 * px(INSET)
    local stack = VerticalGroup:new{ align = "left" }
    if self.panel then
        local content = self.panel == "progress" and self:progressPanel(inner)
            or self.panel == "typeset" and self:typesetPanel(inner)
            or self:devicePanel(inner)
        -- No rule above the panel: it simply covers the page (reference style).
        stack[#stack + 1] = FrameContainer:new{
            bordersize = 0, margin = 0, background = Theme.white,
            padding_left = px(INSET), padding_right = px(INSET),
            padding_top = self.panel == "progress" and px(Theme.ref(33))
                or self.panel == "typeset" and px(Theme.ref(16)) or 0,
            padding_bottom = self.panel == "progress" and px(16)
                or self.panel == "typeset" and px(Theme.ref(21)) or 0,
            content,
        }
    else
        stack[#stack + 1] = W.hline(width, Theme.light)
    end
    stack[#stack + 1] = HorizontalGroup:new{ W.hspace(INSET), W.hline(inner, Theme.light) }
    stack[#stack + 1] = self:toolbarRow()
    local frame = FrameContainer:new{ bordersize = 0, padding = 0, margin = 0, background = Theme.white, stack }
    local h = frame:getSize().h
    frame.overlap_offset = { 0, self.screen_h - h }
    self.panel_rect = Geom:new{ x = 0, y = self.screen_h - h, w = width, h = h }
    self[1] = OverlapGroup:new{ dimen = self.dimen:copy(), allow_mirroring = false, frame }
end

function ReaderToolbar:refresh()
    local old = self.panel_rect
    self:build()
    local region = self.panel_rect
    if old and old.h > region.h then region = old end
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = region.y, w = region.w, h = region.h })
    -- The page area uncovered by a shrinking panel must repaint too.
    if old and old.h > self.panel_rect.h then UIManager:setDirty("all", "ui", old) end
end

function ReaderToolbar:onTapOutsideToolbar(_arg, ges)
    -- The toolbar spans the full width at the bottom: taps below its top edge stay inside.
    if ges and ges.pos and self.panel_rect and ges.pos.y >= self.panel_rect.y then return true end
    self:close()
    return true
end

function ReaderToolbar:onCloseToolbar()
    self:close()
    return true
end

function ReaderToolbar:close()
    if self.closed then return end
    self.closed = true
    if self.wifi_look then
        UIManager:unschedule(self.wifi_look)
        self.wifi_look = nil
    end
    UIManager:close(self, "ui", self.panel_rect)
    if self.on_close then self.on_close() end
end

function ReaderToolbar:onShow()
    UIManager:setDirty(self, "ui", self.panel_rect)
    return true
end

return ReaderToolbar
