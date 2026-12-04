-- Scenario (MOCK profile): a book opened from its details page, then closed with 退出. The App
-- comes back on its tab with the details page, painted once (the file manager under it is not
-- painted). Expect "DETAILS back active=shelf pages=1 book_page=true host=true" and an order
-- with app-paint only; screenshot exit-details.png shows the details page.
local dev = ...
assert(dev.plugin().settings.mock_endpoint, "mock-exit-details must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local book
local order = {}
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        app:openAiReadApp("shelf")
        book = app:getAppShelfSnapshot().books[1]
        app:appOpenBook(book)
    end},
    {3, function()
        local app = dev.plugin()
        dev.log("DETAILS opened pages=" .. #app.app_shell.stack)
        app:appStartReading(book)
    end},
    {8, function()
        local p = reader_plugin()
        assert(p and p.ui.document, "the book did not open")
        p.ui:handleEvent(require("ui/event"):new("GotoViewRel", 1))
    end},
    {2, function()
        local FileManager = require("apps/filemanager/filemanager")
        local AppShell = require("airead.ui.app.shell")
        local fm_own, fm_paint = rawget(FileManager, "paintTo"), FileManager.paintTo
        local app_own, app_paint = rawget(AppShell, "paintTo"), AppShell.paintTo
        FileManager.paintTo = function(...) order[#order + 1] = "fm-paint" return fm_paint(...) end
        AppShell.paintTo = function(...) order[#order + 1] = "app-paint" return app_paint(...) end
        require("ui/uimanager"):scheduleIn(2.5, function()
            FileManager.paintTo, AppShell.paintTo = fm_own, app_own
        end)
        reader_plugin():chromeExit()
    end},
    {3, function()
        local app = dev.plugin()
        local shell = app.app_shell
        local view = shell and shell:currentView()
        dev.log(("DETAILS back active=%s pages=%d book_page=%s host=%s"):format(
            tostring(shell and shell.active), shell and #shell.stack or -1,
            tostring(view ~= nil and view == shell.stack[1] and view.book ~= nil),
            tostring(view ~= nil and view.host == app)))
        dev.log("DETAILS order " .. table.concat(order, " "))
        dev.shot("exit-details")
    end},
    {1, function()
        local app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        dev.done()
    end},
}
