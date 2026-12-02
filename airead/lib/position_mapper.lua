local PositionMapper = {}

local function clamp(value, minimum, maximum)
    value = tonumber(value) or minimum
    if value < minimum then return minimum end
    if value > maximum then return maximum end
    return value
end

local function chapter_uid(chapter)
    return chapter and (chapter.chapterUid or chapter.chapterId or chapter.chapter_uid)
end

local function chapter_idx(chapter)
    return tonumber(chapter and (
        chapter.chapterIdx or chapter.chapterIndex or chapter.chapter_idx
    )) or 0
end

local function chapter_words(chapter)
    return math.max(0, tonumber(chapter and (
        chapter.wordCount or chapter.word_count or chapter.words
    )) or 0)
end

local function catalog(chapters)
    local result = {
        chapters = {},
        total_words = 0,
        by_uid = {},
    }
    for index, chapter in ipairs(type(chapters) == "table" and chapters or {}) do
        local words = chapter_words(chapter)
        local item = {
            source = chapter,
            index = index,
            uid = chapter_uid(chapter),
            chapter_idx = chapter_idx(chapter),
            words = words,
            before = result.total_words,
        }
        item.after = item.before + words
        result.chapters[#result.chapters + 1] = item
        result.total_words = item.after
        if item.uid ~= nil then
            result.by_uid[tostring(item.uid)] = item
        end
    end
    return result
end

local function find_progress_node(value, book_id, depth)
    if type(value) ~= "table" or (depth or 0) > 7 then
        return nil
    end
    local has_progress = value.progress ~= nil
        or value.readingProgress ~= nil
        or value.bookProgress ~= nil
    local value_book_id = value.bookId or value.book_id
    if has_progress and (value_book_id == nil
        or tostring(value_book_id) == tostring(book_id or "")) then
        return value
    end
    for _key, child in pairs(value) do
        if type(child) == "table" then
            local found = find_progress_node(child, book_id, (depth or 0) + 1)
            if found then return found end
        end
    end
    return nil
end

local function raw_field(value, ...)
    for index = 1, select("#", ...) do
        local key = select(index, ...)
        if value[key] ~= nil then return value[key] end
    end
    return nil
end

function PositionMapper.catalog(chapters)
    return catalog(chapters)
end

-- The open file's chapters when it holds some of the book's, in order (a 章节版 file; uids in
-- `document`): { items, total (words), before = { [uid] = words before it in the file } }.
local function part_of(map, document)
    if type(document) ~= "table" or #document == 0 or #document >= #map.chapters then return nil end
    local part = { items = {}, total = 0, before = {} }
    for _i, uid in ipairs(document) do
        local item = map.by_uid[tostring(uid)]
        if not item then return nil end
        part.before[tostring(uid)] = part.total
        part.items[#part.items + 1] = item
        part.total = part.total + item.words
    end
    return part
end

function PositionMapper.normalize_remote(value, book_id, source, _chapters)
    local node = find_progress_node(value, book_id)
    if not node then return nil, "progress_not_found" end
    local percent = tonumber(raw_field(
        node, "progress", "readingProgress", "bookProgress"
    ))
    if not percent then return nil, "progress_invalid" end

    local raw_offset = raw_field(
        node, "chapterOffset", "chapterPos", "offset", "chapter_offset"
    )
    local remote = {
        book_id = raw_field(node, "bookId", "book_id") or book_id,
        percent = clamp(percent, 0, 100),
        raw_percent = percent,
        chapter_uid = raw_field(
            node, "chapterUid", "chapterId", "chapter_uid"
        ),
        chapter_idx = tonumber(raw_field(
            node, "chapterIdx", "chapterIndex", "chapter_idx"
        )) or 0,
        chapter_offset = math.max(0, tonumber(raw_offset) or 0),
        has_chapter_offset = raw_offset ~= nil
            and tonumber(raw_offset) ~= nil,
        updated_at = tonumber(raw_field(
            node, "updateTime", "updatedAt", "update_time"
        )) or 0,
        summary = raw_field(node, "summary", "chapterTitle") or "",
        source = source or "unknown",
        -- chapterOffset counts UTF-16 units of the chapter's source XHTML (see
        -- airead.lib.source_position), not words, so the stored percent is kept as is.
        position_basis = "cloud_percent",
    }
    return remote
end

--- A reading position at `within` (0..1, the share of the chapter's text before it) of a
-- chapter, with its chapterOffset: book progress as the Web Reader computes it, floor(100 *
-- (words before the chapter + round(chapter words * within)) / total words).
-- options: catalog, summary, precise, is_full_book.
function PositionMapper.position_at(chapters, uid, within, chapter_offset, options)
    options = options or {}
    local map = options.catalog or catalog(chapters)
    if map.total_words <= 0 then return nil, "catalog_empty" end
    local item = uid ~= nil and map.by_uid[tostring(uid)] or nil
    if not item then return nil, "chapter_not_found" end
    within = clamp(within, 0, 1)
    local read = item.before + math.floor(item.words * within + 0.5)
    return {
        percent = clamp(math.floor(100 * read / map.total_words), 0, 100),
        fraction = clamp(read / map.total_words, 0, 1),
        chapter_uid = item.uid,
        chapter_idx = item.chapter_idx,
        chapter_offset = math.max(0, math.floor(tonumber(chapter_offset) or 0)),
        chapter_fraction = within,
        summary = tostring(options.summary or ""),
        safe = true,
        precise = options.precise == true,
        is_full_book = options.is_full_book == true,
    }
end

function PositionMapper.choose_remote(web, gateway, threshold)
    threshold = math.max(0, tonumber(threshold) or 2)
    if not web then return gateway end
    if not gateway then return web end

    local percent_gap = math.abs(
        (tonumber(web.percent) or 0) - (tonumber(gateway.percent) or 0)
    )
    local chapter_differs = web.chapter_uid ~= nil
        and gateway.chapter_uid ~= nil
        and tostring(web.chapter_uid) ~= tostring(gateway.chapter_uid)
    local conflict = percent_gap > threshold
        or (chapter_differs and percent_gap > 0.5)
    local selected
    if (tonumber(gateway.updated_at) or 0) > (tonumber(web.updated_at) or 0) then
        selected = gateway
    else
        selected = web
    end
    local result = {}
    for key, item in pairs(selected) do result[key] = item end
    result.conflict = conflict
    result.sources = { web = web, gateway = gateway }
    return result
end

function PositionMapper.local_to_remote(chapters, fraction, options)
    options = options or {}
    local map = options.catalog or catalog(chapters)
    if map.total_words <= 0 then return nil, "catalog_empty" end
    fraction = clamp(fraction, 0, 1)

    local selected
    local offset
    local overall_fraction
    local part = options.is_full_book and part_of(map, options.document_chapters)
    if part then
        -- A file with some of the chapters: the fraction is of its own text.
        local target, before = fraction * part.total, 0
        selected = part.items[1]
        for index, item in ipairs(part.items) do
            selected = item
            if target < before + item.words or index == #part.items then break end
            before = before + item.words
        end
        offset = clamp(math.floor(target - before), 0, selected.words)
        overall_fraction = (selected.before + offset) / map.total_words
    elseif options.is_full_book then
        local target = fraction * map.total_words
        -- Cumulative word counts are nondecreasing. The first end strictly
        -- after the target also skips empty chapters at a boundary.
        local low, high = 1, #map.chapters
        while low <= high do
            local middle = math.floor((low + high) / 2)
            if target < map.chapters[middle].after then high = middle - 1
            else low = middle + 1 end
        end
        selected = map.chapters[low]
        if not selected then
            for index = #map.chapters, 1, -1 do
                if map.chapters[index].words > 0 then
                    selected = map.chapters[index]
                    break
                end
            end
        end
        if not selected then return nil, "catalog_empty" end
        offset = clamp(math.floor(target - selected.before), 0, selected.words)
        overall_fraction = fraction
    else
        local uid = options.current_chapter_uid
        selected = uid ~= nil and map.by_uid[tostring(uid)] or nil
        if not selected or selected.words <= 0 then
            return nil, "current_chapter_not_found"
        end
        offset = clamp(math.floor(fraction * selected.words), 0, selected.words)
        overall_fraction = (selected.before + offset) / map.total_words
    end

    return {
        percent = math.floor(clamp(overall_fraction, 0, 1) * 100),
        fraction = clamp(overall_fraction, 0, 1),
        chapter_uid = selected.uid,
        chapter_idx = selected.chapter_idx,
        chapter_offset = math.floor(offset),
        chapter_fraction = selected.words > 0 and offset / selected.words or 0,
        summary = tostring(options.summary or ""),
        safe = true,
        is_full_book = options.is_full_book == true,
    }
end

--- Where a cloud position is in a local file. options.within is the share of the chapter's
-- text before the position, found in the chapter source; without the source it is estimated
-- from the cloud percent (its lower bound, so the reader lands at or before the position).
-- fraction: of the book for full-book files, of the chapter for single-chapter files, of the
-- file for a file with some of the chapters (options.document_chapters, their uids in order).
function PositionMapper.remote_to_local(chapters, remote, options)
    options = options or {}
    if type(remote) ~= "table" then return nil, "remote_invalid" end
    local map = catalog(chapters)
    local target = remote.chapter_uid ~= nil
        and map.by_uid[tostring(remote.chapter_uid)] or nil
    local raw_percent = clamp(remote.percent, 0, 100) / 100
    local overall_fraction = raw_percent
    local within = tonumber(options.within)
    if target and within == nil then
        within = target.words > 0
            and (raw_percent * map.total_words - target.before) / target.words or 0
    end
    within = within and clamp(within, 0, 1)
    if target and map.total_words > 0 then
        overall_fraction = (target.before + target.words * within) / map.total_words
    end

    local part = options.is_full_book and part_of(map, options.document_chapters)
    if part then
        -- A file with some of the chapters: the place in it, or the chapter to open.
        if not target then return nil, "remote_chapter_not_found" end
        local before = part.before[tostring(target.uid)]
        if before == nil then
            return {
                fraction = within,
                overall_fraction = clamp(overall_fraction, 0, 1),
                within = within,
                chapter = target.source,
                same_chapter = false,
                requires_chapter_open = true,
            }
        end
        return {
            fraction = part.total > 0 and clamp((before + target.words * within) / part.total, 0, 1) or 0,
            overall_fraction = clamp(overall_fraction, 0, 1),
            within = within,
            chapter = target.source,
            same_chapter = false,
            requires_chapter_open = false,
        }
    end
    if options.is_full_book then
        return {
            fraction = clamp(overall_fraction, 0, 1),
            overall_fraction = clamp(overall_fraction, 0, 1),
            within = within,
            chapter = target and target.source or nil,
            requires_chapter_open = false,
        }
    end

    local current_uid = options.current_chapter_uid
    local same_chapter = target and current_uid ~= nil
        and tostring(target.uid) == tostring(current_uid)
    if not target then
        return nil, "remote_chapter_not_found"
    end
    return {
        fraction = within,
        overall_fraction = clamp(overall_fraction, 0, 1),
        within = within,
        chapter = target.source,
        same_chapter = same_chapter,
        requires_chapter_open = not same_chapter,
    }
end

function PositionMapper.compare(local_position, remote, threshold)
    if type(local_position) ~= "table" or type(remote) ~= "table" then
        return "unknown", 0
    end
    threshold = math.max(0, tonumber(threshold) or 2)
    local delta = (tonumber(remote.percent) or 0)
        - (tonumber(local_position.percent) or 0)
    if local_position.chapter_uid ~= nil and remote.chapter_uid ~= nil
        and tostring(local_position.chapter_uid)
            ~= tostring(remote.chapter_uid)
        and math.abs(delta) <= threshold then
        return "different", delta
    end
    if math.abs(delta) <= threshold then return "same", delta end
    return delta > 0 and "remote_ahead" or "local_ahead", delta
end

-- Within this many UTF-16 units of chapterOffset two positions are on the same line (觅阅 uses
-- the same for WeRead's co).
local SAME_PLACE_UNITS = 16
-- Positions without their chapter (a cloud answer with the percent only) compare as before.
local SAME_PLACE_PERCENT_WITHOUT_CHAPTER = 2

-- WeRead's chapterOffset of a position when it has one: a precise position of this device (its
-- text located in the chapter source) or a cloud answer that carried it. An estimate counts
-- words into the chapter instead, and records of older versions mark neither.
local function exact_offset(position)
    if position.precise == true or position.has_chapter_offset == true then
        return tonumber(position.chapter_offset)
    end
end

--- Whether two positions are the same place, as 觅阅 decides: the same chapter and, when both
--- carry WeRead's chapterOffset, within a line of each other. The percent does not decide: a
--- long book's chapter is far less than a percent, and the cloud keeps its highest percent even
--- when the reader went back. Without an offset on both sides the same chapter is the same place.
function PositionMapper.same_place(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    if a.chapter_uid == nil or b.chapter_uid == nil then
        return math.abs((tonumber(a.percent) or 0) - (tonumber(b.percent) or 0))
            <= SAME_PLACE_PERCENT_WITHOUT_CHAPTER
    end
    if tostring(a.chapter_uid) ~= tostring(b.chapter_uid) then return false end
    local offset_a, offset_b = exact_offset(a), exact_offset(b)
    if offset_a and offset_b then return math.abs(offset_a - offset_b) <= SAME_PLACE_UNITS end
    return true
end

function PositionMapper.same_position(left, right, tolerance)
    if type(left) ~= "table" or type(right) ~= "table" then return false end
    tolerance = math.max(0, tonumber(tolerance) or 0.5)
    return math.abs((tonumber(left.percent) or 0) - (tonumber(right.percent) or 0))
            <= tolerance
        and tostring(left.chapter_uid or "") == tostring(right.chapter_uid or "")
        and math.abs((tonumber(left.chapter_offset) or 0)
            - (tonumber(right.chapter_offset) or 0)) <= 1
end

return PositionMapper
