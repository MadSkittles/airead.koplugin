--[[--
AI 问书 panel: the selected passage as a quote, suggested questions (or "ask your own"),
then the question with the AI answer (scrollable, updated while it is generated) and
追问 / 停止 / 重试 / 关闭 buttons. A tap outside the panel closes it.

The controller (airead.ui.ai_ask) drives it through setState():
  { phase = "suggest", suggestions = { ... } | nil (loading) }
  { phase = "answering" | "answered" | "error", question, answer, status }
Callbacks: on_ask(question), on_custom(), on_follow_up(), on_stop(), on_retry(), on_close().
]]

local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local ScrollTextWidget = require("ui/widget/scrolltextwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TopContainer = require("ui/widget/container/topcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local function _(text) return I18n.tr(text) end
local px = Theme.px
local Screen = Device.screen

local AiPopup = InputContainer:extend{
    passage = nil,
    on_ask = nil,
    on_custom = nil,
    on_follow_up = nil,
    on_stop = nil,
    on_retry = nil,
    on_close = nil,
}

local function clipped_box(text, width, size, lines, color, bold)
    local face = Theme.face(size)
    local widget = TextBoxWidget:new{ text = text, face = face, width = width, fgcolor = color, bold = bold }
    local max_h = math.ceil(face.size * 1.3 * lines)
    if widget:getSize().h > max_h then
        widget:free()
        widget = TextBoxWidget:new{
            text = text, face = face, width = width, fgcolor = color, bold = bold,
            height = max_h, height_overflow_show_ellipsis = true,
        }
    end
    return widget
end

function AiPopup:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.width = sw - 2 * px(Theme.margin)
    self.height = math.floor(sh * 0.72)
    self.padding = px(18)
    self.border = math.max(1, px(1))
    self.inner_w = self.width - 2 * (self.padding + self.border)
    self.box_rect = Geom:new{
        x = math.floor((sw - self.width) / 2), y = math.floor((sh - self.height) / 2),
        w = self.width, h = self.height,
    }
    self.dimen = self.box_rect
    self.covers_fullscreen = false
    self.ges_events = {
        TapAnywhere = { GestureRange:new{ ges = "tap", range = Geom:new{ x = 0, y = 0, w = sw, h = sh } } },
    }
    if Device:hasKeys() then self.key_events = { CloseAi = { { Device.input.group.Back } } } end
    self.state = self.state or { phase = "suggest" }
    self:build()
end

function AiPopup:quote()
    local text = (self.passage or ""):gsub("%s+", " ")
    local box = clipped_box(text, self.inner_w - px(14), Theme.font_sub + 1, 3, Theme.gray)
    return HorizontalGroup:new{
        align = "top",
        LineWidget:new{ dimen = Geom:new{ w = px(3), h = box:getSize().h }, background = Theme.light },
        W.hspace(11),
        box,
    }
end

function AiPopup:buttons()
    local phase = self.state.phase
    local specs = {}
    if phase == "answering" then
        specs[#specs + 1] = { _("Stop"), self.on_stop }
    elseif phase == "answered" then
        specs[#specs + 1] = { _("Follow-up question"), self.on_follow_up }
    elseif phase == "error" then
        specs[#specs + 1] = { _("Retry"), self.on_retry }
    end
    specs[#specs + 1] = { _("Close"), function() self:close() end }
    local row = HorizontalGroup:new{ align = "center" }
    for index, spec in ipairs(specs) do
        if index > 1 then row[#row + 1] = W.hspace(16) end
        local callback = spec[2]
        row[#row + 1] = W.pillButton(spec[1], function() if callback then callback() end end,
            { height = 40, size = Theme.font_body })
    end
    return row
end

function AiPopup:build()
    local inner_w, state = self.inner_w, self.state
    local header = VerticalGroup:new{
        align = "left",
        W.spread(inner_w, W.text(_("Ask AI"), Theme.font_row_title, { bold = true }),
            W.tappable(W.icon("close", 24), function() self:close() end), px(40)),
        W.hline(inner_w, Theme.light),
        W.vspace(12),
    }
    if self.passage and self.passage ~= "" then
        header[#header + 1] = self:quote()
        header[#header + 1] = W.vspace(14)
    end
    local footer = VerticalGroup:new{ align = "left", W.vspace(12), self:buttons() }
    local body_h = self.height - 2 * (self.padding + self.border) - header:getSize().h - footer:getSize().h
    local body = VerticalGroup:new{ align = "left" }

    if state.phase == "suggest" then
        body[#body + 1] = W.text(_("You could ask"), Theme.font_body, { bold = true })
        body[#body + 1] = W.vspace(4)
        if state.suggestions == nil then
            body[#body + 1] = W.vspace(8)
            body[#body + 1] = W.text(_("Loading suggestions…"), Theme.font_sub, { color = Theme.gray })
            body[#body + 1] = W.vspace(8)
        end
        for _i, question in ipairs(state.suggestions or {}) do
            body[#body + 1] = W.listRow(inner_w, question, nil, function()
                if self.on_ask then self.on_ask(question) end
            end, { height = 56, title_size = Theme.font_body })
        end
        body[#body + 1] = W.listRow(inner_w, _("Ask your own question…"), nil, function()
            if self.on_custom then self.on_custom() end
        end, { height = 56, title_size = Theme.font_body })
    else
        local question = clipped_box(state.question or "", inner_w, Theme.font_body + 1, 2, Theme.black, true)
        local status_text = state.status or ""
        local status = W.text(status_text, Theme.font_sub, { color = Theme.gray, max_width = inner_w })
        local answer_h = body_h - question:getSize().h - px(10) - px(10) - status:getSize().h
        body[#body + 1] = question
        body[#body + 1] = W.vspace(10)
        local answer = state.answer ~= "" and state.answer or " "
        self.answer_widget = ScrollTextWidget:new{
            text = answer,
            face = Theme.face(Theme.font_body),
            width = inner_w,
            height = math.max(px(60), answer_h),
            dialog = self,
        }
        if state.phase == "answering" then self.answer_widget:scrollToBottom() end
        body[#body + 1] = self.answer_widget
        body[#body + 1] = W.vspace(10)
        body[#body + 1] = status
    end

    local content = VerticalGroup:new{ align = "left", header }
    -- Fixed-height body so the panel keeps its size while the answer grows.
    content[#content + 1] = TopContainer:new{ dimen = Geom:new{ w = inner_w, h = math.max(0, body_h) }, body }
    content[#content + 1] = footer
    self[1] = FrameContainer:new{
        bordersize = self.border, radius = px(10), margin = 0, padding = self.padding,
        background = Theme.white, content,
    }
end

--- Replace the panel state and repaint it.
function AiPopup:setState(state)
    if self.closed then return end
    self.state = state
    self:build()
    UIManager:setDirty(self, "ui", self.box_rect)
end

function AiPopup:show()
    UIManager:show(self, "ui", self.box_rect, self.box_rect.x, self.box_rect.y)
end

function AiPopup:onTapAnywhere(_arg, ges)
    local r = self.box_rect
    if ges and ges.pos and ges.pos.x >= r.x and ges.pos.x <= r.x + r.w and ges.pos.y >= r.y and ges.pos.y <= r.y + r.h then
        return true
    end
    self:close()
    return true
end

function AiPopup:onCloseAi()
    self:close()
    return true
end

function AiPopup:close()
    if self.closed then return end
    self.closed = true
    UIManager:close(self, "ui", self.box_rect)
    if self.on_close then self.on_close() end
end

return AiPopup
