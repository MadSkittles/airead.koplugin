--[[--
Counts for 同步阅读数据 (pure): the queued writes plus offline reading time waiting to be
reported, which the closed-source page lists as one more item (「阅读时长：36 秒」), and books
whose reading progress is waiting to be sent (「阅读进度：1 本」).
]]

local M = {}

local function template(text, ...)
    local values = { ... }
    return (text:gsub("%%(%d)", function(n) return tostring(values[tonumber(n)]) end))
end

--- "36 秒", "10 分钟", "1 小时 5 分钟" (tr translates the English keys).
function M.duration(seconds, tr)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    if seconds < 60 then return template(tr("%1 seconds"), seconds) end
    local minutes = math.floor(seconds / 60)
    if minutes < 60 then return template(tr("%1 min"), minutes) end
    return template(tr("%1 h %2 min"), math.floor(minutes / 60), minutes % 60)
end

--- A copy of the pending-writes summary with reading_seconds, counted as one item.
function M.with_reading_time(summary, reading_seconds)
    local result = {}
    for key, value in pairs(type(summary) == "table" and summary or {}) do result[key] = value end
    result.total = tonumber(result.total) or 0
    result.reading_seconds = math.max(0, math.floor(tonumber(reading_seconds) or 0))
    if result.reading_seconds > 0 then result.total = result.total + 1 end
    return result
end

--- A copy of `summary` with progress_books, one item per book.
function M.with_progress(summary, books)
    local result = {}
    for key, value in pairs(type(summary) == "table" and summary or {}) do result[key] = value end
    result.progress_books = math.max(0, math.floor(tonumber(books) or 0))
    result.total = (tonumber(result.total) or 0) + result.progress_books
    return result
end

return M
