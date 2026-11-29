-- Scenario (MOCK profile): the 公众号 folder on the App bookshelf (mock mp_shelf entries),
-- screenshot for comparing against the 1.0.0 frame z21, then back out and restore the shelf.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-mp-folder must run in the mock profile")

local function mock_control(body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local json = require("json").encode(body)
    http.request{ url = "http://127.0.0.1:8765/__control", method = "POST", source = ltn12.source.string(json),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#json) } }
end

local app, shelf
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        mock_control({ mp_shelf = true })
        app = dev.plugin()
        app:openWeReaderApp("shelf")
    end},
    {2, function() app.app_shell:tabView("shelf"):refreshFromCloud(true) end},
    {4, function()
        shelf = app.app_shell:tabView("shelf")
        local mp
        for _i, tile in ipairs(shelf:data().tiles) do
            if tile.kind == "mp" then mp = tile end
        end
        dev.log("MP tile:", tostring(mp and mp.key), "books:", tostring(mp and #mp.books))
        if mp then shelf:enterFolder(mp) end
    end},
    {2.5, function()
        dev.shot("mp-folder")
        shelf:leaveFolder()
    end},
    {1, function()
        mock_control({ mp_shelf = false })
        shelf:refreshFromCloud(true)
    end},
    {4, function()
        app:closeWeReaderApp()
        dev.done()
    end},
}
