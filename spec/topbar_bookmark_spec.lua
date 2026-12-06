-- The top bar's bookmark slot (where its ribbon shows, through to the right edge): a tap there
-- adds or removes this page's bookmark. The ribbon is drawn left of KOReader's top-right corner,
-- the zone of its own bookmark tap, so a tap on the ribbon opened the toolbar (the rest of the
-- top band's tap). Outside the slot, or with the bar hidden, the tap goes on as before.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, setDirty = function() end, show = function() end, close = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
package.preload["airead.ui.app.widgets"] = function() return { toast = function() end } end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
end

local Chrome = require("airead.ui.reader_chrome")
local toggled = 0
local host = setmetatable({ chromeToggleBookmark = function() toggled = toggled + 1 end }, { __index = Chrome })
local function tap(x, y) return host:onAiReadTopBarBookmarkTap({ pos = { x = x, y = y } }) end

-- No top bar (hidden, or not painted yet): the tap goes on.
expect(tap(498, 20) == false and toggled == 0, "no bar: passed on")

-- The bar painted with its slot from the ribbon's place (488) to the right edge, 0..55 high.
host._weread_bookmark_slot = { x = 488, y = 0, w = 112, h = 55 }
expect(tap(498, 20) == true and toggled == 1, "on the ribbon: the bookmark toggles")
expect(tap(590, 50) == true and toggled == 2, "anywhere in the slot, the corner too")
expect(tap(480, 20) == false and toggled == 2, "left of the slot: the toolbar's")
expect(tap(498, 80) == false and toggled == 2, "under the bar: KOReader's own taps")
expect(host:onAiReadTopBarBookmarkTap(nil) == false, "no gesture")
print(("topbar_bookmark_spec: %d checks"):format(checks))
