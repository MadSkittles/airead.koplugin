-- The App's 阅读统计 page model: what the summary, the chart, the ranking and the period
-- navigation show for a period of reading time on this device (airead.lib.local_read_stats)
-- or on WeRead (from_weread: airead.lib.read_stats, Beijing-time periods).
package.path = "./?.lua;" .. package.path
local Model = require("airead.lib.app.reading_chart_model")
local ReadStats = require("airead.lib.read_stats")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local function tr(text) return text end

local function day(year, month, d, wday, seconds, future)
    return { year = year, month = month, day = d, wday = wday, seconds = seconds, future = future or nil }
end
local function joined(list, field)
    local out = {}
    for index, item in ipairs(list) do out[index] = tostring(item[field]) end
    return table.concat(out, ",")
end

-- Durations: the big total, and the compact form of bars, dots and the ranking.
expect(Model.duration(0, tr) == "0 min" and Model.duration(30, tr) == "< 1 min"
    and Model.duration(5700, tr) == "1 h 35 min" and Model.duration(7200, tr) == "2 h", "big durations")
expect(Model.compact(0, tr) == "" and Model.compact(30, tr) == "<1m" and Model.compact(59 * 60, tr) == "59m"
    and Model.compact(3600, tr) == "1h" and Model.compact(3900, tr) == "1h5m", "compact durations")
local zh = { ["%1h%2m"] = "%1小时%2分", ["%1m"] = "%1分钟" }
expect(Model.compact(3900, function(text) return zh[text] or text end) == "1小时5分", "translated compact")

-- This week on this device (Wednesday 9 December 2026).
local NOW = os.time{ year = 2026, month = 12, day = 9, hour = 20 }
local week = {
    source = "local", mode = "weekly", is_current = true, allow_prev = true, allow_next = false,
    total_seconds = 5700, read_days = 3, day_average_seconds = 1900, pages = 5,
    buckets = { day(2026, 12, 7, 1, 1200), day(2026, 12, 8, 2, 2100), day(2026, 12, 9, 3, 2400),
        day(2026, 12, 10, 4, 0, true), day(2026, 12, 11, 5, 0, true), day(2026, 12, 12, 6, 0, true),
        day(2026, 12, 13, 7, 0, true) },
    rank = { { title = "山谷来信", seconds = 3000 }, { title = "夜航随笔", seconds = 2700 } },
    from = { year = 2026, month = 12, day = 7 }, to = { year = 2026, month = 12, day = 13 },
}
local view = Model.build(week, tr, NOW)
expect(view.summary.title == "Reading this week" and view.summary.total == "1 h 35 min", "summary")
expect(#view.summary.metrics == 3 and view.summary.metrics[1].label == "Days read"
    and view.summary.metrics[1].value == "3 days" and view.summary.metrics[2].label == "Daily average"
    and view.summary.metrics[2].value == "31m" and view.summary.metrics[3].label == "Pages read"
    and view.summary.metrics[3].value == "5 pages", "days, average, pages")
local chart = view.chart
expect(chart.kind == "week" and chart.title == "Reading rhythm" and #chart.bars == 7, "the week's rhythm")
expect(joined(chart.bars, "label") == "Mon,Tue,Wed,Thu,Fri,Sat,Sun", "weekday labels")
expect(joined(chart.bars, "ratio") == "0.5,0.875,1,0,0,0,0", "bar heights " .. joined(chart.bars, "ratio"))
expect(joined(chart.checks, "done") == "true,true,true,false,false,false,false", "the dots")
expect(joined(chart.checks, "future") == "false,false,false,true,true,true,true", "days ahead")
expect(joined(chart.checks, "text") == "20m,35m,40m,,,,", "time per day " .. joined(chart.checks, "text"))
expect(view.rank.title == "Most-read books" and #view.rank.rows == 2 and view.rank.rows[1].title == "山谷来信"
    and view.rank.rows[1].text == "50m" and view.rank.rows[1].ratio == 1 and view.rank.rows[2].ratio == 0.9
    and view.rank.rows[2].index == 2, "ranking")
expect(view.nav.label == "12/7 – 12/13" and view.nav.can_prev and not view.nav.can_next, "this week's dates")

-- A past week: the period word goes, forward is possible; another year shows its year.
week.is_current, week.allow_next = false, true
week.from, week.to = { year = 2025, month = 12, day = 29 }, { year = 2026, month = 1, day = 4 }
view = Model.build(week, tr, NOW)
expect(view.summary.title == "Reading time" and view.nav.can_next, "a past week")
expect(view.nav.label == "Year 2025 12/29 – 1/4", "the year shown: " .. view.nav.label)

-- December 2026 as a calendar: Monday first, 1 December a Tuesday.
local month = { source = "local", mode = "monthly", is_current = true, allow_prev = true, allow_next = false,
    total_seconds = 6300, read_days = 4, day_average_seconds = 700, pages = 6, buckets = {}, rank = {},
    from = { year = 2026, month = 12, day = 1 }, to = { year = 2026, month = 12, day = 31 } }
local levels = { [6] = 600, [7] = 1200, [8] = 2700, [9] = 2400 }
for d = 1, 31 do
    month.buckets[d] = day(2026, 12, d, (d % 7) + 1, levels[d] or 0, d > 9)
end
-- 1 December: Tuesday (wday 2); d % 7 + 1 gives 2 for d = 1.
view = Model.build(month, tr, NOW)
chart = view.chart
expect(view.summary.title == "Reading this month" and chart.kind == "calendar" and chart.title == "Reading calendar",
    "a calendar")
expect(#chart.weekdays == 7 and chart.weekdays[1] == "Mon" and chart.weekdays[7] == "Sun", "weekday header")
expect(#chart.cells == 31 and chart.rows == 5, "31 days in 5 weeks")
local first, seventh, last = chart.cells[1], chart.cells[7], chart.cells[31]
expect(first.day == 1 and first.column == 2 and first.row == 1, "1 December under Tuesday")
expect(seventh.column == 1 and seventh.row == 2 and last.column == 4 and last.row == 5, "Monday the 7th, Thursday the 31st")
expect(chart.cells[5].level == 0 and chart.cells[6].level == 1 and chart.cells[7].level == 2
    and chart.cells[8].level == 3 and chart.cells[9].level == 2, "shades: none, <15 min, <45 min, more")
expect(chart.cells[10].future and not chart.cells[9].future, "the days ahead")
expect(view.rank.empty == "No book records in this period" and #view.rank.rows == 0, "no ranking")
expect(view.nav.label == "12/2026", "the month: " .. view.nav.label)

-- A year in June: twelve months, July on ahead.
local june = os.time{ year = 2026, month = 6, day = 15, hour = 12 }
local year = { source = "local", mode = "annually", is_current = true, allow_prev = true, allow_next = false,
    total_seconds = 900, read_days = 2, day_average_seconds = 5, pages = 3, buckets = {}, rank = {},
    from = { year = 2026, month = 1, day = 1 }, to = { year = 2026, month = 12, day = 31 } }
for m = 1, 12 do year.buckets[m] = { year = 2026, month = m, day = 1, seconds = m == 3 and 900 or 0, future = m > 6 } end
view = Model.build(year, tr, june)
expect(view.summary.title == "Reading this year" and view.chart.kind == "bars" and view.chart.title == "Monthly trend",
    "months")
expect(joined(view.chart.bars, "label") == "1,2,3,4,5,6,7,8,9,10,11,12" and view.chart.bars[3].ratio == 1
    and view.chart.bars[7].future and not view.chart.bars[6].future, "per month")
expect(view.nav.label == "Year 2026", "the year")

-- Everything: the last eight years, no navigation.
local all = { source = "local", mode = "overall", is_current = true, allow_prev = false, allow_next = false,
    total_seconds = 36000, read_days = 20, day_average_seconds = 100, pages = 400, buckets = {},
    rank = { { title = "", seconds = 60 } } }
for y = 2017, 2026 do all.buckets[#all.buckets + 1] = { year = y, month = 1, day = 1, seconds = (y - 2016) * 60 } end
view = Model.build(all, tr, NOW)
expect(view.summary.title == "Total reading time" and view.chart.title == "Yearly trend", "overall")
expect(#view.chart.bars == 8 and view.chart.bars[1].label == "2019" and view.chart.bars[8].label == "2026"
    and view.chart.bars[8].ratio == 1, "the last eight years")
expect(view.nav.label == "All reading records" and not view.nav.can_prev and not view.nav.can_next, "no navigation")
expect(view.rank.rows[1].title == "Untitled", "a book without a title")

-- WeRead: /readdata/detail as airead.lib.read_stats has it, periods in Beijing time.
local monday = 1796572800 -- 2026-12-07 00:00 Beijing time (16:00 UTC the day before)
local raw = { baseTime = monday, totalReadTime = 5640, readDays = 4, dayAverageReadTime = 805, compare = 0.12,
    readTimes = { [tostring(monday)] = 1800, [tostring(monday + 86400)] = 2700, [tostring(monday + 3 * 86400)] = 900,
        [tostring(monday + 4 * 86400)] = 240 },
    readLongest = { { book = { title = "山谷来信", author = "合成作者" }, readTime = 3000 } } }
local data = ReadStats.normalize(raw, "weekly")
data.base_time, data.allow_prev, data.allow_next = monday, true, false
data.prev_base_time, data.next_base_time = monday - 7 * 86400, monday + 7 * 86400
local now_cst = monday + 2 * 86400 + 12 * 3600 -- Wednesday noon
local period = Model.from_weread(data, now_cst)
expect(period.source == "weread" and period.mode == "weekly" and period.is_current, "a WeRead week")
expect(#period.buckets == 7 and joined(period.buckets, "seconds") == "1800,2700,0,900,240,0,0",
    "every day of the week " .. joined(period.buckets, "seconds"))
expect(period.buckets[1].wday == 1 and period.buckets[1].day == 7 and period.buckets[1].month == 12
    and period.buckets[4].future and not period.buckets[3].future, "Beijing dates, days ahead")
expect(period.total_seconds == 5640 and period.read_days == 4 and period.day_average_seconds == 805, "totals")
expect(period.from.day == 7 and period.to.day == 13 and period.rank[1].title == "山谷来信", "dates and ranking")
view = Model.build(period, tr, now_cst)
expect(view.summary.metrics[3].label == "From last period" and view.summary.metrics[3].value == "↑12%", "compare up")
period.compare = -0.05
expect(Model.build(period, tr, now_cst).summary.metrics[3].value == "↓5%", "compare down")
period.compare = 0
expect(Model.build(period, tr, now_cst).summary.metrics[3].value == "No change", "no change")
period.compare = nil
expect(#Model.build(period, tr, now_cst).summary.metrics == 2, "no comparison: two numbers")

-- A WeRead year, with its reading preferences under the ranking.
local jan = os.time{ year = 2026, month = 1, day = 1 } -- any time in 2026
raw = { baseTime = 1767196800, totalReadTime = 36000, readDays = 30, dayAverageReadTime = 100,
    readTimes = { ["1767196800"] = 3600, ["1772294400"] = 7200 }, preferTimeWord = "晚上",
    preferCategory = { { categoryTitle = "文学", readingTime = 5000, readingCount = 2 } } }
data = ReadStats.normalize(raw, "annually")
data.base_time, data.allow_prev, data.allow_next = 1767196800, true, false
period = Model.from_weread(data, jan + 40 * 86400)
expect(#period.buckets == 12 and period.buckets[1].seconds == 3600 and period.buckets[3].seconds == 7200
    and period.buckets[12].future, "per month in Beijing time " .. joined(period.buckets, "seconds"))
view = Model.build(period, tr, jan + 40 * 86400)
expect(view.rank.extra == "Usually reads: 晚上 · Favorite: 文学", "preferences: " .. tostring(view.rank.extra))

-- WeRead overall: one bar per year from the first one read to this year.
raw = { baseTime = 0, totalReadTime = 360000, readDays = 120, dayAverageReadTime = 3000,
    readTimes = { ["1704038400"] = 7200, ["1767196800"] = 3600 } }
data = ReadStats.normalize(raw, "overall")
data.base_time, data.allow_prev, data.allow_next = 0, false, false
period = Model.from_weread(data, jan + 40 * 86400)
expect(joined(period.buckets, "year") == "2024,2025,2026" and joined(period.buckets, "seconds") == "7200,0,3600",
    "years " .. joined(period.buckets, "year"))

print(("reading_chart_model_spec: %d checks"):format(checks))
