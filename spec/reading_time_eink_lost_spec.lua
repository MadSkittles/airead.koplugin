-- Offline reading time sent through the e-ink app protocol: when the answer is lost after the
-- upload (a timeout), the hours may already be counted. They are not sent again blindly (twice
-- the time would look like farming): the book's reading time is read before and after, and a
-- rise of most of what was sent counts as credited.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function() return { scheduleIn = function() end, close = function() end } end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.lib.read_stats"] = function() return {} end
package.preload["airead.ui.read_stats_view"] = function() return {} end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
local upload_error
package.preload["airead.lib.eink_readtime"] = function()
    return { upload = function(_eink, _book_id, entries)
        if upload_error then error(upload_error, 0) end
        local total = 0
        for _i, entry in ipairs(entries) do total = total + entry.seconds end
        return total
    end }
end
package.preload["airead.lib.reading_time_ledger"] = function()
    return {
        entries = function() return { { seconds = 200 }, { seconds = 100 } } end,
        total = function() return 300 end,
    }
end

local ReadReportUI = require("airead.ui.read_report")
local readings = {}
local host = setmetatable({
    library_db = { loadOfflineReading = function() return {} end },
    settings = { is_api_configured = function() return true end },
    client = { gateway = function(_self, api)
        assert(api == "/book/readinfo")
        return { readingTime = table.remove(readings, 1) }
    end },
    einkClient = function() return { refresh = function() return true end } end,
    backfill_worker = { start = function(self, job)
        self.job = job
        return true
    end },
}, { __index = ReadReportUI })

local function run()
    local result
    host:backfillReadingTimeEink("900001", function(value) result = value end)
    local job = host.backfill_worker.job
    job.on_done({ ok = true, value = job.task({ sleep = function() end }) })
    return result
end

-- The answer was lost but WeRead counted it: credited, not sent again.
readings, upload_error = { 1000, 1290 }, "timeout"
local result = run()
expect(result.credited == 290 and not result.error, "counted by WeRead: " .. tostring(result.credited))

-- Lost and not counted: an error, to be tried again later.
readings, upload_error = { 1000, 1000 }, "timeout"
result = run()
expect(result.error and not result.credited, "not counted: tried again later")

-- Refused before anything was sent (no connection): no reading back needed.
readings, upload_error = { 1000 }, "connection refused"
result = run()
expect(result.error and #readings == 0, "refused: one reading only, an error")

-- Sent and answered: credited as before.
readings, upload_error = { 1000 }, nil
result = run()
expect(result.credited == 300, "answered")
print(("reading_time_eink_lost_spec: %d checks"):format(checks))
