--[[--
Pure model of the App's 阅读统计 page (airead.ui.app.reading_stats_page): what its summary card,
chart card, ranking card and period navigation show for a period of reading time, on this
device (airead.lib.local_read_stats) or on WeRead (from_weread adapts airead.lib.read_stats).

A period: source ("local" | "weread"), mode ("weekly" | "monthly" | "annually" | "overall"),
is_current, allow_prev / allow_next, total_seconds, read_days, day_average_seconds, pages
(local) or compare (WeRead: 0.12 = 12 % more than the period before), buckets = { { seconds,
future, year, month, day, wday (1 = Monday) } } in time order, rank = { { title, seconds } },
from / to (the first and last day: year, month, day), extra (WeRead: prefer_time_word,
prefer_category).

build(period, tr, now) -> {
  summary = { title, total, metrics = { { label, value } } },
  chart = { kind = "week", title, bars = { { label, ratio, future } }, checks = { { done, future, text } } }
        | { kind = "calendar", title, weekdays, rows, cells = { { day, level (0-3), future, column, row } } }
        | { kind = "bars", title, bars = { { label, ratio, future } } },
  rank = { title, rows = { { index, title, text, ratio } }, empty, extra },
  nav = { label, can_prev, can_next },
}
tr: the translation function (airead.lib.plugin_util.tr; tests pass the English text through).
]]

local M = {}

local CST = 8 * 3600 -- WeRead's periods are in Beijing time
local DAY = 86400
local WEEKDAYS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
local MAX_YEARS = 8
local RANK_SIZE = 5
-- Calendar shades by the time read that day: none, under 15 minutes, under 45, more.
local SHADE_LIMITS = { 15 * 60, 45 * 60 }
local SUMMARY_TITLES = { weekly = "Reading this week", monthly = "Reading this month", annually = "Reading this year" }

local function template(text, ...)
    local values = { ... }
    return (text:gsub("%%(%d)", function(n) return tostring(values[tonumber(n)]) end))
end

local function whole(value)
    return math.max(0, math.floor(tonumber(value) or 0))
end

--- The period's total: "1 小时 35 分钟", "45 分钟", "不足 1 分钟", "0 分钟".
function M.duration(seconds, tr)
    seconds = whole(seconds)
    if seconds == 0 then return template(tr("%1 min"), 0) end
    if seconds < 60 then return tr("< 1 min") end
    local minutes = math.floor(seconds / 60)
    local hours, rest = math.floor(minutes / 60), minutes % 60
    if hours == 0 then return template(tr("%1 min"), minutes) end
    if rest == 0 then return template(tr("%1 h"), hours) end
    return template(tr("%1 h %2 min"), hours, rest)
end

--- Under the bars, the dots and in the ranking: "1小时5分", "46分钟", "<1分钟"; "" for nothing.
function M.compact(seconds, tr)
    seconds = whole(seconds)
    if seconds == 0 then return "" end
    if seconds < 60 then return tr("<1m") end
    local minutes = math.floor(seconds / 60)
    local hours, rest = math.floor(minutes / 60), minutes % 60
    if hours == 0 then return template(tr("%1m"), minutes) end
    if rest == 0 then return template(tr("%1h"), hours) end
    return template(tr("%1h%2m"), hours, rest)
end

local function compare_text(value, tr)
    local percent = math.floor(math.abs(value) * 100 + 0.5)
    if percent == 0 then return tr("No change") end
    return (value > 0 and "↑" or "↓") .. percent .. "%"
end

local function summary(period, tr)
    local title
    if period.mode == "overall" then
        title = tr("Total reading time")
    elseif period.is_current then
        title = tr(SUMMARY_TITLES[period.mode] or "Reading time")
    else
        title = tr("Reading time")
    end
    local average = whole(period.day_average_seconds)
    local metrics = {
        { label = tr("Days read"), value = template(tr("%1 days"), whole(period.read_days)) },
        { label = tr("Daily average"), value = average > 0 and M.compact(average, tr) or template(tr("%1m"), 0) },
    }
    if period.source == "local" then
        metrics[3] = { label = tr("Pages read"), value = template(tr("%1 pages"), whole(period.pages)) }
    elseif tonumber(period.compare) then
        metrics[3] = { label = tr("From last period"), value = compare_text(tonumber(period.compare), tr) }
    end
    return { title = title, total = M.duration(period.total_seconds, tr), metrics = metrics }
end

-- Heights relative to the longest bar so far (days ahead have none).
local function ratio_of(items)
    local top = 0
    for _i, item in ipairs(items) do
        if not item.future then top = math.max(top, whole(item.seconds)) end
    end
    return function(item)
        if item.future or top == 0 then return 0 end
        return whole(item.seconds) / top
    end
end

local function shade(seconds)
    if seconds <= 0 then return 0 end
    if seconds < SHADE_LIMITS[1] then return 1 end
    if seconds < SHADE_LIMITS[2] then return 2 end
    return 3
end

local function weekdays(tr)
    local list = {}
    for index, name in ipairs(WEEKDAYS) do list[index] = tr(name) end
    return list
end

local function chart(period, tr)
    local buckets = period.buckets or {}
    local mode = period.mode
    if mode == "weekly" then
        local ratio = ratio_of(buckets)
        local result = { kind = "week", title = tr("Reading rhythm"), bars = {}, checks = {} }
        for index, bucket in ipairs(buckets) do
            local seconds = whole(bucket.seconds)
            result.bars[index] = { label = tr(WEEKDAYS[bucket.wday or index] or ""), ratio = ratio(bucket),
                future = bucket.future == true }
            result.checks[index] = { done = seconds > 0 and not bucket.future, future = bucket.future == true,
                text = bucket.future and "" or M.compact(seconds, tr) }
        end
        return result
    elseif mode == "monthly" then
        local result = { kind = "calendar", title = tr("Reading calendar"), weekdays = weekdays(tr), cells = {}, rows = 0 }
        local first = (buckets[1] and buckets[1].wday) or 1
        for index, bucket in ipairs(buckets) do
            local linear = first - 1 + index - 1
            local row = math.floor(linear / 7) + 1
            result.cells[index] = { day = bucket.day or index, future = bucket.future == true,
                level = bucket.future and 0 or shade(whole(bucket.seconds)), column = linear % 7 + 1, row = row }
            result.rows = math.max(result.rows, row)
        end
        return result
    end
    local shown = buckets
    if mode == "overall" and #buckets > MAX_YEARS then
        shown = {}
        for index = #buckets - MAX_YEARS + 1, #buckets do shown[#shown + 1] = buckets[index] end
    end
    local ratio = ratio_of(shown)
    local result = { kind = "bars", title = tr(mode == "overall" and "Yearly trend" or "Monthly trend"), bars = {} }
    for index, bucket in ipairs(shown) do
        result.bars[index] = { label = tostring(mode == "overall" and bucket.year or bucket.month),
            ratio = ratio(bucket), future = bucket.future == true }
    end
    return result
end

local function rank(period, tr)
    local items, top = {}, 0
    for index, item in ipairs(period.rank or {}) do
        if index > RANK_SIZE then break end
        items[index] = item
        top = math.max(top, whole(item.seconds))
    end
    local result = { title = tr("Most-read books"), rows = {} }
    for index, item in ipairs(items) do
        local seconds = whole(item.seconds)
        local title = tostring(item.title or "")
        result.rows[index] = { index = index, title = title ~= "" and title or tr("Untitled"),
            text = M.compact(seconds, tr), ratio = top > 0 and seconds / top or 0 }
    end
    if #result.rows == 0 then result.empty = tr("No book records in this period") end
    local extra = period.extra
    if period.source == "weread" and (period.mode == "annually" or period.mode == "overall")
        and type(extra) == "table" then
        local parts = {}
        if type(extra.prefer_time_word) == "string" and extra.prefer_time_word ~= "" then
            parts[#parts + 1] = template(tr("Usually reads: %1"), extra.prefer_time_word)
        end
        if type(extra.prefer_category) == "string" and extra.prefer_category ~= "" then
            parts[#parts + 1] = template(tr("Favorite: %1"), extra.prefer_category)
        end
        if #parts > 0 then result.extra = table.concat(parts, " · ") end
    end
    return result
end

local function day_label(t, tr)
    return template(tr("%1/%2"), t.month, t.day)
end

local function nav(period, tr, now_year)
    if period.mode == "overall" then
        return { label = tr("All reading records"), can_prev = false, can_next = false }
    end
    local from, to = period.from or {}, period.to or {}
    local label
    if period.mode == "weekly" then
        label = day_label(from, tr) .. " – " .. day_label(to, tr)
        if from.year ~= now_year then label = template(tr("Year %1"), from.year) .. " " .. label end
    elseif period.mode == "monthly" then
        -- "%2/%1": 12/2026 in English, 2026年12月 in Chinese (the translation reorders).
        label = template(tr("%2/%1"), from.year, from.month)
    else
        label = template(tr("Year %1"), from.year)
    end
    return { label = label, can_prev = period.allow_prev == true, can_next = period.allow_next == true }
end

local function cst_day(ts)
    local t = os.date("!*t", ts + CST)
    return { year = t.year, month = t.month, day = t.day, wday = (t.wday + 5) % 7 + 1 }
end

function M.build(period, tr, now)
    period = type(period) == "table" and period or {}
    tr = tr or function(text) return text end
    now = now or os.time()
    local now_year = period.source == "weread" and cst_day(now).year or os.date("*t", now).year
    return { summary = summary(period, tr), chart = chart(period, tr), rank = rank(period, tr),
        nav = nav(period, tr, now_year) }
end

--- A period of WeRead reading from airead.lib.read_stats.fetch() (Beijing time): every day of
--- a week or month, every month of a year, every year since the first one read.
function M.from_weread(data, now)
    data = type(data) == "table" and data or {}
    now = now or os.time()
    local mode = data.mode or "monthly"
    local base = tonumber(data.base_time) or 0
    local function key(t)
        if mode == "annually" then return t.year * 100 + t.month end
        if mode == "overall" then return t.year end
        return t.year * 10000 + t.month * 100 + t.day
    end
    local sums = {}
    for _i, bucket in ipairs(data.buckets or {}) do
        local k = key(cst_day(tonumber(bucket.ts) or 0))
        sums[k] = (sums[k] or 0) + whole(bucket.value)
    end
    local today = cst_day(now)
    local buckets = {}
    if mode == "weekly" or mode == "monthly" then
        local first = cst_day(base)
        for index = 0, 30 do
            local ts = base + index * DAY
            local t = cst_day(ts)
            if (mode == "weekly" and index >= 7) or (mode == "monthly" and t.month ~= first.month) then break end
            t.seconds, t.future = sums[key(t)] or 0, ts > now
            buckets[#buckets + 1] = t
        end
    elseif mode == "annually" then
        local year = cst_day(base).year
        for month = 1, 12 do
            buckets[month] = { year = year, month = month, day = 1, seconds = sums[year * 100 + month] or 0,
                future = year > today.year or (year == today.year and month > today.month) }
        end
    else
        local first_year = today.year
        for year in pairs(sums) do first_year = math.min(first_year, year) end
        for year = first_year, today.year do
            buckets[#buckets + 1] = { year = year, month = 1, day = 1, seconds = sums[year] or 0 }
        end
    end
    local rank_list = {}
    for _i, item in ipairs(data.top_books or {}) do
        rank_list[#rank_list + 1] = { title = item.title or "", seconds = whole(item.seconds) }
    end
    local category = type(data.prefer_category) == "table" and data.prefer_category[1]
        and data.prefer_category[1].title or data.prefer_category_word
    local period = {
        source = "weread", mode = mode, base_time = base,
        is_current = mode == "overall" or data.allow_next ~= true,
        allow_prev = data.allow_prev == true, allow_next = data.allow_next == true,
        prev_base_time = data.prev_base_time, next_base_time = data.next_base_time,
        total_seconds = whole(data.total_read_time), read_days = whole(data.read_days),
        day_average_seconds = whole(data.day_average), compare = tonumber(data.compare),
        buckets = buckets, rank = rank_list,
        extra = { prefer_time_word = data.prefer_time_word, prefer_category = category },
    }
    if mode ~= "overall" then
        period.from = cst_day(base)
        if mode == "annually" then
            period.to = { year = period.from.year, month = 12, day = 31 }
        else
            period.to = buckets[#buckets] or period.from
        end
    end
    return period
end

return M
