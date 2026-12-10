-- The 阅读统计 page's data (airead.ui.reading_stats_controller): this device's reading from
-- KOReader's statistics database, WeRead's /readdata/detail in the background worker, the
-- current periods kept for reading offline, and what the page says when there is nothing.
package.path = "./?.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, _delay, callback) callback() end }
end
package.preload["datastorage"] = function()
    return { getSettingsDir = function() return "/koreader/settings" end }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        T = function(text, ...)
            local values = { ... }
            return (text:gsub("%%(%d)", function(n) return tostring(values[tonumber(n)]) end))
        end,
        display_error = function(err) return tostring(err) end,
    }
end

-- KOReader's statistics database, faked.
local statistics = { exists = true, fail = false, opened = {}, closed = 0 }
package.preload["airead.lib.local_read_stats"] = function()
    return {
        open = function(path)
            statistics.opened[#statistics.opened + 1] = path
            if not statistics.exists then return nil, "no_statistics" end
            return { close = function() statistics.closed = statistics.closed + 1 end }
        end,
        fetch = function(_db, mode, base_time)
            if statistics.fail then error("disk I/O error") end
            return { source = "local", mode = mode, base_time = base_time or 0, total_seconds = 60 }
        end,
    }
end
-- /readdata/detail through airead.lib.read_stats, faked.
local fetched = {}
package.preload["airead.lib.read_stats"] = function()
    return {
        fetch = function(client, mode, base_time)
            fetched[#fetched + 1] = { mode = mode, base_time = base_time, renewal_disabled = client.renewal_disabled }
            if client.fail then error("HTTP 500") end
            return { mode = mode, base_time = 1796572800, total_read_time = 3600, read_days = 2, day_average = 514,
                buckets = {}, top_books = {}, allow_prev = true, allow_next = false }
        end,
    }
end

local Controller = require("airead.ui.reading_stats_controller")

-- The background worker runs the task at once (in the plugin: a child process).
local worker = { mode = "run", runs = {} }
function worker.start(_self, options)
    worker.runs[#worker.runs + 1] = options
    if worker.mode == "refused" then return false, "low_memory" end
    if worker.mode == "replaced" then
        options.on_done({ ok = false, cancelled = true, error = "replaced" })
        return true
    end
    local ok, value = pcall(options.task)
    options.on_done(ok and { ok = true, value = value } or { ok = false, error = value })
    return true
end

local state = { api = true, online = true }
local cache = {}
local host = setmetatable({
    settings = { is_api_configured = function() return state.api end },
    isNetworkConnected = function() return state.online end,
    client = {},
    library_db = {
        cacheShelfExtra = function(_self, name, value) cache[name] = value return true end,
        getShelfExtra = function(_self, name) return cache[name] end,
    },
    appProfileWorker = function() return worker end,
}, { __index = Controller })

local function load(source, mode, base_time)
    local answer
    host:loadAppReadingStats(source, mode, base_time, function(...) answer = { n = select("#", ...), ... } end)
    return answer
end

-- This device: KOReader's statistics database, read and closed.
local answer = load("local", "weekly", nil)
expect(statistics.opened[1] == "/koreader/settings/statistics.sqlite3", "KOReader's statistics database")
expect(answer[1].source == "local" and answer[1].mode == "weekly" and statistics.closed == 1, "read and closed")
answer = load("local", "monthly", 1796572800)
expect(answer[1].mode == "monthly" and answer[1].base_time == 1796572800, "another period")
statistics.exists = false
answer = load("local", "weekly", nil)
expect(answer[1] == nil and answer[2]:find("No reading recorded", 1, true), "no database: " .. tostring(answer[2]))
statistics.exists, statistics.fail = true, true
answer = load("local", "weekly", nil)
expect(answer[1] == nil and answer[2]:find("disk I/O error", 1, true) and statistics.closed == 3,
    "an unreadable database, closed all the same: " .. tostring(answer[2]))
statistics.fail = false
expect(#worker.runs == 0, "this device's reading needs no worker")

-- WeRead: not logged in.
state.api = false
answer = load("weread", "weekly", nil)
expect(answer[1] == nil and answer[2] == "Log in to see your WeRead reading statistics." and #worker.runs == 0,
    "log in first")
state.api = true

-- Online: fetched in the worker (its own client, never renewing), the current period kept.
answer = load("weread", "weekly", nil)
expect(#worker.runs == 1 and worker.runs[1].kind == "read_stats" and worker.runs[1].queue == true
    and worker.runs[1].replace_active == true, "a background read")
expect(fetched[1].mode == "weekly" and fetched[1].base_time == nil and fetched[1].renewal_disabled == true,
    "the current week, without renewing the login")
expect(answer[1].source == "weread" and answer[1].total_seconds == 3600 and answer[2] == nil and answer[3] == nil,
    "a WeRead period")
expect(type(cache["read_stats:weekly"]) == "table" and type(cache["read_stats:weekly"].data) == "table"
    and type(cache["read_stats:weekly"].at) == "number", "kept for offline")
answer = load("weread", "monthly", 1796572800)
expect(answer[1].source == "weread" and cache["read_stats:monthly"] == nil, "a past period is not kept")

-- Offline: what was kept, with its time; nothing kept yet: a hint.
state.online = false
local runs = #worker.runs
answer = load("weread", "weekly", nil)
expect(#worker.runs == runs and answer[1].source == "weread" and answer[3]:find("^Updated ")
    and answer[2] == nil, "kept data offline: " .. tostring(answer[3]))
answer = load("weread", "annually", nil)
expect(answer[1] == nil and answer[2] == "Connect to the network to see your WeRead reading statistics.",
    "offline, nothing kept")
answer = load("weread", "weekly", 1796572800 - 7 * 86400)
expect(answer[1] == nil and answer[2] == "Connect to the network to see your WeRead reading statistics.",
    "offline, a past week")
state.online = true

-- A failed read: what was kept, else the error.
host.client.fail = true
answer = load("weread", "weekly", nil)
expect(answer[1].source == "weread" and answer[3]:find("^Updated "), "kept data when the read fails")
answer = load("weread", "overall", nil)
expect(answer[1] == nil and answer[2]:find("Could not load WeRead reading statistics", 1, true)
    and answer[2]:find("HTTP 500", 1, true), "the error: " .. tostring(answer[2]))
host.client.fail = false

-- Replaced by a newer request (another tab): an empty answer, so the page asks again later.
worker.mode = "replaced"
answer = load("weread", "monthly", nil)
expect(answer.n == 0, "nothing for a replaced request")
worker.mode = "refused"
answer = load("weread", "monthly", nil)
expect(answer[1] == nil and answer[2]:find("low_memory", 1, true), "the worker could not start")

print(("reading_stats_controller_spec: %d checks"):format(checks))
