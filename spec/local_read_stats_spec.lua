-- Reading time on this device, from KOReader's reading statistics (the statistics plugin's
-- statistics.sqlite3), for the App's 阅读统计 page: periods in local time with weeks from
-- Monday, totals, reading days, pages, the bars per day / month / year, the book ranking (the
-- files of one book merged by title), the day average and the period navigation.
-- Real SQLite (the plugin's schema) in a temporary file.
package.path = "./?.lua;" .. package.path
require("jit").off()
local ffi = require("ffi")
ffi.cdef[[
typedef struct sqlite3 sqlite3; typedef struct sqlite3_stmt sqlite3_stmt;
int sqlite3_open(const char*, sqlite3**); int sqlite3_close(sqlite3*);
int sqlite3_exec(sqlite3*,const char*,void*,void*,char**);
const char *sqlite3_errmsg(sqlite3*);
int sqlite3_prepare_v2(sqlite3*,const char*,int,sqlite3_stmt**,const char**);
int sqlite3_bind_int64(sqlite3_stmt*,int,long long);
int sqlite3_bind_text(sqlite3_stmt*,int,const char*,int,void*);
int sqlite3_step(sqlite3_stmt*); int sqlite3_finalize(sqlite3_stmt*);
int sqlite3_column_count(sqlite3_stmt*); int sqlite3_column_type(sqlite3_stmt*,int);
long long sqlite3_column_int64(sqlite3_stmt*,int);
const unsigned char *sqlite3_column_text(sqlite3_stmt*,int);
]]
local loaded, sqlite = pcall(ffi.load, "sqlite3")
if not loaded then sqlite = ffi.load("libsqlite3.so.0") end

local LocalReadStats = require("airead.lib.local_read_stats")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- The db interface local_read_stats takes: rows(sql, ...) -> array of rows (integers as numbers).
local function connect(path)
    local handle = ffi.new("sqlite3 *[1]")
    assert(sqlite.sqlite3_open(path, handle) == 0)
    local db = { ptr = handle[0] }
    local function check(rc)
        if rc ~= 0 and rc ~= 100 and rc ~= 101 then error(ffi.string(sqlite.sqlite3_errmsg(db.ptr))) end
        return rc
    end
    function db:exec(query) check(sqlite.sqlite3_exec(self.ptr, query, nil, nil, nil)) end
    function db:rows(query, ...)
        local statement = ffi.new("sqlite3_stmt *[1]")
        check(sqlite.sqlite3_prepare_v2(self.ptr, query, -1, statement, nil))
        local stmt = statement[0]
        for index, value in ipairs({ ... }) do
            if type(value) == "number" then
                check(sqlite.sqlite3_bind_int64(stmt, index, value))
            else
                check(sqlite.sqlite3_bind_text(stmt, index, tostring(value), -1, ffi.cast("void*", -1)))
            end
        end
        local result = {}
        while check(sqlite.sqlite3_step(stmt)) == 100 do
            local row = {}
            for column = 0, sqlite.sqlite3_column_count(stmt) - 1 do
                local kind = sqlite.sqlite3_column_type(stmt, column)
                if kind == 1 then
                    row[column + 1] = tonumber(sqlite.sqlite3_column_int64(stmt, column))
                elseif kind ~= 5 then
                    row[column + 1] = ffi.string(sqlite.sqlite3_column_text(stmt, column))
                end
            end
            result[#result + 1] = row
        end
        sqlite.sqlite3_finalize(stmt)
        return result
    end
    function db:close() sqlite.sqlite3_close(self.ptr) end
    return db
end

local SCHEMA = [[
CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer,
    last_open integer, highlights integer, pages integer, series text, language text, md5 text,
    total_read_time integer, total_read_pages integer);
CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0,
    start_time integer NOT NULL DEFAULT 0, duration integer NOT NULL DEFAULT 0,
    total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time));
CREATE INDEX page_stat_data_start_time ON page_stat_data(start_time);
]]

-- Local wall-clock time.
local function at(year, month, day, hour, min)
    return os.time{ year = year, month = month, day = day, hour = hour or 12, min = min or 0, sec = 0 }
end

local path = os.tmpname()
os.remove(path)
local db = connect(path)
db:exec(SCHEMA)
-- 山谷来信 has two files (完整版 and 章节版: two KOReader books with one title).
db:exec([[INSERT INTO book (id, title, authors) VALUES (1, '山谷来信', '合成作者'), (2, '山谷来信', '合成作者'),
    (3, '夜航随笔', '合成作者'), (4, '', '')]])
local function read(book, page, start, seconds)
    db:exec(("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (%d, %d, %d, %d, 100)")
        :format(book, page, start, seconds))
end
-- Now: Wednesday 2026-12-09 20:00 (local). This week: Monday 12-07 .. Sunday 12-13.
local NOW = at(2026, 12, 9, 20)
read(1, 1, at(2026, 12, 7, 10, 0), 600)
read(1, 2, at(2026, 12, 7, 10, 10), 600)
read(2, 5, at(2026, 12, 8, 21, 0), 1800)
read(3, 1, at(2026, 12, 8, 22, 0), 300)
read(3, 2, at(2026, 12, 9, 8, 0), 2400)
read(3, 3, at(2026, 12, 9, 8, 40), 0) -- a page turned at once: no time, no page read
-- Last week: Sunday 12-06 23:30.
read(1, 3, at(2026, 12, 6, 23, 30), 600)
-- Earlier this year, and two years ago.
read(3, 9, at(2026, 3, 15, 9), 300)
read(1, 7, at(2024, 6, 1, 9), 1200)
read(4, 1, at(2024, 6, 2, 9), 60) -- a book without a title

local function seconds_of(buckets)
    local list = {}
    for index, bucket in ipairs(buckets) do list[index] = tostring(bucket.seconds) end
    return table.concat(list, ",")
end

-- This week.
local week = LocalReadStats.fetch(db, "weekly", nil, NOW)
expect(week.source == "local" and week.mode == "weekly", "a local weekly period")
expect(week.base_time == at(2026, 12, 7, 0), "the week starts on Monday at midnight")
expect(week.is_current and not week.allow_next and week.allow_prev, "the current week: back only")
expect(week.prev_base_time == at(2026, 11, 30, 0) and week.next_base_time == at(2026, 12, 14, 0), "neighbour weeks")
expect(week.total_seconds == 5700, "total " .. tostring(week.total_seconds))
expect(week.read_days == 3, "reading days " .. tostring(week.read_days))
expect(week.pages == 5, "pages read " .. tostring(week.pages))
expect(week.day_average_seconds == 1900, "a day on average, Monday to today " .. tostring(week.day_average_seconds))
expect(#week.buckets == 7 and seconds_of(week.buckets) == "1200,2100,2400,0,0,0,0", "per day " .. seconds_of(week.buckets))
expect(not week.buckets[3].future and week.buckets[4].future and week.buckets[7].future, "the days after today are ahead")
expect(week.buckets[1].wday == 1 and week.buckets[7].wday == 7 and week.buckets[1].day == 7
    and week.buckets[1].month == 12 and week.buckets[1].year == 2026, "date parts of the days")
expect(#week.rank == 2 and week.rank[1].title == "山谷来信" and week.rank[1].seconds == 3000
    and week.rank[2].title == "夜航随笔" and week.rank[2].seconds == 2700, "the files of one book count as one")
expect(week.from.month == 12 and week.from.day == 7 and week.to.month == 12 and week.to.day == 13, "the week's dates")

-- Last week: a past week, the late-Sunday reading on its Sunday.
local last = LocalReadStats.fetch(db, "weekly", week.prev_base_time, NOW)
expect(not last.is_current and last.allow_next and last.next_base_time == week.base_time, "a past week: forward too")
expect(last.total_seconds == 600 and last.buckets[7].seconds == 600 and not last.buckets[7].future, "Sunday 23:30")
expect(last.day_average_seconds == math.floor(600 / 7), "a past week averages over its 7 days")

-- This month: every day, the days after today ahead.
local month = LocalReadStats.fetch(db, "monthly", nil, NOW)
expect(month.base_time == at(2026, 12, 1, 0) and #month.buckets == 31, "December, 31 days")
expect(month.total_seconds == 6300 and month.read_days == 4, "month total and days")
expect(month.buckets[6].seconds == 600 and month.buckets[9].seconds == 2400 and month.buckets[10].future
    and not month.buckets[9].future, "per day, ahead after today")
expect(month.buckets[1].wday == 2, "1 December 2026 is a Tuesday")
expect(month.day_average_seconds == 700, "averaged over the 9 days so far")
expect(month.prev_base_time == at(2026, 11, 1, 0), "November before")

-- This year: per month.
local year = LocalReadStats.fetch(db, "annually", nil, NOW)
expect(year.base_time == at(2026, 1, 1, 0) and #year.buckets == 12, "twelve months")
expect(year.total_seconds == 6600 and year.buckets[3].seconds == 300 and year.buckets[12].seconds == 6300,
    "per month " .. seconds_of(year.buckets))
expect(not year.buckets[12].future and year.buckets[12].month == 12, "December is under way")
expect(year.rank[1].title == "山谷来信", "the year's ranking")

-- Everything: per year since the first record, no navigation.
local all = LocalReadStats.fetch(db, "overall", nil, NOW)
expect(all.base_time == 0 and not all.allow_prev and not all.allow_next and all.is_current, "overall")
expect(all.total_seconds == 7860, "overall total " .. tostring(all.total_seconds))
expect(#all.buckets == 3 and seconds_of(all.buckets) == "1260,0,6600" and all.buckets[1].year == 2024,
    "per year " .. seconds_of(all.buckets))
local elapsed = math.floor((at(2026, 12, 9, 0) - at(2024, 6, 1, 0)) / 86400 + 0.5) + 1
expect(all.day_average_seconds == math.floor(7860 / elapsed), "averaged since the first day read")
local untitled = false
for _i, item in ipairs(all.rank) do untitled = untitled or item.title == "" end
expect(untitled, "a book without a title keeps an empty title (the page names it)")

-- A week across the new year: its days keep their own month and year.
local new_year = LocalReadStats.fetch(db, "weekly", at(2026, 1, 1), NOW)
expect(new_year.base_time == at(2025, 12, 29, 0) and new_year.buckets[4].year == 2026
    and new_year.buckets[4].month == 1 and new_year.buckets[4].day == 1, "29 December 2025 .. 4 January 2026")
expect(LocalReadStats.fetch(db, "monthly", at(2026, 1, 15), NOW).prev_base_time == at(2025, 12, 1, 0),
    "the month before January")

-- No reading recorded: nothing, without errors.
db:exec("DELETE FROM page_stat_data")
local empty = LocalReadStats.fetch(db, "overall", nil, NOW)
expect(empty.total_seconds == 0 and #empty.buckets == 0 and #empty.rank == 0 and empty.read_days == 0, "empty")
local empty_week = LocalReadStats.fetch(db, "weekly", nil, NOW)
expect(empty_week.total_seconds == 0 and #empty_week.buckets == 7 and empty_week.day_average_seconds == 0,
    "an empty week still has its seven days")
db:close()
os.remove(path)

-- KOReader's statistics plugin never ran here: no database to open.
local missing, why = LocalReadStats.open(path)
expect(missing == nil and why == "no_statistics", "no statistics file: " .. tostring(why))

print(("local_read_stats_spec: %d checks"):format(checks))
