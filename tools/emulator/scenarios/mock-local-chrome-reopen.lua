-- Scenario (MOCK profile), run after mock-local-chrome and `ko-run.sh restart` (which drops
-- the session mark): KOReader reopening a book that was opened from 本机书籍 (as at
-- start-up) keeps the App interface, through the mark saved with the book. Removes the
-- mark at the end.
local dev = ...
assert(dev.plugin().settings.mock_endpoint, "mock-local-chrome-reopen must run in the mock profile")

local BOOK = os.getenv("HOME") .. "/koreader-dev/books/本机测试/山谷样章.epub"

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function() require("apps/reader/readerui"):showReader(BOOK) end},
    {5, function()
        local p = reader_plugin()
        dev.log("REOPEN:", "file=" .. tostring(p and p.ui.document.file), "local=" .. tostring(p and p._chrome_local),
            "topbar=" .. tostring(p and p._weread_topbar ~= nil),
            "mark=" .. tostring(p and p.ui.doc_settings:readSetting("airead_app_reader")))
        dev.shot("local-chrome-reopen")
        if p then p.ui.doc_settings:delSetting("airead_app_reader") end
        if p then p:chromeExit() end
    end},
    {3, function()
        local app = dev.plugin()
        if app.app_shell then app:closeWeReaderApp() end
        dev.done()
    end},
}
