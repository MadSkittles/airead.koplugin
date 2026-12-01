-- Scenario (MOCK profile), after mock-open-on-start and `ko-run.sh restart`: reports what
-- KOReader showed at start (the App's 书架 over the file manager, or a book reopened), then
-- turns 启动时打开 aiRead off again and closes the App.
local dev = ...
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-open-on-start-check must run in the mock profile")

dev.run{
    {0.5, function()
        local app = dev.plugin()
        local stack = UIManager._window_stack
        local top = stack[#stack] and stack[#stack].widget
        local ReaderUI = require("apps/reader/readerui")
        local shell = app.app_shell
        dev.log("OPENSTART at start: app_open=" .. tostring(shell ~= nil and not shell.closed),
            "app_on_top=" .. tostring(shell ~= nil and top == shell),
            "tab=" .. tostring(shell and shell.active),
            "book_open=" .. tostring(ReaderUI.instance ~= nil),
            "switch=" .. tostring(app:openOnStartOn()))
        dev.shot("open-on-start-at-start")
    end},
    {1, function()
        local app = dev.plugin()
        app:setOpenOnStart(false)
        if app.app_shell then app.app_shell:close() end
        dev.done()
    end},
}
