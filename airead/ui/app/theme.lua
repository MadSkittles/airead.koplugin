--[[--
Shared look of the App-style UI (store / shelf / me tabs and secondary pages).

Sizes are design units for a 600 px wide screen; `Theme.px()` scales them with
`Screen:scaleBySize()` (1072x1448 @ 300 dpi scales by ~1.8). Font sizes are in the
same units because `Font:getFace()` scales by the screen as well.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Screen = Device.screen

local Theme = {
    -- layout (design units)
    status_h = 28.5,    -- status bar (time | battery% wifi): 51 px on a 1072 px screen
    status_margin = 20, -- status bar sides (narrower than the page margin)
    nav_h = 62,         -- bottom navigation bar (111 px)
    margin = 23.5,      -- page side margin (42 px)
    gap = 12,           -- default spacing
    search_h = 40,      -- rounded search bar (72 px)
    row_h = 84,         -- profile entry row
    icon_size = 23.5,   -- inline icons (title actions; 42 px)
    nav_icon = 34.6,    -- bottom tab icons (62 px box)
    nav_cell = 52,      -- tappable cell around a tab icon
    nav_gap = 44,       -- between tab cells (icons 96 units apart)
    nav_left = 22,      -- bottom bar margins (the page pill sits closer to the edge)
    nav_right = 13.9,
    border = 1.1,       -- search bar / pill button border (design units; 2 px on a 1072 px screen)
    pill_border = 1.6,  -- page pill "∧ | ∨" border (3 px)
    -- fonts (design units)
    font_name = 32,     -- profile nickname
    font_title = 27.5,  -- page title "书架"
    font_section = 24,  -- section title "最近阅读"
    font_action = 20,   -- title action buttons "导入"
    font_body = 17,     -- tile titles, row titles
    font_row_title = 22, -- bold titles of entry / settings rows (40 px)
    font_sub = 15,      -- subtitles, counts
    font_status = 14,   -- status bar
    -- colors
    black = Blitbuffer.COLOR_BLACK,
    white = Blitbuffer.COLOR_WHITE,
    gray = Blitbuffer.COLOR_DARK_GRAY,
    light = Blitbuffer.COLOR_LIGHT_GRAY,
}

local icons_dir = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../../icons/app/"

--- Scale design units to device pixels.
function Theme.px(units)
    return Screen:scaleBySize(units)
end

-- The closed-source screenshots are 1072 px wide (600 design units -> 1.7867 px per unit).
local REFERENCE_SCALE = 1072 / 600

--- Design units for a size measured in pixels on the 1072 px reference screenshots:
-- Theme.px(Theme.ref(n)) == n there, and it scales like any design size elsewhere.
function Theme.ref(pixels)
    return (pixels - 0.05) / REFERENCE_SCALE
end

-- Centred bold title of secondary pages and of the 设备控制 panel (46 px).
Theme.font_page_title = Theme.ref(46)

local unit_px = nil

--- Design units for a size in pixels of this screen (sizes computed from the layout).
function Theme.unitsFor(pixels)
    unit_px = unit_px or Screen:scaleBySize(10000) / 10000
    return (pixels - 0.05) / unit_px
end

--- 1 px rules and frames on the reference screen (folder tiles, the bottom bar rule).
function Theme.hairline()
    return math.max(1, math.floor(Screen:scaleBySize(1) / 2))
end

-- 字体大小 (App interface text, set in 设置): 小 / 标准 / 大 / 特大. Reading typesetting is
-- separate (阅读工具栏 → A).
Theme.FONT_SCALES = { 0.9, 1, 1.1, 1.2 }
local font_scale = 1

function Theme.setFontScale(scale)
    scale = tonumber(scale)
    if not scale then
        font_scale = 1
        return
    end
    font_scale = math.max(Theme.FONT_SCALES[1], math.min(Theme.FONT_SCALES[#Theme.FONT_SCALES], scale))
end

function Theme.fontScale()
    return font_scale
end

function Theme.face(size)
    -- At the standard scale fractional design sizes are kept (Font:getFace scales them to
    -- whole pixels); scaled sizes are rounded.
    local scaled = size * font_scale
    if font_scale ~= 1 then scaled = math.floor(scaled + 0.5) end
    return Font:getFace("cfont", scaled)
end

function Theme.icon(name)
    return icons_dir .. name .. ".svg"
end

function Theme.screenSize()
    return Screen:getWidth(), Screen:getHeight()
end

return Theme
