-- Scenario (MOCK profile only): open the App shelf (synthetic mock account), then start
-- reading the first synthetic book through appStartReading (download + open).
local dev = ...
local plugin = dev.plugin()
assert(plugin.settings.mock_endpoint, "mock-read must run in the mock profile")

dev.run{
    {0.2, function() plugin:openWeReaderApp("shelf") end},
    {5, function() dev.shot("mock-shelf") end},
    {0.2, function()
        local shelf = plugin.app_shell:tabView("shelf")
        local folder
        for _i, tile in ipairs(shelf:data().tiles) do
            if tile.books then folder = tile break end
        end
        shelf:enterFolder(folder)
    end},
    {3, function() dev.shot("mock-folder") end},
    {0.2, function()
        local shelf = plugin.app_shell:tabView("shelf")
        local first = shelf:currentFolder().books[1]
        dev.log("MOCKREAD book", tostring(first and first.title), tostring(first and first.bookId))
        plugin:appStartReading(first)
    end},
    {10, function()
        local ReaderUI = require("apps/reader/readerui")
        dev.log("MOCKREAD reader open", tostring(ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil))
        dev.shot("mock-reader")
        dev.done()
    end},
}
