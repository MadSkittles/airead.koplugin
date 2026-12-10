-- Scenario (MOCK profile): taps made while a book closes. KOReader reads them once it is free
-- again, after the App is back. The toolbar's ← is where the App's first tab (书城) is: taps
-- queued there must not switch the App away from 书架. SDL events pushed before the close wait
-- in the queue the same way. A tap made later (on 我的) must still work.
-- Expect: "EXIT order app-paint@… inhibit(reader_lifecycle.lua…)@… upload:progress_upload@…" (no
-- fm-paint; input held off and the upload started after the App's paint), then
-- "EXIT taps-during-close active=shelf" and "EXIT tap-after active=me".
local dev = ...
local ffi = require("ffi")
local Screen = require("device").screen
local Theme = require("airead.ui.app.theme")
local ToolbarModel = require("airead.lib.app.toolbar_model")
assert(dev.plugin().settings.mock_endpoint, "mock-exit-taps must run in the mock profile")

local SDL = require("ffi/util").loadSDL3()
local S = require("ffi/SDL3")
pcall(ffi.cdef, "bool SDL_PushEvent(SDL_Event *event);")

-- A left click at screen pixel (x, y): button down, then up.
local function push_tap(x, y)
    local wx, wy = x * S.win_w / S.w, y * S.win_h / S.h
    for _i, down in ipairs({ true, false }) do
        local event = ffi.new("SDL_Event")
        event.button.type = down and SDL.SDL_EVENT_MOUSE_BUTTON_DOWN or SDL.SDL_EVENT_MOUSE_BUTTON_UP
        event.button.which = 1
        event.button.button = SDL.SDL_BUTTON_LEFT
        event.button.down = down
        event.button.clicks = 1
        event.button.x, event.button.y = wx, wy
        assert(SDL.SDL_PushEvent(event), "SDL_PushEvent failed")
    end
end

local px = Theme.px
-- Centre of the reading toolbar's ← (reader_toolbar.lua: cells inset 18 units, a 97 px row).
local function toolbar_exit_point(local_book)
    local cells = ToolbarModel.cells(local_book)
    local cell_w = math.floor((Screen:getWidth() - 2 * px(18)) / #cells)
    return px(18) + math.floor(cell_w / 2), Screen:getHeight() - math.floor(px(Theme.ref(97)) / 2)
end
-- Centre of the App's tab `index` in its bottom bar (widgets.lua W.navBar).
local function tab_point(index)
    local x = px(Theme.nav_left) + (index - 1) * (px(Theme.nav_cell) + px(Theme.nav_gap)) + math.floor(px(Theme.nav_cell) / 2)
    return x, Screen:getHeight() - math.floor(px(Theme.nav_h) / 2)
end

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        app:openAiReadApp("shelf")
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {8, function()
        -- A page turned: the close has a position to upload.
        reader_plugin().ui:handleEvent(require("ui/event"):new("GotoViewRel", 1))
    end},
    {2, function()
        local p = reader_plugin()
        assert(p and p.ui.document, "the book did not open")
        local x, y = toolbar_exit_point(p._chrome_local == true)
        local tx, ty = tab_point(1)
        dev.log(("EXIT toolbar-exit=%d,%d store-tab=%d,%d screen=%dx%d"):format(x, y, tx, ty,
            Screen:getWidth(), Screen:getHeight()))
        -- What happens in which order after the close (ms): the file manager and the App painted,
        -- the screen refreshed, input held off, the progress upload started. The App is painted
        -- straight away (the file manager under it is not), with one refresh; input is held off
        -- and the upload starts after that paint.
        local UIManager = require("ui/uimanager")
        local Input = require("device").input
        local FileManager = require("apps/filemanager/filemanager")
        local AppShell = require("airead.ui.app.shell")
        local time = require("ui/time")
        local closed_at = time.now()
        local order = {}
        local function note(what)
            order[#order + 1] = ("%s@%d"):format(what, math.floor(time.to_ms(time.now() - closed_at)))
        end
        local restore = {}
        local function wrap(owner, key, label)
            local own, method = rawget(owner, key), owner[key]
            if type(method) ~= "function" then return end
            owner[key] = function(...)
                note(label)
                return method(...)
            end
            restore[#restore + 1] = function() owner[key] = own end
        end
        wrap(FileManager, "paintTo", "fm-paint")
        wrap(AppShell, "paintTo", "app-paint")
        for _i, name in ipairs({ "refreshFull", "refreshPartial", "refreshFlashPartial", "refreshUI",
            "refreshFlashUI", "refreshFast", "refreshA2" }) do
            wrap(Screen, name, "refresh")
        end
        local inhibit = Input.inhibitInputUntil
        Input.inhibitInputUntil = function(self, ...)
            local caller = debug.getinfo(2, "Sl")
            note(("inhibit(%s:%s)"):format(caller.short_src:match("[^/]+$"), caller.currentline))
            return inhibit(self, ...)
        end
        restore[#restore + 1] = function() Input.inhibitInputUntil = inhibit end
        local run_online = p.progress_sync.run_online
        p.progress_sync.run_online = function(kind, ...)
            note("upload:" .. tostring(kind))
            return run_online(kind, ...)
        end
        UIManager:scheduleIn(2.5, function()
            for _i, undo in ipairs(restore) do undo() end
            dev.log("EXIT order " .. table.concat(order, " "))
        end)
        -- Two more taps on ← while the book closes, then the close itself.
        push_tap(x, y)
        push_tap(x, y)
        p:chromeExit()
    end},
    {3, function()
        local app = dev.plugin()
        local shell = app.app_shell
        dev.log("EXIT taps-during-close active=" .. tostring(shell and not shell.closed and shell.active))
        push_tap(tab_point(3))
    end},
    {2, function()
        local app = dev.plugin()
        local shell = app.app_shell
        dev.log("EXIT tap-after active=" .. tostring(shell and not shell.closed and shell.active))
        if shell then app:closeAiReadApp() end
        dev.done()
    end},
}
