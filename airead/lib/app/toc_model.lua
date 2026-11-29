--[[--
Pure model for the reader's 目录 page (no KOReader dependencies).

Entries come from the WeRead chapter list (books read one chapter file at a time) or
from KOReader's TOC (full-book EPUBs):
  { title, level, current, chapter = <WeRead chapter> }        -- from_chapters
  { title, level, current, page, xpointer }                    -- from_toc
rows() turns them into the visible list: subtrees of collapsed entries are hidden, and a
search keyword (plain, case-insensitive) filters titles over all entries instead.
]]

local TocModel = {}

local function level_of(value)
    return math.max(0, math.floor(tonumber(value) or 1))
end

local function trim(text)
    return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Entries for a WeRead chapter list; `current_index` is the open chapter.
function TocModel.from_chapters(chapters, current_index)
    local entries = {}
    for index, chapter in ipairs(type(chapters) == "table" and chapters or {}) do
        entries[#entries + 1] = {
            title = trim(chapter.title),
            level = level_of(chapter.level),
            current = index == current_index,
            chapter = chapter,
        }
    end
    return entries
end

--- Entries for KOReader's TOC; the current one is the last entry at or before the page.
function TocModel.from_toc(toc, current_page)
    local entries, current = {}, nil
    current_page = tonumber(current_page)
    for index, item in ipairs(type(toc) == "table" and toc or {}) do
        local page = tonumber(item.page)
        entries[index] = { title = trim(item.title), level = level_of(item.depth), page = page,
            xpointer = item.xpointer }
        if current_page and page and page <= current_page then current = index end
    end
    if current then entries[current].current = true end
    return entries
end

--- Visible rows { index, entry, depth, has_children, expanded }.
-- opts: { collapsed = { [entry index] = true }, keyword = string|nil }
function TocModel.rows(entries, opts)
    opts = opts or {}
    local base = math.huge
    for _i, entry in ipairs(entries) do base = math.min(base, entry.level) end
    local keyword = type(opts.keyword) == "string" and opts.keyword ~= "" and opts.keyword:lower() or nil
    local collapsed = opts.collapsed or {}
    local rows, hidden_below = {}, nil
    for index, entry in ipairs(entries) do
        if keyword then
            if entry.title:lower():find(keyword, 1, true) then
                rows[#rows + 1] = { index = index, entry = entry, depth = entry.level - base }
            end
        elseif not (hidden_below and entry.level > hidden_below) then
            hidden_below = nil
            local next_entry = entries[index + 1]
            local has_children = next_entry ~= nil and next_entry.level > entry.level
            local expanded = has_children and not collapsed[index]
            rows[#rows + 1] = { index = index, entry = entry, depth = entry.level - base,
                has_children = has_children, expanded = expanded }
            if has_children and not expanded then hidden_below = entry.level end
        end
    end
    return rows
end

--- 1-based page (of `per_page` rows) that shows the current entry; 1 when not visible.
function TocModel.current_page(rows, per_page)
    per_page = math.max(1, math.floor(tonumber(per_page) or 1))
    for position, row in ipairs(rows) do
        if row.entry.current then return math.floor((position - 1) / per_page) + 1 end
    end
    return 1
end

return TocModel
