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
package.preload["ui/uimanager"] = function()
    return { setDirty = function() end, forceRePaint = function() repaints = repaints + 1 end,
        show = function() end, close = function() end }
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
print(("download_dialog_spec: %d checks"):format(checks))
