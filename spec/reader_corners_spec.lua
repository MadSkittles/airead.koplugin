-- 四角长按 in the reader: a hold in a corner with an action is taken over (other corners and
-- the rest of the page keep text selection); the action runs on release after 1 s; an early
-- release or a drag to another corner cancels it.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
local dirty = {}
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, show = function() end, close = function() end,
        setDirty = function(_self, widget, mode) dirty[#dirty + 1] = { widget = widget, mode = mode } end }
end
package.preload["ui/time"] = function() return { to_s = function(value) return value end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end
package.preload["device"] = function()
    return {
        screen = { getWidth = function() return 600 end, getHeight = function() return 800 end },
        input = { gesture_detector = { ges_hold_interval = 0.5 } },
    }
end

local Chrome = require("airead.ui.reader_chrome")
local marked = false
local toggles = 0
local saved = {}
local host = setmetatable({
    settings = {
        get = function(_self, key, default) if saved[key] ~= nil then return saved[key] end return default end,
        set = function(_self, key, value) saved[key] = value end,
        flush = function() end,
    },
    ui = {
        paging = true,
        getCurrentPage = function() return 3 end,
        bookmark = {
            isPageBookmarked = function() return marked end,
            onToggleBookmark = function()
                toggles = toggles + 1
                marked = not marked
                -- What the toggle shows itself (the bookmark sync: 书签已保存在本机…) comes after
                -- ours and replaces it (one toast at a time).
                toasts[#toasts + 1] = "sync notice " .. toggles
            end,
        },
    },
}, { __index = Chrome })

local function hold(index, at) return host:onAiReadCornerHold(index, { time = at }) end
local function release(index, at) return host:onAiReadCornerRelease(index, { time = at }) end

-- Defaults: 左上角 不设置 (the hold falls through to text selection), 右上角 书签, 右下角 全屏刷新.
expect(hold(1, 0) == false, "corner without an action keeps text selection")
expect(release(1, 1) == false, "no pending corner hold: release not taken")

expect(hold(2, 10) == true, "bookmark corner takes the hold")
expect(toggles == 0, "nothing happens before the release")
expect(release(2, 10.6) == true and toggles == 1 and toasts[#toasts - 1] == "Bookmark added"
    and toasts[#toasts] == "sync notice 1", "bookmark toggled after 1 s; our toast first, the toggle's own after it")

expect(hold(2, 20) == true and release(2, 20.2) == true and toggles == 1, "early release cancels")
expect(hold(2, 30) == true and release(4, 31) == true and toggles == 1, "drag to another corner cancels")
expect(release(2, 32) == false, "the cancelled hold is forgotten")

expect(hold(4, 40) == true and release(4, 40.6) == true and dirty[#dirty] and dirty[#dirty].mode == "full",
    "full refresh corner")

-- Choosing another action is saved and used.
host:chromeSetCornerAction("top_left", "bookmark")
expect(host:chromeCornerActions().top_left == "bookmark" and saved.reader_chrome.corners.top_left == "bookmark",
    "choice saved")
expect(hold(1, 50) == true and release(1, 50.7) == true and toggles == 2 and toasts[#toasts - 1] == "Bookmark removed",
    "chosen action runs")
host:chromeSetCornerAction("top_left", "bogus")
expect(host:chromeCornerActions().top_left == "bookmark", "unknown action ignored")
print(("reader_corners_spec: %d checks"):format(checks))
