--[[--
章节版 files in place (parent process). A range download (airead.lib.range_worker) packs each
file next to its place ("<path>.new"); here it replaces the file and the book record learns
its chapters (airead.lib.range_plan.apply). The file open in the reader is left to KOReader
until it lets go of it (airead.lib.reader_lifecycle: the document closed, or reloaded to read
on, and its settings saved): its open copy stays as it was, and a file that grew at its start
moves the reader's saved positions (DocFragment numbers) by as many chapters. Files no longer
needed are deleted with their KOReader settings, the open one once it is closed.

The waiting files are kept for the whole KOReader process (every plugin instance), not in the
book record: after a restart the chapters are still in the range workspace and the next
download packs them again.
]]

local RangePlan = require("airead.lib.range_plan")
local logger = require("airead.lib.logger")

local RangeFiles = {}

local waiting = {} -- [path] = { pending, book_id, file }
local doomed = {}  -- [path] = true: no longer needed, still open in the reader

-- Whether the reader made highlights or bookmarks in the file (its KOReader settings).
local function has_notes(path)
    local ok, notes = pcall(function()
        local DocSettings = require("docsettings")
        if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return false end
        local annotations = DocSettings:open(path).data.annotations
        return type(annotations) == "table" and #annotations > 0
    end)
    return ok and notes == true
end

-- KOReader's settings (sidecar) of a book file, deleted with it. A file with highlights or
-- bookmarks stays on disk (KOReader's history still opens it); only the book record forgets it.
local function forget_file(path)
    if has_notes(path) then
        logger.info("range: a replaced file with highlights is kept:", path)
        return
    end
    os.remove(path)
    pcall(function()
        local DocSettings = require("docsettings")
        DocSettings:open(path):purge()
    end)
    pcall(function() require("readhistory"):fileDeleted(path) end)
end

local function shift_pointer(xpointer, by)
    if type(xpointer) ~= "string" then return xpointer end
    local n, rest = xpointer:match("^/body/DocFragment%[(%d+)%](.*)$")
    if n then return ("/body/DocFragment[%d]%s"):format(tonumber(n) + by, rest) end
    -- crengine writes a lone DocFragment without its number.
    rest = xpointer:match("^/body/DocFragment(/.*)$")
    if rest or xpointer == "/body/DocFragment" then
        return ("/body/DocFragment[%d]%s"):format(1 + by, rest or "")
    end
    return xpointer
end
RangeFiles.shift_pointer = shift_pointer

--- Move the saved positions of the book file `path` by `by` chapters (chapters were put
--- before its first one): the page it was left at, highlights and bookmarks.
function RangeFiles.shift_settings(path, by, DocSettings)
    if not by or by <= 0 then return false end
    DocSettings = DocSettings or require("docsettings")
    if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return false end
    local settings = DocSettings:open(path)
    local data = settings.data or {}
    if type(data.last_xpointer) == "string" then data.last_xpointer = shift_pointer(data.last_xpointer, by) end
    for _i, item in ipairs(type(data.annotations) == "table" and data.annotations or {}) do
        item.pos0 = shift_pointer(item.pos0, by)
        item.pos1 = shift_pointer(item.pos1, by)
        item.page = shift_pointer(item.page, by)
    end
    settings:flush()
    return true
end

--- Put a built file of `plan_file` (a plan's file, airead.lib.range_plan) in place for the
--- book whose record is `book` (read from settings "books"). opts: is_open(path), DocSettings.
-- Returns "installed" (the record changed; save it) or "waiting" (the reader has the file).
function RangeFiles.install(book, book_id, plan_file, built, opts)
    opts = opts or {}
    if opts.is_open and opts.is_open(built.path) then
        local previous = waiting[built.path]
        if previous and previous.pending ~= built.pending then os.remove(previous.pending) end
        waiting[built.path] = { pending = built.pending, book_id = tostring(book_id), file = plan_file }
        return "waiting"
    end
    local ok, err = os.rename(built.pending, built.path)
    if not ok then
        -- Some file systems do not replace a file by renaming over it.
        os.remove(built.path)
        ok, err = os.rename(built.pending, built.path)
    end
    if not ok then error("could not put the downloaded chapters in place: " .. tostring(err), 0) end
    waiting[built.path] = nil
    -- Read before: its saved positions move with the chapters put before them.
    local prepended = tonumber(plan_file.prepended) or 0
    if prepended > 0 then
        local shifted, shift_err = pcall(RangeFiles.shift_settings, built.path, prepended, opts.DocSettings)
        if not shifted then logger.warn("range file positions not moved:", tostring(shift_err)) end
        -- The exact place progress sync keeps for a page of this file (a jump to the cloud's
        -- place) is on the same page, as many chapters on.
        local exact = book.exact_page
        if type(exact) == "table" and exact.path == built.path then
            exact.xpointer = shift_pointer(exact.xpointer, prepended)
        end
    end
    for _i, old in ipairs(RangePlan.apply(book, plan_file, built.path)) do
        local stale = waiting[old]
        if stale then
            -- A new version of a file that is now replaced: no longer needed.
            os.remove(stale.pending)
            waiting[old] = nil
        end
        if opts.is_open and opts.is_open(old) then doomed[old] = true else forget_file(old) end
    end
    return "installed"
end

--- The file waiting for the reader to let go of `path`, or nil.
function RangeFiles.waiting(path)
    return waiting[path]
end

--- The book's record as it will be once its waiting files are in place: a copy (the record
--- itself unchanged) for plans to build on what has been downloaded already.
function RangeFiles.with_waiting(book, book_id)
    book_id = tostring(book_id or (book and (book.book_id or book.bookId)) or "")
    local entries = {}
    for path, entry in pairs(waiting) do
        if entry.book_id == book_id then entries[#entries + 1] = { path = path, file = entry.file } end
    end
    if #entries == 0 or type(book) ~= "table" then return book end
    local copy = setmetatable({}, { __index = book })
    local function shallow(value)
        local out = {}
        for key, item in pairs(type(value) == "table" and value or {}) do out[key] = item end
        return out
    end
    copy.cached_ranges = shallow(book.cached_ranges)
    copy.cached_chapters = shallow(book.cached_chapters)
    copy.annotation_documents = shallow(book.annotation_documents)
    for _i, entry in ipairs(entries) do RangePlan.apply(copy, entry.file, entry.path) end
    return copy
end

--- The reader let go of `path` (KOReader saved its settings): put a waiting file in place and
--- delete a file no longer needed. `load_books()`/`save_books(books)` read and write the book
--- records. Returns true when a file was put in place.
function RangeFiles.release(path, load_books, save_books)
    if doomed[path] then
        doomed[path] = nil
        forget_file(path)
    end
    local entry = waiting[path]
    if not entry then return false end
    waiting[path] = nil
    local file = io.open(entry.pending, "rb")
    if not file then return false end
    file:close()
    local ok, err = pcall(function()
        local books = load_books()
        local book = books[entry.book_id] or books[tonumber(entry.book_id)]
        if type(book) ~= "table" then error("book record missing") end
        RangeFiles.install(book, entry.book_id, entry.file, { path = path, pending = entry.pending })
        save_books(books)
    end)
    if not ok then
        logger.warn("range file not put in place:", tostring(err))
        return false
    end
    return true
end

--- Test hook: forget every waiting file.
function RangeFiles._reset()
    waiting, doomed = {}, {}
end

return RangeFiles
