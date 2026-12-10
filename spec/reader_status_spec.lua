-- 阅读状态栏: settings with defaults, and the top bar (crengine header reserves the room,
-- a view module paints the bar over it) switched on and off.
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

local stored = {}
local events = {}
local host = setmetatable({
    settings = {
        get = function(_self, key, default) if stored[key] ~= nil then return stored[key] end return default end,
        set = function(_self, key, value) stored[key] = value end,
        flush = function(self) self.flushed = (self.flushed or 0) + 1 end,
    },
    ui = {
        rolling = {},
        document = { configurable = { status_line = 1 } },
        handleEvent = function(_self, event) events[#events + 1] = event end,
    },
    view = { view_modules = {} },
}, { __index = Chrome })

-- Defaults: everything shown, top bar on.
local status = host:chromeStatus()
expect(status.top_bar and status.time and status.battery and status.wifi and status.page, "defaults on")

-- Applying the top bar: crengine header on (reserves the room) and our painter registered.
host:applyWeReadTopBar()
expect(events[#events].name == "SetStatusLine" and events[#events].arg == 0, "header line enabled")
expect(host.view.view_modules.airead_topbar ~= nil, "top bar painter registered")
expect(host.ui.document.configurable.status_line == 1, "the document's own setting is not changed")

-- Switching the top bar off restores the document's header setting and removes the painter.
host:chromeSetStatus("top_bar", false)
expect(stored.reader_chrome.status.top_bar == false and host.settings.flushed == 1, "setting saved")
expect(events[#events].name == "SetStatusLine" and events[#events].arg == 1, "header back to the book setting")
expect(host.view.view_modules.airead_topbar == nil, "painter removed")
expect(host:chromeStatus().top_bar == false and host:chromeStatus().time == true, "other items untouched")

-- Other items only change what is painted.
local before = #events
host:chromeSetStatus("time", false)
expect(#events == before and host:chromeStatus().time == false, "time toggle needs no relayout")
host:chromeSetStatus("top_bar", true)
expect(events[#events].arg == 0 and host.view.view_modules.airead_topbar ~= nil, "top bar back on")

-- "(<)" (and the toolbar's ←) close the book back to the file browser / App, not to nothing.
host.stopWeReadAutoTurn = function() end
host.ui.onHome = function(ui) ui.went_home = true end
host.ui.onClose = function(ui) ui.closed_only = true end
expect(host:onAiReadTopBarBack() == true and host.ui.went_home and not host.ui.closed_only, "back goes home")
-- A tap: only on the bar (a quarter of its height of slack under it). Its zone is KOReader's
-- whole top-left corner, and under the bar a tap meant for the first lines closed the book.
host._weread_topbar_area = { y = 0, h = 42 }
host.ui.went_home = nil
expect(host:onAiReadTopBarBack({ pos = { x = 30, y = 20 } }) == true and host.ui.went_home, "on the bar: back")
host.ui.went_home = nil
expect(host:onAiReadTopBarBack({ pos = { x = 30, y = 50 } }) == true and host.ui.went_home, "just under it: back")
host.ui.went_home = nil
expect(host:onAiReadTopBarBack({ pos = { x = 30, y = 62 } }) == false and not host.ui.went_home,
    "on the first lines: not back")
host._weread_topbar_area = nil
expect(host:onAiReadTopBarBack({ pos = { x = 30, y = 20 } }) == false and not host.ui.went_home,
    "no bar painted: not back")

-- 每分钟自动刷新 (off by default): repaint the status strips on every minute while reading.
expect(host:chromeStatus().auto_refresh == false, "auto refresh off by default")
host:chromeSetStatus("auto_refresh", true)
expect(host:chromeStatus().auto_refresh == true and host._chrome_minute_tick ~= nil, "minute refresh scheduled")
host:chromeSetStatus("auto_refresh", false)
expect(host._chrome_minute_tick == nil, "minute refresh stopped")

-- Switching the top bar off while reading gives the book its header back.
host:removeWeReadTopBar()
expect(events[#events].arg == 1 and host.view.view_modules.airead_topbar == nil, "teardown restores")

-- Closing the book: nothing to restore (the saved setting never changed) and no relayout. A
-- relayout during CloseDocument marks KOReader's annotations for a page-number update that
-- then runs on the closed document and crashes (FlushSettings after closeDocument).
local header_writes = 0
host.ui.document._document = {
    getIntProperty = function() return 20 end,
    setIntProperty = function() header_writes = header_writes + 1 end,
}
host:applyWeReadTopBar()
local writes, before_close = header_writes, #events
host:removeWeReadTopBar(true)
expect(#events == before_close and header_writes == writes, "closing sends no SetStatusLine and keeps crengine as is")
expect(host.view.view_modules.airead_topbar == nil and not host._weread_topbar, "closing removes the painter")
-- 阅读进度百分比: on by default, a switch on the status bar page, shown after the page numbers.
package.preload["airead.ui.app.toggle_page"] = function()
    return { new = function(_self, title, rows) return { title = title, rows = rows } end }
end
require("airead.ui.app.theme").ref = function(units) return units end
expect(host:chromeStatus().percent == true, "percent on by default")
local status_rows = {}
for _i, row in ipairs(host:statusSettingsPage().rows) do status_rows[#status_rows + 1] = row.title end
expect(table.concat(status_rows, ",") == "Top title bar,Time,Battery,Wi-Fi status,Page numbers,Reading progress,"
    .. "Refresh every minute", table.concat(status_rows, ","))
host._chrome_footer_chapter = false -- no chapter context (a local book): the file's own pages
expect(host:chromeFooterRightText(25, 100, { page = true, percent = true }) == "25 / 100  25%",
    host:chromeFooterRightText(25, 100, { page = true, percent = true }))
expect(host:chromeFooterRightText(25, 100, { page = false, percent = true }) == "25%", "percent only")
expect(host:chromeFooterRightText(25, 100, { page = true, percent = false }) == "25 / 100", "pages only")
expect(host:chromeFooterRightText(25, 100, {}) == "", "neither")
-- One chapter file of a ten-chapter book: the book's percent, not the file's.
host._chrome_footer_chapter = { index = 3, count = 10, full_book = false }
expect(host:chromeFooterRightText(1, 20, { percent = true }) == "20%", host:chromeFooterRightText(1, 20, { percent = true }))

print(("reader_status_spec: %d checks"):format(checks))
