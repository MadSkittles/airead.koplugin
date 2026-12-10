-- "(<)" in the top bar closes the book. Its touch zone was the top 4% of the screen, less than
-- the bar: on a 1072x1448 Kindle the bar is 75 px and the icon 12..63 px, the zone 58 px. A tap
-- on the icon's lower part or the bar under it went to KOReader's top-left corner gesture (by
-- default "toggle page flipping", which does nothing for an EPUB) and did nothing: it took a few
-- taps to leave the book. The zone is KOReader's whole top-left corner now.
-- Run from the repo root with:
--   luajit spec/reader_topbar_back_spec.lua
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
package.preload["airead.ui.app.theme"] = function()
    return { px = function(units) return math.ceil(units * 1.8) end }
end

local Chrome = require("airead.ui.reader_chrome")
local zones = {}
local function noop() end
local host = setmetatable({
    settings = { get = function() return nil end },
    ui = {
        registerTouchZones = function(_self, list)
            for _i, zone in ipairs(list) do zones[zone.id] = zone end
        end,
    },
    installWeReadSelectionInvert = noop,
    installWeReadMenuTaps = noop,
    installWeReadFooter = noop,
    installWeReadBookmarkSync = noop,
    applyWeReadTopBar = noop,
    startWeReadMinuteRefresh = noop,
    installWeReadSelectionPopup = noop,
}, { __index = Chrome })
host:setupWeReadReaderChrome(nil, { local_book = true })

local back = zones.airead_chrome_topbar_back
expect(back and back.ges == "tap", "the (<) zone is registered")
local zone = back.screen_zone
-- Whether the zone holds the rectangle (x, y, w, h), in pixels of a 1072x1448 screen.
local function holds(x, y, w, h)
    local sw, sh = 1072, 1448
    local zx, zy = zone.ratio_x * sw, zone.ratio_y * sh
    local zw, zh = zone.ratio_w * sw, zone.ratio_h * sh
    return x >= zx and y >= zy and x + w <= zx + zw + 1e-6 and y + h <= zy + zh + 1e-6
end
expect(holds(42, 12, 51, 51), "the whole icon (42..93 x 12..63)")
expect(holds(0, 0, 134, 75), "the bar under and around the icon (75 px)")
expect(holds(0, 0, 134, 181), "KOReader's top-left corner (1/8 x 1/8): its gesture takes no tap meant for (<)")
expect(zone.ratio_w <= 0.15 + 1e-9 and zone.ratio_h <= 1 / 8 + 1e-9, "only the corner: the page below keeps its taps")
local overrides = {}
for _i, id in ipairs(back.overrides or {}) do overrides[id] = true end
expect(overrides.tap_top_left_corner, "ahead of KOReader's corner gesture")

-- Without the top bar (switched off, or not a reflowable book) the corner is KOReader's again.
host._weread_topbar = nil
expect(back.handler() == false, "no top bar: the tap goes on")

print(("reader_topbar_back_spec: %d checks"):format(checks))
