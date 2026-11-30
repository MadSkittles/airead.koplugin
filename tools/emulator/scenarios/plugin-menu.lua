-- Scenario: open File manager menu -> Tools tab -> aiRead submenu, screenshot each step.
local dev = ...

dev.run{
    {3, function()
        dev.app().menu:onShowMenu(3) -- tab 3 = tools (apps are created after late patches run)
    end},
    {1.5, function() dev.shot("01-tools-tab") end},
    {0.5, function() dev.select("aiRead") end},
    {1.5, function() dev.shot("02-plugin-menu") end},
    {0.5, function() dev.quit() end},
}
