--[[--
App-style text selection popup (closed-source "选文工具栏"): a rounded box above the
selection with 划线 / 查询 / 写想法 / 复制 / 听当前 (disabled: its 听 glyph is gray). A tap
elsewhere closes it. AI 问书 is offered from 查询 (the dictionary popup).

actions = { { icon | glyph, label, callback, disabled }, ... }; anchor = selection box
(screen coordinates) or nil; on_dismiss() runs when closed without choosing an action.
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local px = Theme.px
local Screen = Device.screen

local SelectionPopup = InputContainer:extend{
    actions = nil,
    anchor = nil,
    on_dismiss = nil,
}

function SelectionPopup:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local cell_w, cell_h = px(64), px(66)
    local row = HorizontalGroup:new{ align = "center" }
    for _i, action in ipairs(self.actions or {}) do
        -- A glyph action shows the character itself (gray when disabled); labels stay black.
        local symbol = action.glyph
            and CenterContainer:new{ dimen = Geom:new{ w = px(26), h = px(26) },
                W.text(action.glyph, 23, { color = action.disabled and Theme.gray or Theme.black }) }
            or W.icon(action.icon, 26, { dim = action.disabled })
        local cell = CenterContainer:new{
            dimen = Geom:new{ w = cell_w, h = cell_h },
            VerticalGroup:new{
                align = "center",
                symbol,
                W.vspace(7),
                W.text(action.label, Theme.font_sub - 1.5),
            },
        }
        row[#row + 1] = action.disabled and cell or W.tappable(cell, function()
            self.chosen = true
            self:close()
            action.callback()
        end)
    end
    local box = FrameContainer:new{
        bordersize = math.max(1, px(1)), radius = px(10), padding = px(6), margin = 0,
        background = Theme.white, row,
    }
    local size = box:getSize()
    local x, y = math.floor((sw - size.w) / 2), math.floor((sh - size.h) / 2)
    local anchor = self.anchor
    if anchor then
        x = math.floor(anchor.x + anchor.w / 2 - size.w / 2)
        y = anchor.y - size.h - px(10)
        if y < px(30) then y = anchor.y + anchor.h + px(10) end
    end
    x = math.max(px(8), math.min(sw - size.w - px(8), x))
    y = math.max(px(8), math.min(sh - size.h - px(8), y))
    self.box_rect = Geom:new{ x = x, y = y, w = size.w, h = size.h }
    self[1] = box
    self.dimen = self.box_rect
    self.covers_fullscreen = false
    self.ges_events = {
        TapAnywhere = { GestureRange:new{ ges = "tap", range = Geom:new{ x = 0, y = 0, w = sw, h = sh } } },
    }
end

function SelectionPopup:show()
    UIManager:show(self, "ui", self.box_rect, self.box_rect.x, self.box_rect.y)
end

function SelectionPopup:onTapAnywhere(_arg, ges)
    if ges and ges.pos and ges.pos.x >= self.box_rect.x and ges.pos.x <= self.box_rect.x + self.box_rect.w
        and ges.pos.y >= self.box_rect.y and ges.pos.y <= self.box_rect.y + self.box_rect.h then
        return true
    end
    self:close()
    return true
end

function SelectionPopup:close()
    if self.closed then return end
    self.closed = true
    UIManager:close(self, "ui", self.box_rect)
    if not self.chosen and self.on_dismiss then self.on_dismiss() end
end

return SelectionPopup
