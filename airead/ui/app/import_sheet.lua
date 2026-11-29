--[[--
Bottom sheet in the closed-source style (1.0.0 video, z23: the reward choice): a white panel
over the lower part of the screen with a centred bold title, rows with a label (and an
optional line below it) and a black pill on the right, and a full-width 取消 button. A tap
above the panel or Back closes it.

ImportSheet:new{ title, subtitle (optional), rows = { { label, sub, button, callback } } }:show()
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local function _(text) return I18n.tr(text) end
local px = Theme.px
local Screen = Device.screen

-- Measured on the frame (px on the 1072 x 1448 screen).
local SIDE, TITLE_TOP, TITLE_SIZE = Theme.ref(29), Theme.ref(30), Theme.ref(40)
local ROW_H, LABEL_SIZE, SUB_SIZE = Theme.ref(112), Theme.ref(34), Theme.ref(25)
local PILL_W, PILL_H, PILL_SIZE, PILL_RIGHT = Theme.ref(191), Theme.ref(60), Theme.ref(28), Theme.ref(61)
local CANCEL_SIDE, CANCEL_H, CANCEL_BOTTOM = Theme.ref(25), Theme.ref(82), Theme.ref(19)

local ImportSheet = InputContainer:extend{ title = nil, rows = nil }

-- Filled black pill with white text.
local function black_pill(label, callback)
    local h = px(PILL_H)
    return W.tappable(FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0, radius = math.floor(h / 2), background = Theme.black,
        CenterContainer:new{
            dimen = Geom:new{ w = px(PILL_W), h = h },
            W.text(label, PILL_SIZE, { bold = true, color = Theme.white, max_width = px(PILL_W) - px(8) }),
        },
    }, callback)
end

function ImportSheet:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local inner = sw - 2 * px(SIDE)
    local body = VerticalGroup:new{
        align = "center",
        W.vspace(TITLE_TOP),
        W.text(self.title or "", TITLE_SIZE, { bold = true, max_width = inner }),
    }
    if self.subtitle and self.subtitle ~= "" then
        body[#body + 1] = W.vspace(Theme.ref(14))
        body[#body + 1] = W.text(self.subtitle, Theme.ref(30), { bold = true, max_width = inner })
    end
    body[#body + 1] = W.vspace(Theme.ref(24))
    for _i, row in ipairs(self.rows or {}) do
        local pill = black_pill(row.button, function()
            self:close()
            if row.callback then row.callback() end
        end)
        local text_w = inner - px(PILL_W) - (px(PILL_RIGHT) - px(SIDE)) - px(Theme.ref(20))
        local texts = VerticalGroup:new{
            align = "left",
            W.text(row.label, LABEL_SIZE, { bold = true, max_width = text_w }),
        }
        if row.sub and row.sub ~= "" then
            texts[#texts + 1] = W.vspace(Theme.ref(6))
            texts[#texts + 1] = W.text(row.sub, SUB_SIZE, { max_width = text_w })
        end
        body[#body + 1] = HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = inner - px(PILL_W) - (px(PILL_RIGHT) - px(SIDE)), h = px(ROW_H) },
                texts },
            pill,
            W.hspace(PILL_RIGHT - SIDE),
        }
    end
    body[#body + 1] = W.vspace(Theme.ref(18))
    local cancel_w = sw - 2 * px(CANCEL_SIDE)
    body[#body + 1] = W.tappable(FrameContainer:new{
        bordersize = px(Theme.border), padding = 0, margin = 0, radius = px(Theme.ref(6)), background = Theme.white,
        CenterContainer:new{
            dimen = Geom:new{ w = cancel_w - 2 * px(Theme.border), h = px(CANCEL_H) - 2 * px(Theme.border) },
            W.text(_("Cancel"), Theme.ref(30), { bold = true }),
        },
    }, function() self:close() end)
    body[#body + 1] = W.vspace(CANCEL_BOTTOM)
    local panel = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0, background = Theme.white,
        VerticalGroup:new{
            align = "center",
            W.hline(sw, Theme.black, math.max(1, px(1))),
            CenterContainer:new{ dimen = Geom:new{ w = sw, h = body:getSize().h }, body },
        },
    }
    local h = panel:getSize().h
    self.panel_rect = Geom:new{ x = 0, y = sh - h, w = sw, h = h }
    self[1] = panel
    self.dimen = self.panel_rect
    self.covers_fullscreen = false
    self.ges_events = {
        TapOutside = { GestureRange:new{ ges = "tap", range = Geom:new{ x = 0, y = 0, w = sw, h = sh - h } } },
    }
    if Device:hasKeys() then self.key_events = { CloseSheet = { { Device.input.group.Back } } } end
end

function ImportSheet:show()
    UIManager:show(self, "ui", self.panel_rect, self.panel_rect.x, self.panel_rect.y)
    return self
end

function ImportSheet:onTapOutside()
    self:close()
    return true
end

function ImportSheet:onCloseSheet()
    self:close()
    return true
end

function ImportSheet:close()
    if self.closed then return end
    self.closed = true
    UIManager:close(self, "ui", self.panel_rect)
end

return ImportSheet
