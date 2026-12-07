--[[--
Reading time on this device, from KOReader's reading statistics: the statistics plugin's
settings/statistics.sqlite3 (page_stat_data: when a page was shown and for how many seconds;
book: titles), for the App's 阅读统计 page (airead.ui.app.reading_stats_page).

Periods are in the device's local time, weeks from Monday (as WeRead's). fetch() returns the
period the chart model takes (airead.lib.app.reading_chart_model):
  source = "local", mode, base_time (0 for overall), is_current, allow_prev / allow_next,
  prev_base_time / next_base_time, total_seconds, read_days, day_average_seconds, pages,
  buckets = { { seconds, future, year, month, day, wday (1 = Monday) } } in time order
  (weekly / monthly: days; annually: months; overall: years since the first record),
  rank = { { title, seconds } } (the five most read, a book's files merged by title),
  from / to = the period's first and last day (os.date tables; not for overall).

db: rows(sql, ...) -> array of rows; open() makes one over KOReader's lua-ljsqlite3.
]]

local M = {}

local DAY = 86400
local RANK_SIZE = 5
-- strftime() key of a bucket, and the step from one bucket to the next.
local BUCKETS = {
    weekly = { format = "%Y-%m-%d", step = "daily" },
    monthly = { format = "%Y-%m-%d", step = "daily" },
    annually = { format = "%Y-%m", step = "monthly" },
    overall = { format = "%Y", step = "annually" },
}

local function midnight(t)
    t.hour, t.min, t.sec, t.isdst = 0, 0, 0, nil
    return t
end

--- Local midnight starting the week (Monday), month or year that contains ts; for "daily",
--- the day's own midnight.
function M.period_start(mode, ts)
    local t = midnight(os.date("*t", ts))
    if mode == "weekly" then
        t.day = t.day - (t.wday + 5) % 7
    elseif mode == "monthly" then
        t.day = 1
    elseif mode == "annually" then
        t.month, t.day = 1, 1
    end
    return os.time(t)
end

--- The start of the period `delta` periods (weeks, months, years; "daily": days) after the one
--- that starts at base (local midnight; DST-safe, unlike adding seconds).
function M.shift(mode, base, delta)
    local t = midnight(os.date("*t", base))
    if mode == "weekly" then
        t.day = t.day + 7 * delta
    elseif mode == "monthly" then
        t.month = t.month + delta
    elseif mode == "annually" then
        t.year = t.year + delta
    else
        t.day = t.day + delta
    end
    return os.time(t)
end

local function days_between(from, to)
    return math.floor((to - from) / DAY + 0.5)
end

local function value(db, query, ...)
    local row = db:rows(query, ...)[1]
    return row and row[1]
end

local function buckets(mode, from, to, now, sums)
    local spec = BUCKETS[mode]
    local list, ts = {}, from
    while ts < to do
        local t = os.date("*t", ts)
        list[#list + 1] = {
            seconds = sums[os.date(spec.format, ts)] or 0,
            future = ts > now,
            year = t.year, month = t.month, day = t.day,
            wday = (t.wday + 5) % 7 + 1,
        }
        ts = M.shift(spec.step, ts, 1)
    end
    return list
end

--- The reading recorded in a period: mode "weekly" | "monthly" | "annually" | "overall";
--- base_time: any time inside the period (nil: the current one); now: the clock (tests).
function M.fetch(db, mode, base_time, now)
    now = now or os.time()
    local period = { source = "local", mode = mode, total_seconds = 0, read_days = 0, pages = 0,
        day_average_seconds = 0, buckets = {}, rank = {} }
    local from, to, first_day
    if mode == "overall" then
        period.base_time, period.is_current, period.allow_prev, period.allow_next = 0, true, false, false
        local first = tonumber(value(db, "SELECT MIN(start_time) FROM page_stat_data WHERE duration > 0"))
        if not first then return period end
        from = M.period_start("annually", first)
        to = M.shift("annually", M.period_start("annually", now), 1)
        first_day = M.period_start("daily", first)
    else
        from = M.period_start(mode, tonumber(base_time) or now)
        to = M.shift(mode, from, 1)
        first_day = from
        period.base_time = from
        period.is_current = from <= now and now < to
        period.prev_base_time, period.next_base_time = M.shift(mode, from, -1), to
        period.allow_prev, period.allow_next = true, to <= now
        period.from = os.date("*t", from)
        period.to = os.date("*t", M.shift("daily", to, -1))
    end

    local range = " FROM page_stat_data WHERE start_time >= ? AND start_time < ?"
    period.total_seconds = tonumber(value(db, "SELECT COALESCE(SUM(duration), 0)" .. range, from, to)) or 0
    period.read_days = tonumber(value(db, "SELECT COUNT(*) FROM (SELECT strftime('%Y-%m-%d', start_time, "
        .. "'unixepoch', 'localtime') AS day" .. range .. " AND duration > 0 GROUP BY day)", from, to)) or 0
    period.pages = tonumber(value(db, "SELECT COUNT(DISTINCT id_book || ':' || page)" .. range
        .. " AND duration > 0", from, to)) or 0

    local sums = {}
    for _i, row in ipairs(db:rows("SELECT strftime(?, start_time, 'unixepoch', 'localtime') AS bucket, "
            .. "SUM(duration)" .. range .. " GROUP BY bucket", BUCKETS[mode].format, from, to)) do
        if row[1] then sums[tostring(row[1])] = tonumber(row[2]) or 0 end
    end
    period.buckets = buckets(mode, from, to, now, sums)

    -- One book in several files (完整版, 章节版) is several KOReader books with one title.
    for _i, row in ipairs(db:rows("SELECT TRIM(COALESCE(b.title, '')) AS name, SUM(p.duration) AS seconds "
            .. "FROM page_stat_data p JOIN book b ON b.id = p.id_book "
            .. "WHERE p.start_time >= ? AND p.start_time < ? AND p.duration > 0 "
            .. "GROUP BY name ORDER BY seconds DESC, name LIMIT " .. RANK_SIZE, from, to)) do
        period.rank[#period.rank + 1] = { title = tostring(row[1] or ""), seconds = tonumber(row[2]) or 0 }
    end

    -- Averaged over the days of the period so far (all of a past one; overall: since the first).
    local last_day = period.is_current and M.period_start("daily", now) or M.shift("daily", to, -1)
    local days = days_between(first_day, last_day) + 1
    period.day_average_seconds = days > 0 and math.floor(period.total_seconds / days) or 0
    return period
end

--- KOReader's statistics database at path, for fetch(); nil, "no_statistics" when the
--- statistics plugin never wrote one. Opened read-write but only read: a read-only
--- connection can fail on a database in WAL mode, and "rwc" would create an empty one.
function M.open(path)
    local file = path and io.open(path, "rb")
    if not file then return nil, "no_statistics" end
    file:close()
    local ok, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok then return nil, "sqlite_unavailable" end
    local opened, conn = pcall(SQ3.open, path, "rw")
    if not opened then return nil, tostring(conn) end
    -- KOReader's plugin may be writing (a book just closed): wait for it a little.
    pcall(function() conn:exec("PRAGMA busy_timeout = 2000") end)
    local db = {}
    function db.rows(_self, query, ...)
        local stmt = conn:prepare(query)
        local result = {}
        local args = { n = select("#", ...), ... }
        local ok_rows, err = pcall(function()
            if args.n > 0 then stmt:bind(unpack(args, 1, args.n)) end
            local row = stmt:step()
            while row do
                result[#result + 1] = row
                row = stmt:step()
            end
        end)
        pcall(function() stmt:close() end)
        if not ok_rows then error(err, 0) end
        return result
    end
    function db.close(_self) pcall(function() conn:close() end) end
    return db
end

return M
