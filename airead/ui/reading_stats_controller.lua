--[[--
Data of the App's 阅读统计 page (airead.ui.app.reading_stats_page), mixed into the plugin: this
device's reading from KOReader's reading statistics (airead.lib.local_read_stats) and WeRead's
/readdata/detail (airead.lib.read_stats, read in the background worker), both as periods of
airead.lib.app.reading_chart_model.
]]

local LocalReadStats = require("airead.lib.local_read_stats")
local PluginUtil = require("airead.lib.plugin_util")
local ReadingChartModel = require("airead.lib.app.reading_chart_model")
local ReadStats = require("airead.lib.read_stats")
local UIManager = require("ui/uimanager")
local logger = require("airead.lib.logger")

local _ = PluginUtil.tr
local T = PluginUtil.T

local M = {}

-- WeRead's current period of each mode, kept for reading offline (a library_db shelf extra).
local KEPT_PREFIX = "read_stats:"

function M:appReadingStatsPage()
    return require("airead.ui.app.reading_stats_page"):new(self)
end

--- KOReader's reading statistics database (its statistics plugin writes it).
function M:readingStatisticsPath()
    return require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
end

--- One period for the page: callback(period), or callback(nil, message) when there is nothing to
--- show; WeRead data kept from before comes as callback(period, nil, note). callback() with
--- nothing: a newer request (another tab) replaced this one, the page asks again when needed.
function M:loadAppReadingStats(source, mode, base_time, callback)
    if source == "weread" then return self:loadWeReadReadingStats(mode, base_time, callback) end
    -- A local database, read on KOReader's thread once the page has shown that it is loading.
    UIManager:scheduleIn(0.1, function()
        local db, why = LocalReadStats.open(self:readingStatisticsPath())
        if not db then
            if why == "no_statistics" then
                return callback(nil, _("No reading recorded on this device yet. KOReader's own Reading statistics plugin records the reading time; nothing is recorded while it is turned off."))
            end
            return callback(nil, T(_("Could not read KOReader's reading statistics: %1"), PluginUtil.display_error(why)))
        end
        local ok, period = pcall(LocalReadStats.fetch, db, mode, base_time)
        db:close()
        if not ok then
            logger.warn("reading statistics unreadable:", tostring(period))
            return callback(nil, T(_("Could not read KOReader's reading statistics: %1"),
                PluginUtil.display_error(period)))
        end
        callback(period)
    end)
end

function M:loadWeReadReadingStats(mode, base_time, callback)
    if not self.settings:is_api_configured() then
        return callback(nil, _("Log in to see your WeRead reading statistics."))
    end
    local key = KEPT_PREFIX .. mode
    -- Offline or failed: the current period kept from before, with its time; else the message.
    local function kept_or(message)
        local saved = base_time == nil and self.library_db and self.library_db:getShelfExtra(key)
        if type(saved) == "table" and type(saved.data) == "table" then
            return callback(ReadingChartModel.from_weread(saved.data), nil,
                T(_("Updated %1"), os.date("%m-%d %H:%M", tonumber(saved.at) or 0)))
        end
        callback(nil, message)
    end
    if not self:isNetworkConnected() then
        return kept_or(_("Connect to the network to see your WeRead reading statistics."))
    end
    local started, why = self:appProfileWorker():start{
        kind = "read_stats",
        -- After the 我的 page's read; a newer tab's read replaces this one.
        queue = true,
        replace_active = true,
        task = function()
            -- This child's copy of the client: an expired web session is left to KOReader's process.
            self.client.renewal_disabled = true
            return ReadStats.fetch(self.client, mode, base_time)
        end,
        on_done = function(result)
            if type(result) == "table" and result.cancelled then return callback() end
            local data = type(result) == "table" and result.ok and type(result.value) == "table" and result.value
            if not data then
                local err = type(result) == "table" and result.error or "no answer"
                logger.warn("WeRead reading statistics failed:", tostring(err))
                return kept_or(T(_("Could not load WeRead reading statistics: %1"), PluginUtil.display_error(err)))
            end
            if base_time == nil and self.library_db then
                self.library_db:cacheShelfExtra(key, { at = os.time(), data = data })
            end
            callback(ReadingChartModel.from_weread(data))
        end,
    }
    if not started then
        kept_or(T(_("Could not load WeRead reading statistics: %1"), PluginUtil.display_error(why)))
    end
end

return M
