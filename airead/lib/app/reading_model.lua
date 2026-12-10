--[[--
Pure helpers for the App-style reader chrome: book-level progress across chapter
files, remaining-time estimate, auto page-turn interval steps and bounded steppers.
]]

local ReadingModel = {}

local DEFAULT_INTERVAL = 30
local MIN_INTERVAL, MAX_INTERVAL, INTERVAL_STEP = 5, 300, 5

--- Book progress in percent (0..100).
-- ctx = { page, page_count, chapter_index, chapter_count, full_book, range_first, range_count }
-- A single downloaded chapter maps its pages into that chapter's share of the book.
function ReadingModel.book_percent(ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local page, count = tonumber(ctx.page), tonumber(ctx.page_count)
    if not page or not count or count <= 0 then return 0 end
    local fraction = math.max(0, math.min(1, page / count))
    local index, chapters = tonumber(ctx.chapter_index), tonumber(ctx.chapter_count)
    local range_first, range_count = tonumber(ctx.range_first), tonumber(ctx.range_count)
    if range_first and range_count and chapters and chapters > 0 then
        -- A 章节版 file: chapters range_first.. of the book, the pages spread over them.
        local within = count > 1 and (page - 1) / (count - 1) or 1
        if page <= 1 then within = 0 end
        return math.max(0, math.min(100, ((range_first - 1) + within * range_count) / chapters * 100))
    end
    if ctx.full_book or not index or not chapters or chapters <= 0 then
        return fraction * 100
    end
    -- Within a chapter the first page counts as the chapter start, the last as its end.
    local within = count > 1 and (page - 1) / (count - 1) or 1
    if page <= 1 then within = 0 end
    return math.max(0, math.min(100, ((index - 1) + within) / chapters * 100))
end

function ReadingModel.percent_text(percent)
    return tostring(math.floor(tonumber(percent) or 0)) .. "%"
end

-- A real, finite number (NaN compares false with everything: it passed the checks below).
local function finite(value)
    return value ~= nil and value == value and value ~= math.huge and value ~= -math.huge
end

--- Whole minutes left (rounded up), or nil when the speed or the remaining pages are unknown
--- (also NaN or infinite: a book with no reading time yet averages 0/0 seconds a page).
function ReadingModel.eta_minutes(pages_left, seconds_per_page)
    pages_left, seconds_per_page = tonumber(pages_left), tonumber(seconds_per_page)
    if not finite(pages_left) or pages_left <= 0 or not finite(seconds_per_page) or seconds_per_page <= 0 then
        return nil
    end
    return math.max(1, math.ceil(pages_left * seconds_per_page / 60))
end

--- Auto page-turn interval after one "−" (direction -1) or "+" (direction 1) press.
function ReadingModel.next_interval(current, direction)
    local value = tonumber(current) or DEFAULT_INTERVAL
    value = value + (direction >= 0 and INTERVAL_STEP or -INTERVAL_STEP)
    return math.max(MIN_INTERVAL, math.min(MAX_INTERVAL, value))
end

--- value + delta clamped to [min, max].
function ReadingModel.step(value, delta, min, max)
    return math.max(min, math.min(max, (tonumber(value) or min) + delta))
end

return ReadingModel
