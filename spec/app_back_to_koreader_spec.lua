-- 返回 KOReader leaves KOReader's file browser in its start folder (home, where KOReader opens it at
-- start-up). A book read from the App had left it in the book's download folder: KOReader shows the
-- folder of the book it closes, under the App that comes back, and leaving the App showed it.
-- Back on the App's root page leaves the App the same way; the reader-side pages' ← still only
-- closes them.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end,
        unschedule = function() end, setDirty = function() end, nextTick = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
local shells = {}
package.preload["airead.ui.app.shell"] = function()
    return {
        new = function(_self, o)
            o.stack = {}
            o.close = function(shell)
                shell.closed = true
                if shell.on_close then shell.on_close() end
            end
            shells[#shells + 1] = o
            return o
        end,
    }
end
for _i, name in ipairs({ "store_tab", "shelf_tab", "profile_tab" }) do
    package.preload["airead.ui.app." .. name] = function() return { new = function() return {} end } end
end

local App = require("airead.ui.app_controller")

local HOME = "/mnt/us/documents"
-- KOReader's file browser after a book read from the App closed: in the book's download folder.
local function file_browser()
    local chooser = { path = "/mnt/us/koreader/airead/cache/900001", went_home = 0 }
    function chooser:goHome()
        self.went_home = self.went_home + 1
        self.path = HOME
        return true
    end
    return { file_chooser = chooser }
end
local function plugin(ui) return setmetatable({ ui = ui }, { __index = App }) end

-- 返回 KOReader: the App closes and the file browser is back home.
local fm = plugin(file_browser())
fm:openAiReadApp("me")
local shell = fm.app_shell
fm:closeAiReadApp()
expect(shell.closed and fm.app_shell == nil, "the App closes")
expect(fm.ui.file_chooser.path == HOME and fm.ui.file_chooser.went_home == 1,
    "the file browser shows KOReader's start folder, not the book's download folder")

-- Back on the App's root page: the same.
fm = plugin(file_browser())
fm:openAiReadApp("shelf")
shell = fm.app_shell
expect(type(shell.on_exit) == "function", "the App tells its shell how to leave")
shell.on_exit()
expect(shell.closed and fm.ui.file_chooser.path == HOME, "Back on the root page leaves like 返回 KOReader")

-- No file browser under the App: it just closes.
fm = plugin({})
fm:openAiReadApp("me")
shell = fm.app_shell
fm:closeAiReadApp()
expect(shell.closed, "closes without a file browser")

-- The shell: Back on the root page leaves through on_exit; without one (the reader-side pages,
-- whose ← returns to the book) it closes as before; with a page open it goes back a page.
package.preload["device"] = function() return { screen = {}, input = { group = {} } } end
package.preload["ui/widget/container/inputcontainer"] = function()
    return { extend = function(_self, o) return o end }
end
for _i, name in ipairs({ "ui/widget/container/framecontainer", "ui/geometry", "ui/gesturerange",
    "ui/widget/container/topcontainer", "ui/widget/verticalgroup", "ui/widget/horizontalgroup",
    "ui/widget/container/centercontainer", "airead.ui.app.widgets" }) do
    package.preload[name] = function() return {} end
end
package.preload["airead.ui.app.theme"] = function() return { px = function(value) return value end } end
local AppShell = assert(loadfile("airead/ui/app/shell.lua"))()

local exits, closes, pops = 0, 0, 0
local function fake(o)
    o.close = function() closes = closes + 1 end
    o.pop = function() pops = pops + 1 end
    return o
end
AppShell.onCloseAppShell(fake{ stack = {}, on_exit = function() exits = exits + 1 end })
expect(exits == 1 and closes == 0, "the App's root page leaves through on_exit")
AppShell.onCloseAppShell(fake{ stack = {} })
expect(closes == 1 and exits == 1, "a shell without on_exit closes")
AppShell.onCloseAppShell(fake{ stack = { {} }, on_exit = function() exits = exits + 1 end })
expect(pops == 1 and exits == 1 and closes == 1, "with a page open, Back goes back a page")

print(("app_back_to_koreader_spec: %d checks"):format(checks))
