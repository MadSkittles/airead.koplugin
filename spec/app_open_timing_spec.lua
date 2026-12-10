-- The diagnostics log says how long the App took to show after its first paint, and, when a
-- book closed just before, how long the whole way back took (KOReader closing the document
-- included): the closes that felt stuck on a Kindle.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local ticks = {}
package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end,
        nextTick = function(_self, fn) ticks[#ticks + 1] = fn end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.ui.app.shell"] = function() return { new = function(_self, o) return o end } end
for _i, name in ipairs({ "store_tab", "shelf_tab", "profile_tab" }) do
    package.preload["airead.ui.app." .. name] = function() return { new = function() return {} end } end
end
local clock_ms = 0
package.loaded["ui/time"] = {
    now = function() return clock_ms * 1000 end,
    to_ms = function(fts) return fts / 1000 end,
}

local Diagnostics = require("airead.lib.diagnostics")
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
Diagnostics.configure(dir)
local function last_line()
    local file = io.open(dir .. "/diagnostics.log", "rb")
    local text = file and file:read("*a") or ""
    if file then file:close() end
    local line
    for found in text:gmatch("app_open[^\n]*") do line = found end
    return line
end

local App = require("airead.ui.app_controller")
local host = setmetatable({}, { __index = App })

-- A book started closing at 1000 ms; the App is asked for at 4000 ms and painted by 4300 ms.
clock_ms = 1000
Diagnostics.mark("close")
clock_ms = 4000
host:openAiReadApp("shelf")
clock_ms = 4300
table.remove(ticks, 1)()
expect(last_line() == "app_open close_ms=3300 ms=300", tostring(last_line()))

-- Opened later on its own: no way back to count.
host.app_shell = nil
clock_ms = 10000
host:openAiReadApp("shelf")
clock_ms = 10200
table.remove(ticks, 1)()
expect(last_line() == "app_open ms=200", tostring(last_line()))

Diagnostics.configure(nil)
os.execute("rm -rf '" .. dir .. "'")
print(("app_open_timing_spec: %d checks"):format(checks))
