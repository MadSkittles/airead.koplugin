--[[--
撤回 toast: the App's black toast near the bottom of the screen, which undoes something when
tapped (已同步到：第三章 · 点此撤回 after the reader followed the cloud position). Anything else
is reading on: the toast goes and that input reaches the page as if the toast were not there.
It closes by itself after `timeout` seconds.

UndoToast:new{ text, on_undo, timeout = 8 }:show()
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Theme = require("airead.ui.app.theme")

local px = Theme.px

local UndoToast = InputContainer:extend{
    text = nil,
    on_undo = nil,
    timeout = 8,
}

function UndoToast:init()
    local Screen = Device.screen
    -- As W.toast (1.0.0 video): 91 px high, 32 px white text, its bottom 182 px above the
    -- bottom of the screen.
    local label = TextWidget:new{ text = self.text or "", face = Theme.face(Theme.ref(32)),
        fgcolor = Theme.white, padding = 0 }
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
    self.dimen = Geom:new{
        x = math.floor((Screen:getWidth() - size.w) / 2),
        y = Screen:getHeight() - px(Theme.ref(182)) - size.h,
        w = size.w, h = size.h,
    }
    self[1] = box
    self.covers_fullscreen = false
    self.closed = false
end

function UndoToast:show()
    UIManager:show(self, "fast", self.dimen, self.dimen.x, self.dimen.y)
    UIManager:scheduleIn(self.timeout, function() self:close() end)
    return self
end

function UndoToast:close()
    if self.closed then return end
    self.closed = true
    UIManager:close(self, "fast", self.dimen)
end

local INPUT = { onGesture = true, onKeyPress = true, onKeyRepeat = true, onKeyRelease = true }

function UndoToast:handleEvent(event)
    if self.closed or not INPUT[event.handler] then return false end
    local ges = event.handler == "onGesture" and event.args and event.args[1]
    if ges and ges.pos and ges.pos:intersectWith(self.dimen) then
        -- Everything on the toast is the toast's; a tap undoes.
        if ges.ges == "tap" then
            self:close()
            if self.on_undo then self.on_undo() end
        end
        return true
    end
    -- Reading on: the toast goes and the input reaches the page below it.
    self:close()
    UIManager:nextTick(function() UIManager:sendEvent(event) end)
    return true
end

return UndoToast
