-- 同步阅读数据 → 阅读时间上报 as an App page: the switches, interval, target book and status of
-- the original menu, without opening KOReader's menu.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local dialogs = {}
package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end, setDirty = function() end }
end
package.preload["ui/widget/buttondialog"] = function()
    return { new = function(_self, options) dialogs[#dialogs + 1] = options; return options end }
end
package.preload["airead.lib.logger"] = function() return { err = function() end, warn = function() end } end
package.preload["airead.lib.read_stats"] = function() return {} end
package.preload["airead.ui.read_stats_view"] = function() return {} end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        T = function(text, ...)
            local args = { ... }
            return (text:gsub("%%(%d+)", function(index) return tostring(args[tonumber(index)]) end))
        end,
        log_error = tostring,
        display_error = tostring,
    }
end
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_DARK_GRAY = 2, COLOR_LIGHT_GRAY = 3, COLOR_GRAY = 4 }
end
package.preload["device"] = function() return { screen = { scaleBySize = function(_self, value) return value end } } end
package.preload["ui/font"] = function()
    return { getFace = function(_self, name, size) return { name = name, size = size } end }
end
local pushed
package.preload["airead.ui.app.toggle_page"] = function()
    return { new = function(_self, title, rows) return { title = title, rows = rows } end }
end

local ReadReportUI = require("airead.ui.read_report")
local AppSettings = require("airead.ui.app_settings")

local config = { enabled = false, mode = "auto", book_id = "", book_title = "", interval_seconds = 30 }
local log = {}
local function note(text) log[#log + 1] = text end
local shell = {
    push = function(_self, page) pushed = page end,
    pop = function() note("pop") end,
    refresh = function() note("refresh") end,
}
local status = { running = true, count = 3, last_time = os.time{ year = 2026, month = 11, day = 30, hour = 2, min = 41 } }
local host = setmetatable({
    settings = {
        get = function(_self, key) if key == "read_report" then return config end end,
        set = function(_self, key, value) if key == "read_report" then config = value end end,
        flush = function() end,
    },
    stopReadReport = function(_self, reason) note("stop " .. tostring(reason)) end,
    maybeStartReadReport = function() note("start") end,
    showReadReportBookPicker = function() note("picker") end,
    showTransientInfo = function(_self, text) note("info " .. text) end,
    read_report = {
        reschedule = function(_self, reason) note("reschedule " .. reason) end,
        status = function() return status end,
    },
    getAppShelfSnapshot = function()
        return { books = { { bookId = "900001", title = "山谷来信", author = "作者甲" },
            { bookId = "MP_WXS_1", title = "某公众号" } } }
    end,
    appReadingStatsPage = function() return { name = "reading stats page" } end,
}, { __index = function(_t, key) return AppSettings[key] or ReadReportUI[key] end })

-- 启用阅读时间上报
host:setReadReportEnabled(true)
expect(config.enabled == true and log[#log] == "start", "on: reports start")
host:setReadReportEnabled(false)
expect(config.enabled == false and log[#log] == "stop nil", "off: reports stop")
config.mode = "manual"
host:setReadReportEnabled(true)
expect(log[#log - 1] == "info Please select a target book" and log[#log] == "picker", "manual without a book asks for one")
config.mode = "auto"

-- 仅在阅读时上报
host:setReadReportOnlyWhileReading(false)
expect(config.report_on_open == false and log[#log - 1] == "stop trigger_mode_changed" and log[#log] == "start",
    "the trigger change restarts the reports")

-- 上报间隔
local before = #log
host:setReadReportInterval(30)
expect(#log == before, "the same interval changes nothing")
host:setReadReportInterval(60)
expect(config.interval_seconds == 60 and log[#log] == "reschedule interval_changed", "a new interval reschedules")

-- 上报书籍
host:setReadReportBook({ bookId = "900001", title = "山谷来信" })
expect(config.mode == "manual" and config.book_id == "900001" and config.book_title == "山谷来信"
    and log[#log - 1] == "info Target book set: 山谷来信" and log[#log] == "start", "manual target set")
host:setReadReportAuto()
expect(config.mode == "auto" and config.book_id == "" and config.book_title == "", "back to auto")

-- The App page: 阅读统计 first (the reading time on this device and on WeRead), then the report
-- settings.
local rows = host:readingTimeRows(shell)
local titles = {}
for _i, row in ipairs(rows) do titles[#titles + 1] = row.title end
expect(table.concat(titles, ",") == "Reading statistics,Enable reading time report,Only report when reading,"
    .. "Report interval,Report target,Report status", table.concat(titles, ","))
expect(rows[1].subtitle == "Reading time on this device and on WeRead", "what the statistics row shows")
rows[1].link()
expect(pushed and pushed.name == "reading stats page", "it opens the 阅读统计 page")
table.remove(rows, 1)
expect(rows[1].get() == true and rows[2].get() == false, "switch states follow the settings")
rows[2].set(true)
expect(config.report_on_open == true, "the switch writes the setting")
expect(rows[3].subtitle_func() == "60 seconds", rows[3].subtitle_func())
status.target_book_title = nil
expect(rows[4].subtitle_func() == "Auto-associate with the book you are reading", rows[4].subtitle_func())
status.target_book_title = "山谷来信"
expect(rows[4].subtitle_func() == "Auto: 山谷来信", rows[4].subtitle_func())
config.mode, config.book_title = "manual", "山谷来信"
expect(rows[4].subtitle_func() == "Manual: 山谷来信", rows[4].subtitle_func())
expect(rows[5].subtitle_func() == "Running · Reported 3 times · last 02:41", rows[5].subtitle_func())

-- The interval chooser marks the current value.
rows[3].link()
local chooser = dialogs[#dialogs]
expect(chooser.buttons[1][1].text == "30 seconds" and chooser.buttons[2][1].text == "✓ 60 seconds",
    chooser.buttons[1][1].text .. " / " .. chooser.buttons[2][1].text)
chooser.buttons[1][1].callback()
expect(config.interval_seconds == 30 and log[#log] == "refresh", "choosing an interval refreshes the page")

-- The target chooser: auto, or a book from the App shelf (公众号 are not books).
rows[4].link()
local target = dialogs[#dialogs]
expect(#target.buttons == 2, "two choices")
target.buttons[2][1].callback()
expect(pushed and pushed.title == "Select a book to report reading time" and #pushed.rows == 1
    and pushed.rows[1].title == "山谷来信" and pushed.rows[1].subtitle == "作者甲", "shelf books to pick from")
pushed.rows[1].link()
expect(config.book_id == "900001" and log[#log - 1] == "pop" and log[#log] == "refresh", "picking sets the book")
rows[4].link()
dialogs[#dialogs].buttons[1][1].callback()
expect(config.mode == "auto", "auto from the chooser")
print(("app_reading_time_spec: %d checks"):format(checks))
