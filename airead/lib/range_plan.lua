--[[--
A book's 章节版 files (pure): each holds a run of consecutive chapters of the catalogue, so
reading goes on from chapter to chapter (and back) inside one file. 觅阅 MiuRead keeps one
such file per book ("章节版"); here a book may have several. A new run joins the runs it
overlaps, touches or nearly touches (gap_limit chapters between them), the chapters between
fetched too; one far from every run is left to the caller, who asks: merge, or a separate file.

A file holds at most MAX_WORDS words: KOReader lays out the whole file whenever it opens a
changed one, and a file that kept growing (a long serial read through) would end up too big for
an e-reader's memory. A run that does not fit goes on in the next file (the reader opens it at
the boundary). An existing file is never split: it grows while it fits, else its neighbours
start new files.

Book record (settings "books"):
  cached_ranges = { { path, name, uids = { "<chapterUid>", ... } }, ... }  (catalogue order)
  cached_chapters[uid] = path  for each chapter of a range (the file to open for it)
  annotation_documents[path] = { chapters = { { chapterUid, title, chapterIdx } }, clean = true }
]]

local RangePlan = {}

RangePlan.GAP_LIMIT = 10        -- chapters between: joined without asking (reading, the 目录)
RangePlan.MANUAL_GAP_LIMIT = 50 -- the same for a range chosen in 下载章节范围
-- The text of one file: about 3 MB of EPUB, which a Kindle PW3 opens without a long wait (300
-- chapters of a web novel). 150,000 made 200 chapters chosen in 下载章节范围 seven files.
RangePlan.MAX_WORDS = 1500000
-- A catalogue entry without a word count counts as this many words.
local DEFAULT_CHAPTER_WORDS = 4000

local function uid_of(chapter)
    return tostring(chapter and (chapter.chapterUid or chapter.chapterId) or "")
end

local function words_of(chapter)
    local words = tonumber(chapter and (chapter.wordCount or chapter.word_count))
    return words and math.max(0, words) or DEFAULT_CHAPTER_WORDS
end

local function index_of(chapters)
    local map = {}
    for index, chapter in ipairs(chapters or {}) do map[uid_of(chapter)] = index end
    return map
end

-- A record's name: kept with it, else read from its file name, the old "<书名> - range-2.epub" or
-- the new "<书名>【章节版】(2).epub" (airead.lib.content range_epub_path).
local function name_of(record)
    if type(record.name) == "string" and record.name ~= "" then return record.name end
    local path = tostring(record.path or "")
    local old = path:match(" %- (range[%-%d]*)%.epub$")
    if old then return old end
    local number = path:match("【章节版】%((%d+)%)%.epub$")
    return number and ("range-" .. number) or "range"
end

--- The book's ranges whose file is there: { path, name, uids, first, last, record }.
function RangePlan.ranges(book, chapters, exists)
    local positions = index_of(chapters)
    local list = {}
    for _i, record in ipairs(type(book) == "table" and type(book.cached_ranges) == "table" and book.cached_ranges or {}) do
        if type(record) == "table" and type(record.uids) == "table" and (not exists or exists(record.path)) then
            local first, last
            for _j, uid in ipairs(record.uids) do
                local index = positions[tostring(uid)]
                if index then
                    first = first and math.min(first, index) or index
                    last = last and math.max(last, index) or index
                end
            end
            if first then
                list[#list + 1] = { path = record.path, name = name_of(record), uids = record.uids,
                    first = first, last = last, record = record }
            end
        end
    end
    table.sort(list, function(a, b) return a.first < b.first end)
    return list
end

--- The range holding chapter `uid`, or nil.
function RangePlan.find(book, chapters, uid, exists)
    local index = index_of(chapters)[tostring(uid)]
    if not index then return nil end
    for _i, range in ipairs(RangePlan.ranges(book, chapters, exists)) do
        if index >= range.first and index <= range.last then return range end
    end
    return nil
end

--- The range whose file is `path`, or nil.
function RangePlan.for_path(book, chapters, path, exists)
    for _i, range in ipairs(RangePlan.ranges(book, chapters, exists)) do
        if range.path == path then return range end
    end
    return nil
end

-- Chapters between [first, last] and a range (0 when they overlap or touch).
local function gap_between(first, last, range)
    if first <= range.last + 1 and last >= range.first - 1 then return 0 end
    if first > range.last then return first - range.last - 1 end
    return range.first - last - 1
end

local function namer(ranges)
    local taken = {}
    for _i, range in ipairs(ranges) do taken[range.name] = true end
    return function()
        local name = "range"
        local number = 1
        while taken[name] do
            number = number + 1
            name = "range-" .. number
        end
        taken[name] = true
        return name
    end
end

-- The run joined with the ranges near it: first, last, the ranges, the widest gap filled; or
-- { far } when no range is near and options say neither merge nor separate.
local function span(ranges, first, last, options)
    local limit = tonumber(options.gap_limit) or RangePlan.GAP_LIMIT
    local absorbs, taken, gap = {}, {}, 0
    local changed = true
    while changed do
        changed = false
        for _i, range in ipairs(ranges) do
            local distance = gap_between(first, last, range)
            local near
            if options.separate then
                -- Its own file: only ranges holding some of its chapters are joined.
                near = first <= range.last and last >= range.first
            else
                near = distance <= limit
            end
            if not taken[range] and near then
                taken[range] = true
                absorbs[#absorbs + 1] = range
                gap = math.max(gap, distance)
                first, last = math.min(first, range.first), math.max(last, range.last)
                changed = true
            end
        end
    end
    if #absorbs == 0 and #ranges > 0 and not options.separate then
        local nearest, nearest_gap
        for _i, range in ipairs(ranges) do
            local distance = gap_between(first, last, range)
            if not nearest_gap or distance < nearest_gap then nearest, nearest_gap = range, distance end
        end
        if not options.merge_far then return { far = { gap = nearest_gap, range = nearest } } end
        return span(ranges, first, last, setmetatable({ merge_far = false, gap_limit = nearest_gap },
            { __index = options }))
    end
    return { first = first, last = last, absorbs = absorbs, gap = gap }
end

--- What fetching chapters first..last (catalogue indices) makes of the book's ranges.
-- options: exists(path); rendered(chapter, index) (already in the range workspace; without it
-- the chapters of the joined ranges count as rendered); gap_limit (GAP_LIMIT); merge_far;
-- separate; max_words (MAX_WORDS; false for no limit); prefer_path (the file open in the
-- reader: a file joining it keeps its place, so the reader takes up the new version).
-- Returns { first, last, gap, files, fetch }, or { far = { gap, range } } when the run is far
-- from every range and neither merge_far nor separate says what to do, or nil without a
-- catalogue. files: the files to write, in catalogue order: { first, last, name, own (the range
-- whose place it takes), absorbs (the ranges it replaces), chapters = { { chapter, index } },
-- prepended (chapters before its own range's) }. fetch: the chapters those files need that are
-- not rendered.
function RangePlan.plan(book, chapters, first, last, options)
    options = options or {}
    local count = #(chapters or {})
    if count == 0 then return nil end
    first = math.max(1, math.min(count, math.floor(tonumber(first) or 1)))
    last = math.max(1, math.min(count, math.floor(tonumber(last) or first)))
    if last < first then first, last = last, first end
    local ranges = RangePlan.ranges(book, chapters, options.exists)
    local joined = span(ranges, first, last, options)
    if joined.far then return joined end

    local cap = options.max_words
    if cap == nil then cap = RangePlan.MAX_WORDS end
    cap = tonumber(cap)
    local owner = {}
    for _i, range in ipairs(joined.absorbs) do
        for index = range.first, range.last do owner[index] = range end
    end
    -- Left to right: an existing range is whole; it joins the file before it when it fits,
    -- and so does each new chapter.
    local groups, current = {}, nil
    local function add(from, to, range)
        local words = 0
        for index = from, to do words = words + words_of(chapters[index]) end
        if current and (not cap or current.words + words <= cap) then
            current.last, current.words = to, current.words + words
            if range then current.absorbs[#current.absorbs + 1] = range end
        else
            if current then groups[#groups + 1] = current end
            current = { first = from, last = to, words = words, absorbs = { range } }
        end
    end
    local index = joined.first
    while index <= joined.last do
        local range = owner[index]
        if range then
            add(range.first, range.last, range)
            index = range.last + 1
        else
            add(index, index, nil)
            index = index + 1
        end
    end
    if current then groups[#groups + 1] = current end

    local next_name = namer(ranges)
    local files, fetch = {}, {}
    for _i, group in ipairs(groups) do
        local own = group.absorbs[1]
        for _j, range in ipairs(group.absorbs) do
            if options.prefer_path and range.path == options.prefer_path then own = range end
        end
        -- A range left as it is needs no new file.
        local unchanged = own and #group.absorbs == 1 and own.first == group.first and own.last == group.last
        if not unchanged then
            local file = {
                first = group.first, last = group.last, absorbs = group.absorbs, own = own,
                name = own and own.name or next_name(),
                prepended = own and own.first - group.first or 0,
                chapters = {},
            }
            for at = group.first, group.last do
                local entry = { chapter = chapters[at], index = at }
                file.chapters[#file.chapters + 1] = entry
                local rendered
                if options.rendered then rendered = options.rendered(entry.chapter, at) else rendered = owner[at] ~= nil end
                if not rendered then fetch[#fetch + 1] = entry end
            end
            files[#files + 1] = file
        end
    end
    return { first = joined.first, last = joined.last, gap = joined.gap, files = files, fetch = fetch }
end

--- The batch read ahead after `range`: the next `batch` chapters, joined to it while it has
--- room (plan()'s result; a range they reach joins too), or nil after the book's last chapter
--- or when the next chapter is in another range already (the reader opens that one at the
--- boundary).
function RangePlan.extension(book, chapters, range, batch, options)
    if not range or range.last >= #(chapters or {}) then return nil end
    options = options or {}
    if RangePlan.find(book, chapters, uid_of(chapters[range.last + 1]), options.exists) then return nil end
    local opts = setmetatable({ gap_limit = 0, separate = false, merge_far = false }, { __index = options })
    local last = math.min(#chapters, range.last + math.max(1, tonumber(batch) or 10))
    return RangePlan.plan(book, chapters, range.last + 1, last, opts)
end

--- Keep one written file of a plan (plan.files[k], at `path`) in the book record. Returns the
--- files it replaces (joined ranges' and covered chapter files), to delete once no reader has
--- them open.
function RangePlan.apply(book, file, path)
    book.cached_ranges = type(book.cached_ranges) == "table" and book.cached_ranges or {}
    book.cached_chapters = type(book.cached_chapters) == "table" and book.cached_chapters or {}
    book.annotation_documents = type(book.annotation_documents) == "table" and book.annotation_documents or {}
    local obsolete, seen = {}, { [path] = true }
    local function retire(old)
        if type(old) == "string" and not seen[old] and old ~= book.cached_full_book and old ~= book.cached_file then
            seen[old] = true
            obsolete[#obsolete + 1] = old
        end
    end
    -- By path: the record may have been read again since the plan was made.
    local absorbed = {}
    for _i, range in ipairs(file.absorbs or {}) do
        if range.path then absorbed[range.path] = true end
    end
    local kept = {}
    for _i, record in ipairs(book.cached_ranges) do
        if absorbed[record.path] or record.path == path then
            if record.path ~= path then
                retire(record.path)
                book.annotation_documents[record.path] = nil
            end
        else
            kept[#kept + 1] = record
        end
    end
    local uids, document, own = {}, {}, {}
    for _i, entry in ipairs(file.chapters) do
        local uid = uid_of(entry.chapter)
        own[uid] = true
        retire(book.cached_chapters[uid])
        book.cached_chapters[uid] = path
        uids[#uids + 1] = uid
        document[#document + 1] = { chapterUid = entry.chapter.chapterUid or entry.chapter.chapterId,
            title = entry.chapter.title, chapterIdx = entry.chapter.chapterIdx }
    end
    for _i, old in ipairs(obsolete) do
        -- A joined range's other chapters pointed at its file: they point at this one now.
        for uid, value in pairs(book.cached_chapters) do
            if value == old and not own[uid] then book.cached_chapters[uid] = nil end
        end
    end
    kept[#kept + 1] = { path = path, name = file.name, uids = uids }
    book.cached_ranges = kept
    book.annotation_documents[path] = { chapters = document, clean = true }
    return obsolete
end

return RangePlan
