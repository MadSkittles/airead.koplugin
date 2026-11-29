-- Scenario: open the WeRead QR login dialog and screenshot it. Leaves KOReader running.
local dev = ...

dev.run{
    {3, function()
        local plugin = dev.app().airead
        assert(plugin and plugin.qr_login, "weread plugin / qr_login not loaded")
        plugin.qr_login:start()
    end},
    {5, function() dev.shot("qr-login") end},
}
