-- 阅读器双栏展示: two columns in landscape, one in portrait; set before the first render,
-- and switched on rotation only when it changes.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local width, height = 1448, 1072 -- landscape
local ticks = {}
package.preload["device"] = function()
    return { screen = { getWidth = function() return width end, getHeight = function() return height end } }
end
package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["ui/uimanager"] = function()
    return { nextTick = function(_self, callback) ticks[#ticks + 1] = callback end, scheduleIn = function() end,
        setDirty = function() end, show = function() end, close = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end

local Chrome = require("airead.ui.reader_chrome")
local stored = {}
local events = {}
local visible = 1
local host = setmetatable({
    _chrome_book_id = "1",
    settings = {
        get = function(_self, key, default) if stored[key] ~= nil then return stored[key] end return default end,
        set = function(_self, key, value) stored[key] = value end,
        flush = function() end,
    },
    ui = {
        rolling = {},
        document = {
            configurable = { visible_pages = 1 },
            setVisiblePageCount = function(_self, count) visible = count end,
            getVisiblePageCount = function() return visible end,
        },
        handleEvent = function(_self, event) events[#events + 1] = event end,
    },
}, { __index = Chrome })

-- Before the first render: landscape gets two columns (on by default).
host:applyWeReadColumnsEarly()
expect(visible == 2 and host.ui.document.configurable.visible_pages == 2 and #events == 0, "two columns early")

-- Rotating to portrait switches back to one column (through KOReader's event).
width, height = 1072, 1448
host:onSetRotationMode(0)
table.remove(ticks, 1)()
expect(events[1] and events[1].name == "SetVisiblePages" and events[1].arg == 1, "one column in portrait")
visible = 1
host:onSetRotationMode(0)
table.remove(ticks, 1)()
expect(#events == 1, "no change, no event")

-- Switched off: landscape stays single column.
stored.reader_chrome = { dual_column = false }
width, height = 1448, 1072
host:applyWeReadColumnsEarly()
expect(visible == 1, "setting off keeps one column")
print(("reader_columns_spec: %d checks"):format(checks))
