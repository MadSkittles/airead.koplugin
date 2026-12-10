--[[--
Shared widgets of the App-style UI: tappable wrapper, status bar, bottom
navigation with the page pill, search bar, page/section titles, pill buttons,
entry rows and a black toast. Layout follows the reference screenshots; sizes come from
airead.ui.app.theme.
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Theme = require("airead.ui.app.theme")

local px = Theme.px
local W = {}

--- Wrap `widget` so taps (and optionally holds) call back. Callbacks run on the
-- next tick so the tap gesture finishes before views are replaced.
local Tappable = InputContainer:extend{
    callback = nil,
    hold_callback = nil,
}

function Tappable:init()
    local size = self[1]:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
    self.ges_events = {}
    if self.callback then
        self.ges_events.TapApp = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } }
    end
    if self.hold_callback then
        self.ges_events.HoldApp = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } }
    end
end

--- Its own tap and hold stay with it. KOReader sends an event to the children first: a
--- Tappable inside (a row's − cell) took the row's long press, and a row with a tap would have
--- pressed − for a tap on its label. The gesture itself still reaches the innermost first.
function Tappable:handleEvent(event)
    if event.handler == "onTapApp" or event.handler == "onHoldApp" then
        return self[event.handler](self)
    end
    return InputContainer.handleEvent(self, event)
end

function Tappable:onTapApp()
    if self.callback then UIManager:nextTick(self.callback) end
    return true
end

function Tappable:onHoldApp()
    if self.hold_callback then UIManager:nextTick(self.hold_callback) end
    return true
end

W.Tappable = Tappable

function W.tappable(widget, callback, hold_callback)
    if not callback and not hold_callback then return widget end
    return Tappable:new{ widget, callback = callback, hold_callback = hold_callback }
end

function W.text(text, size, opts)
    opts = opts or {}
    return TextWidget:new{
        text = text or "",
        face = Theme.face(size or Theme.font_body),
        bold = opts.bold,
        fgcolor = opts.color or Theme.black,
        max_width = opts.max_width,
        padding = opts.padding or 0,
    }
end

function W.icon(name, size, opts)
    opts = opts or {}
    return IconWidget:new{
        file = Theme.icon(name),
        width = px(size or Theme.icon_size),
        height = px(size or Theme.icon_size),
        alpha = true,
        dim = opts.dim,
    }
end

function W.hspace(units) return HorizontalSpan:new{ width = px(units) } end
function W.vspace(units) return VerticalSpan:new{ width = px(units) } end

function W.hline(width, color, thickness)
    return LineWidget:new{
        dimen = Geom:new{ w = width, h = thickness or math.max(1, px(1)) },
        background = color or Theme.light,
    }
end

-- Horizontal filler so `left` and `right` hug opposite edges of `width`.
function W.spread(width, left, right, height)
    local rw = right:getSize().w
    local h = height or math.max(left:getSize().h, right:getSize().h)
    return HorizontalGroup:new{
        align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = math.max(0, width - rw), h = h }, left },
        RightContainer:new{ dimen = Geom:new{ w = rw, h = h }, right },
    }
end

------------------------------------------------------------------------------
-- Battery glyph: outline, nub and a fill proportional to the charge.
local Battery = Widget:extend{ level = nil, width = 0, height = 0 }

function Battery:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

-- Upright battery as the reference status bar draws it: a small cap on top of a solid
-- body; the part that is used up shows as a white band at the top of the body.
function Battery:paintTo(bb, x, y)
    local w, h = self.width, self.height
    local cap_h = math.max(2, math.floor(h * 0.09 + 0.5))
    local cap_w = math.max(2, math.floor(w * 0.5 + 0.5))
    local stroke = math.max(1, math.floor(w * 0.16 + 0.5))
    local radius = math.max(1, math.floor(w * 0.15 + 0.5))
    bb:paintRect(x + math.floor((w - cap_w) / 2), y, cap_w, cap_h, Theme.black)
    local body_y, body_h = y + cap_h, h - cap_h
    bb:paintRoundedRect(x, body_y, w, body_h, Theme.black, radius)
    local level = math.max(0, math.min(100, tonumber(self.level) or 0))
    local empty = math.floor((body_h - 2 * stroke) * (100 - level) / 100 + 0.5)
    if empty > 0 then
        bb:paintRect(x + stroke, body_y + stroke, w - 2 * stroke, empty, Theme.white)
    end
end

local function battery_level()
    local ok, power = pcall(function() return Device:getPowerDevice() end)
    if not ok or not power or not Device:hasBattery() then return nil end
    local ok_cap, cap = pcall(power.getCapacity, power)
    return ok_cap and tonumber(cap) or nil
end

local function wifi_on()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok then return false end
    local ok_on, on = pcall(NetworkMgr.isWifiOn, NetworkMgr)
    return ok_on and on
end

--- Battery glyph + percentage, then the Wi-Fi icon (when Wi-Fi is on), in the reference
-- order. opts = { wifi = bool, battery = bool } (both shown when nil).
function W.deviceStatus(opts)
    opts = opts or {}
    local group = HorizontalGroup:new{ align = "center" }
    local level = opts.battery ~= false and battery_level() or nil
    if level then
        group[#group + 1] = Battery:new{ level = level, width = px(7.5), height = px(12.5) }
        group[#group + 1] = W.hspace(7)
        group[#group + 1] = W.text(string.format("%d%%", level), Theme.font_status)
    end
    if opts.wifi ~= false and wifi_on() then
        if #group > 0 then group[#group + 1] = W.hspace(8.3) end
        group[#group + 1] = W.icon("wifi", 13.4)
    end
    return group
end

--- Status bar: time on the left, Wi-Fi + battery + percentage on the right.
function W.statusBar(width)
    local h = px(Theme.status_h)
    local margin = px(Theme.status_margin)
    local time = W.text(os.date("%H:%M"), Theme.font_status)
    local right = W.deviceStatus()
    return CenterContainer:new{
        dimen = Geom:new{ w = width, h = h },
        W.spread(width - 2 * margin, time, right, h),
    }
end

------------------------------------------------------------------------------
--- Page pill "∧ | ∨". `page`/`count` decide which half is enabled.
function W.pagePill(page, count, on_prev, on_next)
    local h = px(41.4)
    local half = px(61.5)
    local stroke = px(Theme.pill_border)
    local function half_button(icon, enabled, callback)
        local content = CenterContainer:new{
            dimen = Geom:new{ w = half, h = h - 2 * stroke },
            W.icon(enabled and icon or icon .. "-disabled", 26),
        }
        return enabled and W.tappable(content, callback) or content
    end
    return FrameContainer:new{
        bordersize = stroke,
        radius = math.floor(h / 2),
        padding = 0,
        margin = 0,
        background = Theme.white,
        HorizontalGroup:new{
            align = "center",
            half_button("chevron-up", page > 1, on_prev),
            LineWidget:new{ dimen = Geom:new{ w = stroke, h = h - 2 * stroke }, background = Theme.black },
            half_button("chevron-down", page < count, on_next),
        },
    }
end

--- Bottom navigation: tab icons on the left (active tab filled), page pill on the right.
-- tabs = { { name = "store", icon = "compass" }, ... }; active = name;
-- pager = nil or { page, count, on_prev, on_next }; extra = optional widget before the pill.
function W.navBar(width, tabs, active, on_tab, pager, extra)
    local h = px(Theme.nav_h)
    local left = HorizontalGroup:new{ align = "center" }
    -- Reference spacing: tab icons 96 units apart, the first centred 48 units in.
    for index, tab in ipairs(tabs) do
        if index > 1 then left[#left + 1] = W.hspace(Theme.nav_gap) end
        local icon = W.icon(tab.icon .. (tab.name == active and "-filled" or ""), Theme.nav_icon)
        left[#left + 1] = W.tappable(
            CenterContainer:new{ dimen = Geom:new{ w = px(Theme.nav_cell), h = h }, icon },
            function() if on_tab then on_tab(tab.name) end end)
    end
    local right = HorizontalGroup:new{ align = "center" }
    if extra then
        right[#right + 1] = extra
        right[#right + 1] = W.hspace(18)
    end
    -- The page pill shows on every paged view, both arrows gray on a single page.
    if pager and pager.count then
        right[#right + 1] = W.pagePill(pager.page, pager.count, pager.on_prev, pager.on_next)
    end
    return VerticalGroup:new{
        align = "left",
        W.hline(width, Theme.light, Theme.hairline()),
        HorizontalGroup:new{
            align = "center",
            W.hspace(Theme.nav_left),
            W.spread(width - px(Theme.nav_left) - px(Theme.nav_right), left, right, h),
        },
    }
end

------------------------------------------------------------------------------
--- Full-width rounded search bar with a placeholder (or the current keyword, followed by
-- a "×" that calls opts.on_clear). opts.bold: the keyword in bold (书城 search).
function W.searchBar(width, text, callback, opts)
    opts = opts or {}
    local h = px(Theme.search_h)
    local stroke = px(Theme.border)
    local has_text = text and text ~= ""
    local clear = has_text and opts.on_clear
    local label = has_text and text or opts.placeholder or ""
    local content = HorizontalGroup:new{
        align = "center",
        W.hspace(14),
        W.icon("search", 20),
        W.hspace(12),
        W.text(label, Theme.font_body, {
            bold = has_text and opts.bold,
            color = has_text and Theme.black or Theme.gray,
            max_width = width - px(80) - (clear and px(40) or 0),
        }),
    }
    if clear then
        content[#content + 1] = W.tappable(CenterContainer:new{
            dimen = Geom:new{ w = px(40), h = h - 2 * stroke }, W.text("×", Theme.font_body),
        }, opts.on_clear)
    end
    local bar = FrameContainer:new{
        bordersize = stroke,
        radius = math.floor(h / 2),
        padding = 0,
        margin = 0,
        background = Theme.white,
        LeftContainer:new{ dimen = Geom:new{ w = width - 2 * stroke, h = h - 2 * stroke }, content },
    }
    return W.tappable(bar, callback)
end

--- Icon + label action (e.g. "⊕ 导入").
function W.iconText(icon, label, callback, opts)
    opts = opts or {}
    local group = HorizontalGroup:new{
        align = "center",
        W.icon(icon, opts.icon_size or Theme.icon_size),
        W.hspace(3.9),
        W.text(label, opts.size or Theme.font_action, { bold = opts.bold ~= false }),
    }
    return W.tappable(group, callback)
end

--- Rounded outline pill button (e.g. "⟳ 换一批", "立即同步"). opts: { height, width, icon,
-- icon_size, icon_gap, pad_left (content starts there instead of being centered), size,
-- filled, inverted, disabled, quiet }
function W.pillButton(label, callback, opts)
    opts = opts or {}
    local h = px(opts.height or 38)
    local inner = HorizontalGroup:new{ align = "center" }
    if opts.pad_left then inner[#inner + 1] = W.hspace(opts.pad_left) end
    if opts.icon then
        inner[#inner + 1] = W.icon(opts.icon, opts.icon_size or 20)
        inner[#inner + 1] = W.hspace(opts.icon_gap or 8)
    end
    inner[#inner + 1] = W.text(label, opts.size or Theme.font_body,
        { bold = not opts.quiet, color = (opts.disabled or opts.quiet) and Theme.gray or nil })
    local width = opts.width or (inner:getSize().w + px(36))
    local stroke = opts.filled and 0 or opts.quiet and Theme.hairline() or px(Theme.border)
    local pill = FrameContainer:new{
        bordersize = stroke,
        -- gray ring and label (清理缓存, 1.0.0); quiet: light ring, gray label (书籍详情, 1.0.0)
        color = opts.disabled and Theme.gray or opts.quiet and Theme.light or nil,
        radius = math.floor(h / 2),
        padding = 0,
        margin = 0,
        background = opts.filled and Theme.light or opts.inverted and Theme.black or Theme.white,
        (opts.pad_left and LeftContainer or CenterContainer):new{
            dimen = Geom:new{ w = width - 2 * stroke, h = h - 2 * stroke }, inner,
        },
    }
    if opts.disabled then return pill end -- gray, not tappable (e.g. 清理 with nothing to clear)
    return W.tappable(pill, callback)
end

--- Page title row: big bold title on the left, actions (list of widgets) on the right.
-- opts.back_callback adds a "(<)" button before the title (folder / sub pages).
function W.titleRow(width, title, actions, opts)
    opts = opts or {}
    local title_widget = W.text(title, opts.size or Theme.font_title, { bold = true })
    if opts.back_callback then
        title_widget = W.tappable(HorizontalGroup:new{
            align = "center",
            W.icon("back-circle", math.floor((opts.size or Theme.font_title) * 1.1)),
            W.hspace(10),
            title_widget,
        }, opts.back_callback)
    end
    local right = HorizontalGroup:new{ align = "center" }
    for index, action in ipairs(actions or {}) do
        if index > 1 then right[#right + 1] = W.hspace(opts.action_gap or 26) end
        right[#right + 1] = action
    end
    -- The reference actions stop short of the page margin (23 px on a 1072 px screen).
    if #right > 0 then right[#right + 1] = W.hspace(opts.right_pad or 11.9) end
    local h = math.max(title_widget:getSize().h, right:getSize().h) + px(opts.padding or 16)
    return W.spread(width, title_widget, right, h)
end

--- Section title with a 2 px light rule below (e.g. "最近阅读", "猜你喜欢 [换一批]"): page-title
-- size and the action flush with the margin, as on the reference store.
-- opts: { padding = row padding, after = space below the rule } (design units)
function W.sectionTitle(width, title, action, opts)
    opts = opts or {}
    local row = W.titleRow(width, title, action and { action } or nil,
        { size = Theme.font_title, padding = opts.padding or Theme.ref(26), right_pad = 0 })
    return VerticalGroup:new{
        align = "left",
        row,
        W.hline(width, Theme.light),
        W.vspace(opts.after or Theme.ref(32)),
    }
end

--- Profile entry row: icon, bold title, gray subtitle, chevron, separator below.
function W.entryRow(width, icon, title, subtitle, callback)
    -- Reference profile rows: 154 px apart (with the 2 px rule) on a 1072 px screen, text
    -- 22 px after the icon cell, the chevron 24 px in from the margin.
    local h = px(Theme.ref(154))
    local icon_box = CenterContainer:new{ dimen = Geom:new{ w = px(44), h = h }, W.icon(icon, 30) }
    local text_gap = Theme.ref(22)
    local text_w = width - px(44) - px(text_gap) - px(40)
    local texts = VerticalGroup:new{
        align = "left",
        W.text(title, Theme.font_row_title, { bold = true, max_width = text_w }),
        W.vspace(Theme.ref(9)),
        W.text(subtitle or "", Theme.font_sub, { color = Theme.black, max_width = text_w }),
    }
    local left = HorizontalGroup:new{ align = "center", icon_box, W.hspace(text_gap), texts }
    local chevron = HorizontalGroup:new{ align = "center", W.icon("chevron-right", 21), W.hspace(Theme.ref(14)) }
    local row = VerticalGroup:new{
        align = "left",
        W.spread(width, left, chevron, h),
        W.hline(width, Theme.light),
    }
    return W.tappable(row, callback)
end

--- Text-only list row: bold title, optional gray subtitle, chevron, separator below.
function W.listRow(width, title, subtitle, callback, opts)
    opts = opts or {}
    local h = px(opts.height or 64)
    local text_w = width - px(40)
    local texts = VerticalGroup:new{
        align = "left",
        W.text(title, opts.title_size or Theme.font_body + 2, { bold = true, max_width = text_w }),
    }
    if subtitle and subtitle ~= "" then
        texts[#texts + 1] = W.vspace(4)
        texts[#texts + 1] = W.text(subtitle, Theme.font_sub, { color = Theme.gray, max_width = text_w })
    end
    local row = VerticalGroup:new{
        align = "left",
        W.spread(width, texts, W.icon("chevron-right", 19), h),
        W.hline(width, Theme.light),
    }
    return W.tappable(row, callback)
end

--- Toggle switch (reference style): black track with a white knob on the right when
-- on; outline track with a black knob on the left when off.
-- Sizes from the reference video: 99x53 px on the settings rows, 86x45 px in the
-- typesetting panel (opts.small); a 4 px ring, the knob 6 px inside it.
function W.switch(on, opts)
    local small = opts and opts.small
    local w, h = px(Theme.ref(small and 86 or 99)), px(Theme.ref(small and 45 or 53))
    local border = math.max(1, px(2))
    local pad = px(Theme.ref(small and 5 or 6))
    local knob_size = h - 2 * border - 2 * pad
    local knob = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0, radius = math.floor(knob_size / 2),
        background = on and Theme.white or Theme.black,
        Widget:new{ dimen = Geom:new{ w = knob_size, h = knob_size } },
    }
    local inner = Geom:new{ w = w - 2 * border - 2 * pad, h = knob_size }
    return FrameContainer:new{
        bordersize = border, color = Theme.black, margin = 0, radius = math.floor(h / 2),
        padding = pad, background = on and Theme.black or Theme.white,
        on and RightContainer:new{ dimen = inner, knob } or LeftContainer:new{ dimen = inner, knob },
    }
end

--- Centred bold title band at the top of secondary pages (设置, 阅读设置, 账户, ...): the
-- reference pages have no status bar, the title's ink is centred 60 px down in a 122 px
-- band.
-- `height` (design units) overrides the band for pages laid out tighter (阅读状态栏, 四角长按).
function W.pageTitle(width, title, height)
    return VerticalGroup:new{
        align = "left",
        CenterContainer:new{
            dimen = Geom:new{ w = width, h = px(Theme.ref(120)) },
            W.text(title, Theme.font_page_title, { bold = true, max_width = width }),
        },
        W.vspace((height or Theme.ref(122)) - Theme.ref(120)),
    }
end

-- Settings rows (reference 1.0.0 video): 152 px apart with the 2 px rule, the bold
-- title's ink 20 px below the row top and the subtitle under it; the switch or chevron is
-- centred vertically.
local SETTING_ROW_H = Theme.ref(150)
local SETTING_TEXT_TOP = Theme.ref(11)

--- Settings row: bold title, subtitle (black), `right` widget (switch, chevron) and a rule
-- below. opts: { rule = false (none, e.g. above the reader toolbar's own rule), height,
-- text_top (design units; pages with tighter rows, e.g. 四角长按), sub_size (清理缓存) }
function W.settingRow(width, title, subtitle, right, callback, opts)
    opts = opts or {}
    local h = px(opts.height or SETTING_ROW_H)
    local rs = right:getSize()
    local text_w = width - rs.w - px(12)
    local texts = VerticalGroup:new{
        align = "left",
        W.text(title, Theme.font_row_title, { bold = true, max_width = text_w }),
    }
    if subtitle and subtitle ~= "" then
        texts[#texts + 1] = W.vspace(Theme.ref(10))
        texts[#texts + 1] = W.text(subtitle, opts.sub_size or Theme.font_sub, { max_width = text_w })
    end
    texts.overlap_offset = { 0, px(opts.text_top or SETTING_TEXT_TOP) }
    right.overlap_offset = { width - rs.w, math.floor((h - rs.h) / 2) }
    local row = VerticalGroup:new{
        align = "left",
        OverlapGroup:new{ dimen = Geom:new{ w = width, h = h }, allow_mirroring = false, texts, right },
    }
    if opts.rule ~= false then row[#row + 1] = W.hline(width, Theme.light) end
    return W.tappable(row, callback)
end

--- Settings row with a switch (its right edge 4 px inside the rule's end).
function W.toggleRow(width, title, subtitle, on, callback, opts)
    local switch = HorizontalGroup:new{ align = "center", W.switch(on), W.hspace(Theme.ref(4)) }
    return W.settingRow(width, title, subtitle, switch, callback, opts)
end

--- Settings row with a chevron (opens a sub page or a picker).
function W.linkRow(width, title, subtitle, callback, opts)
    local chevron = HorizontalGroup:new{ align = "center", W.icon("chevron-right", 21), W.hspace(Theme.ref(36)) }
    return W.settingRow(width, title, subtitle, chevron, callback, opts)
end

------------------------------------------------------------------------------
--- Black toast with white text near the bottom (reference feedback style).
-- The toast on screen ({ close }), replaced by the next one: two in a row were drawn over each
-- other in the same place and neither could be read.
local current_toast

function W.toast(text, timeout)
    if current_toast then
        UIManager:unschedule(current_toast.close)
        current_toast.close()
    end
    local Screen = Device.screen
    -- 1.0.0 video: a square black box 91 px high, 32 px white text with 20 px on the sides,
    -- its bottom 182 px above the bottom of the screen (reader and App pages alike).
    local label = TextWidget:new{ text = text or "", face = Theme.face(Theme.ref(32)), fgcolor = Theme.white, padding = 0 }
    local box = FrameContainer:new{
        background = Theme.black,
        bordersize = 0,
        padding = 0,
        CenterContainer:new{
            dimen = Geom:new{ w = label:getSize().w + 2 * px(Theme.ref(20.5)), h = px(Theme.ref(91)) },
            label,
        },
    }
    local size = box:getSize()
    local x = math.floor((Screen:getWidth() - size.w) / 2)
    local y = Screen:getHeight() - px(Theme.ref(182)) - size.h
    local region = Geom:new{ x = x, y = y, w = size.w, h = size.h }
    box.covers_fullscreen = false
    -- A KOReader toast never takes input: a tap while it shows still reaches the page below.
    box.toast = true
    UIManager:show(box, "fast", region, x, y)
    local entry = {}
    entry.close = function()
        if current_toast == entry then current_toast = nil end
        UIManager:close(box, "fast", region)
    end
    current_toast = entry
    UIManager:scheduleIn(timeout or 1.6, entry.close)
    return box
end

return W
