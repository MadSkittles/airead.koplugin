-- The download dialog repaints at most once every few seconds: each stage of each chapter changed
-- its title and forced an e-ink refresh, 2-3 per chapter, which costs more than the downloads on
-- an e-reader. The latest title is shown by the next repaint; the end is always shown.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function widget_class()
    local class = {}
    class.__index = class
    function class:extend(o)
        o = o or {}
        o.__index = o
        return setmetatable(o, self)
    end
    function class:new(o)
        o = setmetatable(o or {}, self)
        if o.init then o:init() end
        return o
    end
    function class:getSize() return { w = 300, h = 40 } end
    function class:setText(text) self.text = text end
    function class:setPercentage(value) self.percentage = value end
    return class
end
for _i, name in ipairs({ "ui/widget/buttontable", "ui/widget/container/centercontainer",
    "ui/widget/container/framecontainer", "ui/widget/container/inputcontainer", "ui/widget/progresswidget",
    "ui/widget/textwidget", "ui/widget/textboxwidget", "ui/widget/verticalgroup", "ui/widget/verticalspan" }) do
    package.preload[name] = widget_class
end
package.preload["ffi/blitbuffer"] = function() return { COLOR_WHITE = 0, COLOR_BLACK = 1 } end
local device = {}
package.preload["device"] = function()
    device.screen = { getWidth = function() return 600 end, getHeight = function() return 800 end,
        getSize = function() return { w = 600, h = 800 } end,
        scaleBySize = function(_self, value) return value end }
    return device
end
package.preload["ui/font"] = function() return { getFace = function() return {} end } end
package.preload["ui/geometry"] = function() return { new = function(_self, o) return o end } end
package.preload["ui/size"] = function()
    return setmetatable({}, { __index = function() return setmetatable({}, { __index = function() return 1 end }) end })
end
local repaints = 0
local scheduled = {}
package.preload["ui/uimanager"] = function()
    return { setDirty = function() end, forceRePaint = function() repaints = repaints + 1 end,
        show = function() end, close = function() end,
        scheduleIn = function(_self, delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn } end,
        unschedule = function(_self, fn)
            for index = #scheduled, 1, -1 do
                if scheduled[index].fn == fn then table.remove(scheduled, index) end
            end
        end }
end
local clock = 10 * 1000 * 1000
package.preload["ui/time"] = function() return { now = function() return clock end } end

local DownloadDialog = require("airead.ui.download_dialog")
local dialog = DownloadDialog:new{ title = "Downloading", progress_max = 100 }

dialog:setTitle("Downloading chapter 1/100")
expect(repaints == 1, "the first change shows")
dialog:setTitle("Processing chapter 1/100")
dialog:reportProgress(1)
dialog:setTitle("Downloading chapter 2/100")
expect(repaints == 1, "no further repaint within the interval")
expect(dialog.title_widget.text == "Downloading chapter 2/100", "the latest title is ready for the next repaint")
clock = clock + 3 * 1000 * 1000
dialog:setTitle("Processing chapter 2/100")
expect(repaints == 2, "the next repaint after the interval")
dialog:reportProgress(100)
expect(repaints == 3, "the end is always shown")

-- While the device shows its lock screen (a Kindle may lock during a long download), nothing is
-- repainted: the dialog's quick black-and-white refresh would mark the lock screen's picture.
-- KOReader repaints everything on wake, so the latest state shows then.
local locked = DownloadDialog:new{ title = "Downloading", progress_max = 100 }
device.screen_saver_mode = true
clock = clock + 10 * 1000 * 1000
locked:setTitle("Downloading chapter 3/100")
locked:reportProgress(100)
expect(repaints == 3, "no repaint over the lock screen: " .. repaints)
device.screen_saver_mode = false
clock = clock + 10 * 1000 * 1000
locked:setTitle("Downloading chapter 4/100")
expect(repaints == 4, "repaints again once awake")

-- A change within the interval is shown when the interval ends. A whole book: each chapter
-- goes 正在下载章节 N → (its download, 3 s or more) → 正在下载图片 N → 正在下载章节 N+1 at once.
-- The repaint always fell on 正在下载图片 and the next chapter's title, dropped within the
-- interval, never showed: the dialog said 正在下载图片 for the whole book.
scheduled = {}
local book = DownloadDialog:new{ title = "Downloading", progress_max = 100 }
clock = clock + 10 * 1000 * 1000
book:setTitle("Downloading chapter 5/100")
local shown = repaints
clock = clock + 3500 * 1000
book:setTitle("Downloading images · chapter 5/100")
expect(repaints == shown + 1, "the interval over: shown at once")
clock = clock + 500 * 1000
book:reportProgress(5)
book:setTitle("Downloading chapter 6/100")
expect(repaints == shown + 1 and #scheduled == 1, "within the interval: one repaint due")
expect(math.abs(scheduled[1].delay - 2.5) < 0.001, "due when the interval ends: " .. tostring(scheduled[1].delay))
clock = clock + 2500 * 1000
table.remove(scheduled, 1).fn()
expect(repaints == shown + 2 and book.title_widget.text == "Downloading chapter 6/100",
    "the next chapter's title shows")
-- Nothing changed since: nothing more is due.
expect(#scheduled == 0, "nothing more due")
-- A due repaint that finds the latest already shown does nothing.
clock = clock + 1000 * 1000
book:setTitle("Downloading chapter 7/100")
expect(#scheduled == 1, "due again")
local due = table.remove(scheduled, 1)
book:reportProgress(100) -- the end, shown at once
clock = clock + 3000 * 1000
due.fn()
expect(repaints == shown + 3 and #scheduled == 0, "shown already: no second repaint")
-- Closed: what was due does not repaint it.
local closing = DownloadDialog:new{ title = "Downloading", progress_max = 100 }
closing:setTitle("Downloading chapter 1/2")
closing:setTitle("Downloading chapter 2/2")
expect(#scheduled == 1, "due")
closing:close()
expect(#scheduled == 0, "unscheduled when closed")
print(("download_dialog_spec: %d checks"):format(checks))
