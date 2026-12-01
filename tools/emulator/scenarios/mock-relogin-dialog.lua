-- Scenario (MOCK profile): an expired web login (its renewal failed) asks once whether to scan
-- again (重新扫码 / 稍后) instead of showing the raw error; asked again for the same login, the
-- plain sentence is shown. Other failures are in plain words.
local dev = ...
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-relogin-dialog must run in the mock profile")

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end
dev.run{
    {0.5, function()
        local app = dev.plugin()
        app.settings:set("relogin_asked", nil)
        app:runNetworkAction("同步阅读数据", function() error("Cookie renewal response did not include succ=1", 0) end)
    end},
    {1.5, function()
        local dialog = top()
        dev.log("RELOGIN dialog:", tostring(dialog and dialog.text), "|", tostring(dialog and dialog.ok_text),
            "/", tostring(dialog and dialog.cancel_text))
        dev.shot("relogin-dialog")
        if dialog and dialog.cancel_callback then dialog.cancel_callback() end
        if dialog then UIManager:close(dialog) end
        dev.plugin():runNetworkAction("同步阅读数据", function() error("Cookie renewal response did not include succ=1", 0) end)
    end},
    {1.5, function()
        local info = top()
        dev.log("RELOGIN second time:", tostring(info and info.text))
        if info then UIManager:close(info) end
        dev.plugin():runNetworkAction("书架", function() error("airead/lib/client.lua:331: timeout", 0) end)
    end},
    {1.5, function()
        local info = top()
        dev.log("RELOGIN other failure:", tostring(info and info.text))
        if info then UIManager:close(info) end
        dev.plugin().settings:set("relogin_asked", nil)
        dev.done()
    end},
}
