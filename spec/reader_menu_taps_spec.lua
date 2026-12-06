-- In the App reading interface, the taps KOReader uses for its own menus (top and bottom of the
-- page) open the App toolbar instead; swipes keep KOReader's menus, and closing the book gives
-- KOReader its taps back.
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
    return { scheduleIn = function() end, setDirty = function() end, show = function() end, close = function() end,
        nextTick = function(_self, callback) callback() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end

local Chrome = require("airead.ui.reader_chrome")

-- KOReader's ReaderMenu / ReaderConfig: the zone handlers call these methods on the instances.
local MenuClass = {
    onTapShowMenu = function() return "koreader menu" end,
    onSwipeShowMenu = function() return "koreader swipe menu" end,
}
local ConfigClass = { onTapShowConfigMenu = function() return "koreader config" end }
-- ReaderFooter: under the App footer, KOReader's footer still takes taps on the last strip.
local FooterClass = { TapFooter = function() return "koreader footer" end }
local menu = setmetatable({}, { __index = MenuClass })
local config = setmetatable({}, { __index = ConfigClass })
local footer = setmetatable({}, { __index = FooterClass })
-- KOReader's gestures plugin: its corner zones call gestureAction(<gesture name>, ges).
local GesturesClass = { gestureAction = function(_self, action) return "koreader gesture " .. action end }
local gestures = setmetatable({}, { __index = GesturesClass })

local toolbars = 0
local host = setmetatable({
    ui = { menu = menu, config = config, gestures = gestures },
    view = { footer = footer },
    showWeReadReaderToolbar = function() toolbars = toolbars + 1 end,
}, { __index = Chrome })

host:installWeReadMenuTaps()
expect(menu:onTapShowMenu({ pos = { x = 300, y = 20 } }) == true and toolbars == 1,
    "a tap at the top opens the App toolbar")
expect(config:onTapShowConfigMenu() == true and toolbars == 2, "a tap at the bottom opens the App toolbar")
expect(footer:TapFooter({ pos = { x = 90, y = 790 } }) == true and toolbars == 3,
    "a tap on the footer opens the App toolbar instead of cycling KOReader's hidden footer")
expect(menu:onSwipeShowMenu() == "koreader swipe menu", "a swipe still opens KOReader's menu")

-- Menus set to open on swipes only: taps there do nothing, as in KOReader.
menu.activation_menu, config.activation_menu = "swipe", "swipe"
expect(menu:onTapShowMenu({}) == nil and config:onTapShowConfigMenu() == nil and toolbars == 3,
    "taps are left alone when the menus open on swipes only")
menu.activation_menu, config.activation_menu = nil, nil

host:installWeReadMenuTaps()
expect(menu:onTapShowMenu({}) == true and toolbars == 4, "installing twice keeps one replacement")

-- The bottom-left corner tap (KOReader's default on a device with a front light: the light on/
-- off) is the footer's clock here, where a tap at the bottom opens the toolbar: it does too. The
-- other gestures are KOReader's; the zone keeps its place (links and underlines go first).
expect(gestures:gestureAction("tap_left_bottom_corner", {}) == true and toolbars == 5,
    "the bottom-left corner opens the App toolbar")
expect(gestures:gestureAction("tap_top_right_corner", {}) == "koreader gesture tap_top_right_corner"
    and toolbars == 5, "the other corners are KOReader's")

host:uninstallWeReadMenuTaps()
expect(gestures:gestureAction("tap_left_bottom_corner", {}) == "koreader gesture tap_left_bottom_corner"
    and rawget(gestures, "gestureAction") == nil, "closing the book gives the corner back")
expect(menu:onTapShowMenu({}) == "koreader menu", "closing the book gives the top taps back to KOReader")
expect(config:onTapShowConfigMenu() == "koreader config", "closing the book gives the bottom taps back")
expect(footer:TapFooter({}) == "koreader footer", "closing the book gives the footer taps back")
expect(rawget(menu, "onTapShowMenu") == nil and rawget(config, "onTapShowConfigMenu") == nil
        and rawget(footer, "TapFooter") == nil,
    "nothing is left on KOReader's instances")

-- A replacement another plugin made earlier is put back as it was.
local earlier = function() return "earlier" end
menu.onTapShowMenu = earlier
host:installWeReadMenuTaps()
expect(menu:onTapShowMenu({}) == true, "the App toolbar wins while the book is open")
host:uninstallWeReadMenuTaps()
expect(menu.onTapShowMenu == earlier, "the earlier replacement is restored")
host:uninstallWeReadMenuTaps()
expect(menu.onTapShowMenu == earlier, "uninstalling twice changes nothing")

-- Without KOReader's menu modules (e.g. a non-touch device) nothing breaks.
local bare = setmetatable({ ui = {} }, { __index = Chrome })
bare:installWeReadMenuTaps()
bare:uninstallWeReadMenuTaps()
expect(true)

-- 排版 → KOReader 排版设置: the App toolbar closes and KOReader's own bottom menu opens, where a
-- long press on an option makes it the default.
local events, closed = {}, 0
local reader = setmetatable({
    ui = { handleEvent = function(_self, event) events[#events + 1] = event.name end },
    _chrome_toolbar = { close = function() closed = closed + 1 end },
}, { __index = Chrome })
reader:chromeShowKOReaderConfig()
expect(closed == 1 and events[1] == "ShowConfigMenu" and #events == 1,
    "the App toolbar closes and KOReader's bottom menu opens")
print(("reader_menu_taps_spec: %d checks"):format(checks))
