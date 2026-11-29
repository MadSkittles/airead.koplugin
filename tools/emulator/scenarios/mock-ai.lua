-- Scenario (MOCK profile): select a passage with real gestures, ask AI about it (「AI 问书」
-- sits in the 查询 popup, which needs the online dictionary, so the scenario asks from the
-- selection directly), pick a suggested question, wait for the polled answer, ask a
-- follow-up, then close the panel by tapping outside. Screenshots at each step.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-ai must run in the mock profile")

local Theme = require("airead.ui.app.theme")
local SelectionPopup = require("airead.ui.app.selection_popup")
local AiPopup = require("airead.ui.app.ai_popup")
local px = Theme.px

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

-- Tappable widgets of a painted widget tree, in layout order.
local function tappables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen then out[#out + 1] = widget end
    for index = 1, #widget do tappables(widget[index], out) end
    return out
end

local function tap_widget(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local x, y = math.floor(sw * 0.45), math.floor(sh * 0.36)
local selection_popup, ai_popup, text_opts
local orig_selection_show, orig_ai_show = SelectionPopup.show, AiPopup.show
SelectionPopup.show = function(popup) selection_popup = popup return orig_selection_show(popup) end
AiPopup.show = function(popup) ai_popup = popup return orig_ai_show(popup) end

local function log_state(label)
    local state = ai_popup and ai_popup.state or {}
    dev.log("AI " .. label .. ":", tostring(state.phase), "question=" .. tostring(state.question),
        "answer=" .. tostring(state.answer), "status=" .. tostring(state.status),
        "suggestions=" .. tostring(state.suggestions and #state.suggestions))
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local plugin = dev.plugin()
        plugin:appStartReading(plugin:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        -- Start from a book without notes: holding on an earlier highlight would open it.
        local annotations = reader_plugin().ui.annotation.annotations
        for index = #annotations, 1, -1 do table.remove(annotations, index) end
        gesture("hold", x, y)
    end},
    {0.3, function() gesture("hold_pan", x + math.floor(sw * 0.3), y + math.floor(sh * 0.05)) end},
    {0.3, function() gesture("hold_release", x + math.floor(sw * 0.3), y + math.floor(sh * 0.05)) end},
    {1.5, function()
        dev.shot("ai-select-popup")
        local hl = reader_plugin().ui.highlight
        local text = hl.selected_text and hl.selected_text.text or ""
        selection_popup.chosen = true -- keep the selection, as a chosen action does
        selection_popup:close()
        reader_plugin():showWeReadAiAsk(text)
    end},
    {2.5, function()
        log_state("suggest")
        dev.shot("ai-suggest")
        tap_widget(tappables(ai_popup)[2]) -- first suggested question
    end},
    {1.0, function()
        log_state("answering")
        dev.shot("ai-answering")
    end},
    {3.0, function()
        log_state("answered")
        dev.shot("ai-answered")
        local plugin = reader_plugin()
        local orig_input = plugin.showAppTextInput
        plugin.showAppTextInput = function(self, opts)
            text_opts = opts
            plugin.showAppTextInput = nil -- back to the class method
            return orig_input(self, opts)
        end
        tap_widget(tappables(ai_popup)[2]) -- 追问 (after the close icon)
    end},
    {1.5, function()
        dev.shot("ai-followup-input")
        for index = #UIManager._window_stack, 1, -1 do
            local widget = UIManager._window_stack[index].widget
            if widget.getInputText then UIManager:close(widget) break end
        end
        text_opts.callback("再说说")
    end},
    {4.0, function()
        log_state("follow-up")
        dev.shot("ai-followup-answer")
        gesture("tap", math.floor(sw / 2), px(12)) -- outside the panel
    end},
    {1.5, function()
        local hl = reader_plugin().ui.highlight
        dev.log("AI closed:", tostring(ai_popup.closed), "selection cleared:", tostring(hl.selected_text == nil))
        dev.shot("ai-closed")
        SelectionPopup.show, AiPopup.show = orig_selection_show, orig_ai_show
        dev.done()
    end},
}
