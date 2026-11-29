-- Scenario (MOCK profile, a book open): AI panel with a typed question whose mock answer is
-- long Markdown; check plain-text cleanup, then tap the answer to scroll (panel stays open).
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-ai-long must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.ai_popup") then package.loaded[name] = nil end
end
local AiPopup = require("airead.ui.app.ai_popup")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

local popup, text_opts
local orig_show = AiPopup.show
AiPopup.show = function(p) popup = p return orig_show(p) end

dev.run{
    {0.2, function()
        if not reader_plugin() then
            local plugin = dev.plugin()
            plugin:appStartReading(plugin:getAppShelfSnapshot().books[1])
        end
    end},
    {5, function()
        local plugin = reader_plugin()
        plugin.showAppTextInput = function(_self, opts) text_opts = opts end
        plugin:showWeReadAiAsk("窗外的风穿过树梢，带来远处山谷的回声。")
    end},
    {1.5, function()
        popup.on_custom()
        reader_plugin().showAppTextInput = nil -- back to the class method
        dev.log("AI custom input title:", tostring(text_opts and text_opts.title),
            "ok:", tostring(text_opts and text_opts.ok_text))
        text_opts.callback("  请详细说说  ")
    end},
    {3.5, function()
        local state = popup.state
        dev.log("AI long:", state.phase, "question=" .. tostring(state.question),
            "has_markdown=" .. tostring(state.answer:find("**", 1, true) ~= nil or state.answer:find("###", 1, true) ~= nil),
            "chars=" .. #state.answer)
        dev.shot("ai-long-top")
        local d = popup.answer_widget.dimen
        gesture("tap", d.x + math.floor(d.w * 0.75), d.y + math.floor(d.h / 2)) -- right half: next page
    end},
    {1.5, function()
        dev.log("AI after scroll tap: closed=" .. tostring(popup.closed))
        dev.shot("ai-long-scrolled")
        popup:close()
        AiPopup.show = orig_show
        dev.done()
    end},
}
