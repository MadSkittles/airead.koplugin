-- Scenario: App → 我的 → 设置 opens KOReader's menu at WeRead → Settings; screenshot; close.
local dev = ...
local plugin = dev.plugin()

dev.run{
    {0.2, function() plugin:openWeReaderApp("me") end},
    {3, function() plugin:showAppSettings() end},
    {2, function() dev.shot("app-settings-menu") end},
    {0.2, function()
        local menu = plugin.ui.menu
        if menu and menu.onCloseFileManagerMenu then menu:onCloseFileManagerMenu() end
    end},
    {0.5, function() plugin:showAppReadingSync() end},
    {2, function() dev.shot("app-reading-sync-menu") end},
    {0.2, function()
        local menu = plugin.ui.menu
        if menu and menu.onCloseFileManagerMenu then menu:onCloseFileManagerMenu() end
        plugin:closeWeReaderApp()
        dev.done()
    end},
}
