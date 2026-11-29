--[[--
导入书籍 guide as in the closed-source 1.0.0 video: a framed card on a blank screen with
"从手机中导入" and "从电脑中导入", each with its steps and an illustration, and × below the
card. × or Back closes it. Measured on the 1072 x 1448 frame and scaled down as a whole when
the screen is smaller (e.g. landscape).
]]

local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local function _(text) return I18n.tr(text) end
local px = Theme.px
local Screen = Device.screen

-- Reference layout (px on the 1072 x 1448 frame), relative to the card's top-left corner.
local CARD_Y, CARD_W, CARD_H, BORDER, PAD = 102, 873, 1117, 2, 26
local ART_W, ART_H = 817, 328
local SECTIONS = {
    { title = "Import from phone", steps = "Open the WeRead app on your phone → Bookshelf → Import.",
      art = "import-phone", title_y = 28, steps_y = 97, art_y = 198,
      -- the "⊕ 导入" callout: its label right of the ⊕, centred on the callout
      callout = { text = "Import", x = 430, cy = 161.5 } },
    { title = "Import from computer", steps = "Open r.qq.com in a computer browser → Send books to phone.",
      art = "import-computer", title_y = 557, steps_y = 626, art_y = 728,
      callout = { text = "Send books to phone", cx = 458.5, cy = 84.5 } },
}
local TITLE_SIZE, STEPS_SIZE, CALLOUT_SIZE = 40, 26, 29
local CLOSE_Y, CLOSE_SIZE = 1273, 45 -- the × box (its cross is 36 px wide)

local ImportGuide = InputContainer:extend{}

function ImportGuide:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    -- The design fills a 1072 x 1448 screen; shrink everything evenly when it does not fit.
    local k = math.min(1, sw / px(Theme.ref(1072)), sh / px(Theme.ref(1448)))
    local function r(n) return math.floor(px(Theme.ref(n)) * k + 0.5) end
    local function size(n) return Theme.ref(n) * k end
    local card_w, card_h, border = r(CARD_W), r(CARD_H), r(BORDER)
    local inner = card_w - 2 * border - 2 * r(PAD)
    -- Offsets inside the frame: the reference positions are from the card's outer edge.
    local content = OverlapGroup:new{
        dimen = Geom:new{ w = card_w - 2 * border, h = card_h - 2 * border }, allow_mirroring = false,
    }
    local x0 = r(PAD)
    local function y(n) return r(n) - border end
    for _i, section in ipairs(SECTIONS) do
        local title = W.text(_(section.title), size(TITLE_SIZE), { bold = true, max_width = inner })
        title.overlap_offset = { x0, y(section.title_y) }
        local steps = TextBoxWidget:new{
            text = _(section.steps), face = Theme.face(size(STEPS_SIZE)), width = inner, fgcolor = Theme.black,
        }
        steps.overlap_offset = { x0, y(section.steps_y) }
        local art_w, art_h = r(ART_W), r(ART_H)
        local art = OverlapGroup:new{
            dimen = Geom:new{ w = art_w, h = art_h }, allow_mirroring = false,
            ImageWidget:new{ file = Theme.icon(section.art), width = art_w, height = art_h, alpha = true },
        }
        local callout = section.callout
        local label = TextWidget:new{
            text = _(callout.text), face = Theme.face(size(CALLOUT_SIZE)), bold = true, fgcolor = Theme.white,
            padding = 0, max_width = art_w,
        }
        local ls = label:getSize()
        local lx = callout.x and r(callout.x) or (r(callout.cx) - math.floor(ls.w / 2))
        label.overlap_offset = { lx, r(callout.cy) - math.floor(ls.h / 2) }
        art[#art + 1] = label
        art.overlap_offset = { x0, y(section.art_y) }
        content[#content + 1] = title
        content[#content + 1] = steps
        content[#content + 1] = art
    end
    local card = FrameContainer:new{
        bordersize = border, padding = 0, margin = 0, background = Theme.white, color = Theme.black, content,
    }
    local close_box = r(CLOSE_SIZE)
    local close = W.tappable(ImageWidget:new{
        file = Theme.icon("close"), width = close_box, height = close_box, alpha = true,
    }, function() self:close() end)
    local total_h = r(1448)
    local top = math.max(0, math.floor((sh - total_h) / 2))
    card.overlap_offset = { math.floor((sw - card_w) / 2), top + r(CARD_Y) }
    close.overlap_offset = { math.floor((sw - close_box) / 2), top + r(CLOSE_Y) }
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self[1] = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0, background = Theme.white,
        OverlapGroup:new{ dimen = Geom:new{ w = sw, h = sh }, allow_mirroring = false, card, close },
    }
    if Device:hasKeys() then self.key_events = { CloseGuide = { { Device.input.group.Back } } } end
end

function ImportGuide:show()
    UIManager:show(self, "ui")
    return self
end

function ImportGuide:onCloseGuide()
    self:close()
    return true
end

function ImportGuide:close()
    if self.closed then return end
    self.closed = true
    UIManager:close(self, "ui")
end

return ImportGuide
