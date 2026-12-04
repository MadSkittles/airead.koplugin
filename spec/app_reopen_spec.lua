-- Leaving a book opened from the App brings the App back on the file manager. KOReader shows the
-- file manager right after creating its plugins and tells it so (Show), before painting it: the
-- App put on it then is painted instead (it covers the screen). Opened a tick later, the file
-- manager was painted and refreshed first whenever the book closed from a task (the reading
-- toolbar's ← runs on the next tick): a second full refresh on the way back.
-- Run from the repo root with:
--   luajit spec/app_reopen_spec.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local ticks, shown = {}, {}
package.preload["ui/uimanager"] = function()
    return {
        show = function(_self, widget) shown[#shown + 1] = widget end,
        close = function() end,
        scheduleIn = function() end,
        nextTick = function(_self, fn) ticks[#ticks + 1] = fn end,
    }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.ui.app.shell"] = function()
    return {
        new = function(_self, o)
            o.stack = {}
            o.currentView = function(shell) return shell.stack[#shell.stack] end
            o.refresh = function(shell, mode) shell.refreshed = mode end
            o.close = function(shell) shell.closed = true end
            return o
        end,
    }
end
for _i, name in ipairs({ "store_tab", "shelf_tab", "profile_tab" }) do
    package.preload["airead.ui.app." .. name] = function() return { new = function() return {} end } end
end

local App = require("airead.ui.app_controller")
local function plugin(ui) return setmetatable({ ui = ui }, { __index = App }) end

-- A book opened from a details page on the 书城 tab: the App remembers both and makes way.
local function read_from_details()
    local file_manager_before = plugin({})
    local details = { host = file_manager_before, onShow = function(view) view.shown_again = true end }
    file_manager_before.app_shell = { active = "store", stack = { details },
        close = function(shell) shell.closed = true end }
    file_manager_before:suspendAiReadAppForReading()
    return details
end

-- The book closes: KOReader creates the file manager (a new plugin instance), then shows it.
local details = read_from_details()
local file_manager = plugin({})
file_manager:maybeReopenAiReadApp()
expect(#shown == 0, "nothing shown while the file manager is being created")
file_manager:onShow()
expect(#shown == 1 and file_manager.app_shell == shown[1], "the App goes on the file manager as it is shown")
expect(file_manager.app_shell.active == "store", "on its tab")
expect(file_manager.app_shell.stack[1] == details and details.host == file_manager and details.shown_again,
    "with the details page, now served by this plugin instance")
while #ticks > 0 do table.remove(ticks, 1)() end
expect(#shown == 1, "the next tick has nothing left to open")

-- The reader's own plugin instance is told when the reader is shown: not its business.
shown = {}
read_from_details()
local reader = plugin({ document = {} })
reader:onShow()
expect(#shown == 0, "a reader being shown opens nothing")

-- Without the event (another KOReader), the next tick opens the App.
file_manager = plugin({})
file_manager:maybeReopenAiReadApp()
expect(#shown == 0, "not yet")
while #ticks > 0 do table.remove(ticks, 1)() end
expect(#shown == 1 and file_manager.app_shell.active == "store", "opened on the next tick")

-- A file manager shown with nothing to bring back stays as it is.
shown = {}
plugin({}):onShow()
expect(#shown == 0, "no App to bring back")

print(("app_reopen_spec: %d checks"):format(checks))
