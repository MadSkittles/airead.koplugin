local AccountData = require("airead.lib.account_data")
local Diagnostics = require("airead.lib.diagnostics")
local ErrorText = require("airead.lib.error_text")
local PositionMapper = require("airead.lib.position_mapper")
local ReaderAnchor = require("airead.lib.reader_anchor")
local ReopenNote = require("airead.lib.reopen_note")
local SourcePosition = require("airead.lib.source_position")

local logger = require("airead.lib.logger").scoped("ProgressSync")

local ProgressSync = {}
ProgressSync.__index = ProgressSync

local OPEN_DELAY_SECONDS = 0.6
local RESUME_RECHECK_SECONDS = 5 * 60
local PULL_RETRY_DELAY_SECONDS = 15
local PULL_MAX_RETRIES = 3
local BUSY_RETRY_SECONDS = 2
-- A position whose upload failed is sent again later; it gives way to a cloud position written
-- more than this many seconds after it was captured (device clocks are not exact), and is given
-- up after this many refusals.
local PENDING_NEWER_SLACK_SECONDS = 60
local PENDING_MAX_FAILURES = 5
local BUSY_RETRY_LIMIT = 10
local SOURCE_CONFLICT_THRESHOLD_PERCENT = 2
-- WeRead stores 30 characters from the position as its summary (the Web Reader sends 20).
local SUMMARY_CHARS = 30
local SEARCH_CHARS = 30
local BEFORE_CHARS = 16
-- Chapter text indexes kept in memory (a long chapter takes a few MB).
local MAX_STREAMS = 4
-- A jump into another chapter file is finished by the reader KOReader opens for that file,
-- which has its own plugin instance: the pending jump lives outside the instance, for a
-- while (a chapter download takes seconds, not minutes).
local SHARED_PENDING = {}
local PENDING_JUMP_SECONDS = 10 * 60
-- Uploads on their way, by book id. The one made when a book closes is answered after the file
-- manager's plugin instance took over, whose pending flush must not send it a second time.
local UPLOADS_RUNNING = {}

local function log(level, ...)
    if type(logger[level]) == "function" then
        logger[level](...)
    end
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copy(item) end
    return result
end

--- An error as a code for the diagnostics log: a code stays, other text becomes its kind
--- (airead.lib.error_text), an HTTP status or "error"; its own text may name a book or a path.
local function error_code(err)
    if err == nil then return nil end
    local text = tostring(err)
    if #text <= 40 and text:match("^[%w_]+$") then return text end
    local kind = ErrorText.kind(text)
    if kind then return kind end
    local status = text:match("HTTP (%d%d%d)")
    return status and ("http_" .. status) or "error"
end

local function percents(local_position, remote, fields)
    fields = fields or {}
    fields.local_percent = type(local_position) == "table" and tonumber(local_position.percent) or nil
    fields.remote_percent = type(remote) == "table" and tonumber(remote.percent) or nil
    return fields
end

--- One line per progress check in the diagnostics log: what started it (trigger: open, resume,
--- retry, manual, network), how it ended (outcome) and why (a code).
local function trace(trigger, outcome, reason, fields)
    local record = { trigger = trigger, outcome = outcome, reason = reason }
    for key, value in pairs(fields or {}) do record[key] = value end
    Diagnostics.record("progress_pull", record)
end

local function trigger_of(options)
    options = options or {}
    return options.trigger or (options.manual and "manual") or "open"
end

-- Seconds since the epoch (WeRead sometimes answers in milliseconds).
local function epoch(value)
    value = tonumber(value) or 0
    if value > 1e12 then value = value / 1000 end
    return value
end

-- The cloud was written after `pending` was captured: reading went on elsewhere.
local function cloud_newer(pending, remote)
    local captured = epoch(type(pending) == "table" and pending.captured_at)
    local updated = epoch(type(remote) == "table" and remote.updated_at)
    return captured > 0 and updated > captured + PENDING_NEWER_SLACK_SECONDS
end

local function is_mp_book(book_id)
    return tostring(book_id or ""):sub(1, 7) == "MP_WXS_"
end

local function document_path(document)
    if not document then return nil end
    return document.file
        or (type(document.getFilePath) == "function" and document:getFilePath())
end

local function uid_of(chapter)
    return type(chapter) == "table" and (chapter.chapterUid or chapter.chapterId) or nil
end

-- The title shown with a jump to the cloud position: the chapter's (nil when it has none).
local function chapter_title(chapters, uid)
    for _i, chapter in ipairs(chapters or {}) do
        if tostring(uid_of(chapter)) == tostring(uid) then
            return type(chapter.title) == "string" and chapter.title ~= "" and chapter.title or nil
        end
    end
    return nil
end

-- WeRead chapter uids of a file in spine order: as recorded when the file was written, else
-- the single chapter, else (older combined files) the whole catalog.
local function document_chapter_uids(book, path, chapters, current_chapter, is_full_book)
    local descriptor = type(book.annotation_documents) == "table" and book.annotation_documents[path]
    local list = type(descriptor) == "table" and descriptor.chapters
    if type(list) ~= "table" or #list == 0 then
        list = (not is_full_book and current_chapter) and { current_chapter } or chapters
    end
    local uids = {}
    for _i, chapter in ipairs(type(list) == "table" and list or {}) do
        uids[#uids + 1] = tostring(uid_of(chapter))
    end
    return uids
end

-- The stored summary as a search key, unless it is too short or just the book title (which
-- older versions wrote).
local function usable_summary(summary, book)
    summary = tostring(summary or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if #summary < 4 then return nil end
    local title = tostring(book and book.title or "")
    if title ~= "" and (title:sub(1, #summary) == summary or summary:sub(1, #title) == title) then
        return nil
    end
    return summary
end

function ProgressSync:new(options)
    options = options or {}
    assert(options.settings, "progress sync settings are required")
    assert(options.client, "progress sync client is required")
    assert(options.scheduler, "progress sync scheduler is required")
    assert(type(options.get_document) == "function", "get_document callback is required")
    assert(type(options.detect_book) == "function", "detect_book callback is required")
    assert(type(options.get_book) == "function", "get_book callback is required")
    assert(type(options.get_chapters) == "function", "get_chapters callback is required")
    assert(type(options.get_file_context) == "function", "get_file_context callback is required")
    assert(type(options.run_online) == "function", "run_online callback is required")
    assert(type(options.upload_position) == "function", "upload_position callback is required")
    assert(type(options.goto_fraction) == "function", "goto_fraction callback is required")
    assert(type(options.open_chapter) == "function", "open_chapter callback is required")

    local object = {
        settings = options.settings,
        client = options.client,
        scheduler = options.scheduler,
        get_document = options.get_document,
        get_footer = options.get_footer,
        detect_book = options.detect_book,
        get_book = options.get_book,
        get_chapters = options.get_chapters,
        -- Optional: read_chapters(book), the chapters read without writing anything (in a child
        -- process, where get_chapters' database write could make one of KOReader's fail).
        read_chapters = options.read_chapters,
        refresh_catalog = options.refresh_catalog,
        get_file_context = options.get_file_context,
        run_online = options.run_online,
        upload_position = options.upload_position,
        -- Optional: upload_position_async(book_id, position, elapsed, on_done(accepted, outcome))
        -- sends from a child process; uploads use it when given.
        upload_position_async = options.upload_position_async,
        -- Optional: fetch_remote_async(book_id, chapters, on_done(remote, err)) → true when a child
        -- process asks the cloud (_fetch_remote there); the check runs in the process otherwise.
        fetch_remote_async = options.fetch_remote_async,
        goto_fraction = options.goto_fraction,
        open_chapter = options.open_chapter,
        -- Optional, for precise positions: capture_anchor() → airead.lib.reader_anchor
        -- capture; get_chapter_source(book, uid) → cached chapter source spans;
        -- goto_position(target) → true when the reader moved (see reader_anchor.find).
        capture_anchor = options.capture_anchor,
        get_chapter_source = options.get_chapter_source,
        goto_position = options.goto_position,
        pending_store = options.pending_store or SHARED_PENDING,
        is_online = options.is_online or function() return true end,
        -- For 撤回 after a jump to the cloud position: open_file(path) reopens the chapter file
        -- left (KOReader restores its page), goto_xpointer(xp) goes back within the file.
        open_file = options.open_file,
        goto_xpointer = options.goto_xpointer,
        notify = options.notify or function() end,
        now = options.now or os.time,
        state = "idle",
        generation = 0,
        pull_retry_token = 0,
        dirty = false,
        verified = false,
    }
    return setmetatable(object, self)
end

function ProgressSync:_config()
    -- Read with the defaults (both switches on): KOReader saves the default of a first read, and
    -- this is usually the first, when a new install opens its first book.
    return self.settings:get("sync") or {}
end

function ProgressSync:_persist(book_id, patch)
    book_id = tostring(book_id or "")
    if book_id == "" or type(patch) ~= "table" then return false end
    -- This book's files only: get/set("books") decode and encode every book's record, and closing
    -- a book saved twice before the App could appear.
    if self.settings.patch_book then
        self.settings:patch_book(book_id, patch)
        return true
    end
    local books = self.settings:get("books", {})
    local book = books[book_id] or { book_id = book_id }
    for key, value in pairs(patch) do
        if value == false then
            book[key] = nil
        else
            book[key] = copy(value)
        end
    end
    books[book_id] = book
    self.settings:set("books", books)
    self.settings:flush()
    return true
end

function ProgressSync:_local_fraction()
    local document = self.get_document()
    if not document then return nil end

    local footer = self.get_footer and self.get_footer()
    local footer_value = footer and tonumber(footer.percent_finished)
    if footer_value then
        if footer_value > 1 then footer_value = footer_value / 100 end
        return math.max(0, math.min(1, footer_value))
    end

    local page
    if type(document.getCurrentPage) == "function" then
        local ok, value = pcall(document.getCurrentPage, document)
        if ok then page = tonumber(value) end
    end
    if not page and type(document.getPageNumber) == "function" then
        local ok, value = pcall(document.getPageNumber, document)
        if ok then page = tonumber(value) end
    end
    local total
    if type(document.getPageCount) == "function" then
        local ok, value = pcall(document.getPageCount, document)
        if ok then total = tonumber(value) end
    end
    if page and total and total > 0 then
        return math.max(0, math.min(1, page / total))
    end
    local current_pos = tonumber(document.current_pos)
    local doc_height = tonumber(document.info and document.info.doc_height)
        or tonumber(document.doc_height)
    if current_pos and doc_height and doc_height > 0 then
        return math.max(0, math.min(1, current_pos / doc_height))
    end
    return nil
end

function ProgressSync:capture_local()
    local book_id = self.detect_book()
    if not book_id or is_mp_book(book_id) then
        return nil, "document_not_weread"
    end
    book_id = tostring(book_id)
    local document = self.get_document()
    local path = document_path(document)
    if not document or not path then return nil, "document_unavailable" end
    local cached = self.document_context
    local book
    local chapters
    local current_chapter
    local is_full_book
    local range
    if cached and cached.book_id == book_id and cached.path == path then
        book = cached.book
        chapters = cached.chapters
        current_chapter = cached.current_chapter
        is_full_book = cached.is_full_book
    else
        book = self.get_book(book_id)
        if type(book) ~= "table" then return nil, "book_not_found" end
        chapters = self.get_chapters(book)
        if type(chapters) ~= "table" or #chapters == 0 then
            return nil, "catalog_unavailable"
        end
        local _index
        _index, current_chapter, is_full_book, range =
            self.get_file_context(book, path)
        self.document_context = {
            book_id = book_id,
            book = book,
            chapters = chapters,
            position_catalog = PositionMapper.catalog(chapters),
            current_chapter = current_chapter,
            is_full_book = is_full_book == true,
            document_chapters = document_chapter_uids(
                book, path, chapters, current_chapter, is_full_book == true),
            -- A 章节版 file (some chapters of the book): positions are of its own text.
            is_range = range ~= nil,
            path = path,
        }
        cached = self.document_context
    end
    -- The page a jump to the cloud left the reader on: the cloud's exact place (觅阅). Else the
    -- page's text located in the chapter source; else the legacy estimate from the document
    -- percent.
    local position = self:_exact_here(book_id, path, book) or self:_anchored_position(cached)
    if not position then
        local fraction = self:_local_fraction()
        if fraction == nil then return nil, "position_unavailable" end
        local reason
        position, reason = PositionMapper.local_to_remote(
            chapters,
            fraction,
            {
                catalog = cached.position_catalog,
                is_full_book = is_full_book == true,
                document_chapters = cached.is_range and cached.document_chapters or nil,
                current_chapter_uid = uid_of(current_chapter),
                summary = book.summary or book.title or "",
            }
        )
        if not position then return nil, reason end
    end
    position.book_id = book_id
    position.captured_at = self.now()
    position.current_chapter_uid = uid_of(current_chapter)
    position.is_full_book = is_full_book == true
    return position, nil, {
        book_id = book_id,
        book = book,
        chapters = chapters,
        current_chapter = current_chapter,
        is_full_book = is_full_book == true,
        document_chapters = cached.document_chapters,
        is_range = cached.is_range,
        path = path,
    }
end

--- Text index of a chapter's cached source (airead.lib.source_position), or nil.
function ProgressSync:_chapter_stream(book, uid)
    if uid == nil or type(self.get_chapter_source) ~= "function" then return nil end
    local book_id = tostring(book and (book.book_id or book.bookId) or "")
    local cache = self.streams
    if not cache or cache.book_id ~= book_id then
        cache = { book_id = book_id, count = 0, by_uid = {} }
        self.streams = cache
    end
    local key = tostring(uid)
    local stream = cache.by_uid[key]
    if stream == nil then
        local ok, spans = pcall(self.get_chapter_source, book, key)
        stream = ok and type(spans) == "table" and #spans > 0
            and SourcePosition.stream(spans) or false
        if stream and stream.n == 0 then stream = false end
        if cache.count >= MAX_STREAMS then
            cache.by_uid, cache.count = {}, 0
        end
        cache.by_uid[key], cache.count = stream, cache.count + 1
    end
    return stream or nil
end

function ProgressSync:_capture_anchor()
    if type(self.capture_anchor) ~= "function" then return nil end
    local ok, anchor = pcall(self.capture_anchor)
    if not ok then
        log("warn", "anchor capture failed:", tostring(anchor))
        return nil
    end
    return type(anchor) == "table" and anchor or nil
end

--- The reading position from the text at the top of the page (see reader_anchor), or nil.
-- Located in the chapter source: precise (chapterOffset, summary, percent as WeRead computes
-- them). Not located: an estimate inside the chapter, when the chapter is known for sure.
function ProgressSync:_anchored_position(context)
    local anchor = self:_capture_anchor()
    if not anchor then return nil end
    local candidates = ReaderAnchor.chapter_candidates(
        context.document_chapters, anchor.fragment, anchor.fragment_count)
    local options = {
        catalog = context.position_catalog,
        is_full_book = context.is_full_book,
    }
    local function at(uid, within, offset, summary, precise)
        options.summary, options.precise = summary, precise
        local position, reason = PositionMapper.position_at(nil, uid, within, offset, options)
        if position then position.xpointer = anchor.xpointer end
        return position, reason
    end
    local SP = SourcePosition
    for _i, uid in ipairs(candidates) do
        local stream = self:_chapter_stream(context.book, uid)
        local index = stream and SP.locate(stream,
            anchor.at_start and { forward = anchor.forward } or anchor)
        if index then
            if anchor.at_start then
                return at(uid, 0, 0, SP.summary(stream, index, SUMMARY_CHARS), true)
            end
            return at(uid, SP.within(stream, index), SP.offset(stream, index),
                SP.summary(stream, index, SUMMARY_CHARS), true)
        end
    end
    if #candidates ~= 1 then return nil end
    local uid = candidates[1]
    local page_text = ReaderAnchor.text_prefix(anchor.forward, SUMMARY_CHARS)
    -- WeRead writes offset 0 at the start of a chapter: exact even without the source.
    if anchor.at_start then return at(uid, 0, 0, page_text, true) end
    local within = tonumber(anchor.fragment_fraction)
    if not within then return nil end
    local stream = self:_chapter_stream(context.book, uid)
    if stream then
        local index = math.max(1, math.min(stream.n, math.floor(within * stream.n) + 1))
        return at(uid, within, SP.offset(stream, index), SP.summary(stream, index, SUMMARY_CHARS), false)
    end
    -- No source: the offset in words, as older versions wrote it.
    local item = context.position_catalog.by_uid[tostring(uid)]
    return at(uid, within, item and math.floor(within * item.words) or 0, page_text, false)
end

function ProgressSync:_mark_verified(book_id, reason, local_position, remote)
    self.current_book_id = tostring(book_id)
    self.verified = true
    self.verified_at = self.now()
    self.verified_reason = reason
    self.local_position = copy(local_position)
    self.remote_position = copy(remote)
    self.state = "verified"
    self:_persist(book_id, {
        verified_at = self.verified_at,
        verified_source = reason,
        last_local_position = local_position,
        last_remote_position = remote,
        last_sync_error = false,
    })
    log("info", "verified:",
        "book=", tostring(book_id),
        "reason=", tostring(reason),
        "local=", tostring(local_position and local_position.percent or "-"),
        "remote=", tostring(remote and remote.percent or "-"))
end

function ProgressSync:_clear_verified(reason)
    self.verified = false
    self.verified_at = nil
    self.verified_reason = reason
    if self.current_book_id then
        self:_persist(self.current_book_id, {
            verified_at = false,
            verified_source = reason or "cleared",
        })
    end
end

function ProgressSync:_fetch_remote(book_id, chapters)
    local gateway
    local web
    local gateway_error
    local web_error
    if self.settings:is_api_configured() then
        local ok, result = pcall(self.client.get_progress, self.client, book_id)
        if ok then
            gateway, gateway_error = PositionMapper.normalize_remote(
                result, book_id, "gateway", chapters)
        else
            gateway_error = tostring(result)
        end
    end
    if self.settings:is_cookie_configured() then
        local ok, result = pcall(
            self.client.get_web_progress, self.client, book_id)
        if ok then
            web, web_error = PositionMapper.normalize_remote(
                result, book_id, "web", chapters)
        else
            web_error = tostring(result)
        end
    end
    local selected = PositionMapper.choose_remote(
        web,
        gateway,
        SOURCE_CONFLICT_THRESHOLD_PERCENT
    )
    if not selected then
        return nil, gateway_error or web_error or "remote_unavailable"
    end
    return selected
end

--- Where to go for a cloud position: { chapter_uid, at_start, within, text }. With the
-- chapter source, the character at chapterOffset (checked against the stored summary) and
-- the text there; without it, the stored summary as the text to look for.
function ProgressSync:_jump_for(remote, book)
    local uid = remote.chapter_uid
    local jump = {
        chapter_uid = uid ~= nil and tostring(uid) or nil,
        at_start = remote.has_chapter_offset ~= false
            and (tonumber(remote.chapter_offset) or 0) <= 0,
    }
    local summary = usable_summary(remote.summary, book)
    local stream = self:_chapter_stream(book, uid)
    if stream and remote.has_chapter_offset ~= false then
        local index, how = SourcePosition.resolve(stream, remote.chapter_offset, summary)
        if index then
            jump.at_start = how == "start"
            jump.within = SourcePosition.within(stream, index)
            jump.text = SourcePosition.snippet(stream, index, SEARCH_CHARS)
            jump.before = SourcePosition.before(stream, index, BEFORE_CHARS)
            jump.located = how
        end
    else
        jump.text = summary
    end
    return jump
end

-- The stored percent never goes down (it is the furthest point read, verified on the real
-- account): with the chapter source at hand, compare and show the percent of the cloud
-- position itself; the stored value is kept as cloud_percent.
function ProgressSync:_place_remote(remote, context)
    if type(remote) ~= "table" or remote.chapter_uid == nil or remote.has_chapter_offset == false then
        return remote
    end
    local stream = self:_chapter_stream(context.book, remote.chapter_uid)
    if not stream then return remote end
    local index, how = SourcePosition.resolve(stream, remote.chapter_offset,
        usable_summary(remote.summary, context.book))
    if not index then return remote end
    local cached = self.document_context
    local position = PositionMapper.position_at(context.chapters, remote.chapter_uid,
        how == "start" and 0 or SourcePosition.within(stream, index), remote.chapter_offset, {
            catalog = cached and cached.book_id == context.book_id and cached.position_catalog or nil,
        })
    if position then
        remote.cloud_percent = remote.percent
        remote.percent = position.percent
    end
    return remote
end

-- Move the reader to `jump` in the open file: the precise position when the reader can
-- find it, else the fraction (of the book for combined files, of the chapter otherwise).
-- true, "precise" when the page shown holds the place itself (its text, or its chapter's start).
function ProgressSync:_goto(jump, context)
    if type(self.goto_position) == "function" and jump.chapter_uid then
        local target = copy(jump)
        target.document_chapters = context and context.document_chapters or nil
        local ok, moved, how = pcall(self.goto_position, target)
        if ok and moved then
            log("info", "jumped to cloud position:", "how=", tostring(how),
                "located=", tostring(jump.located))
            return true, (how == "text" or how == "start") and "precise" or nil
        end
        log("info", "precise jump unavailable:", tostring(ok and how or moved))
    end
    return self.goto_fraction(jump.fraction)
end

-- The open page's start (crengine's xpointer), or nil.
function ProgressSync:_page_xpointer()
    local document = self.get_document()
    if not document or type(document.getXPointer) ~= "function" then return nil end
    local ok, xpointer = pcall(document.getXPointer, document)
    return ok and type(xpointer) == "string" and xpointer or nil
end

--- 觅阅's passive exact position. A jump to a cloud position shows the page holding it, and the
--- text at the page's top is not that place. Kept with the book: while the reader stays on that
--- page (the same file and page start), its position is the cloud's, so closing or reopening
--- there neither uploads the page top over the other device's exact place nor counts as a move.
--- page_position: captured on that page. Returns the exact position, or nil when none is kept.
function ProgressSync:_remember_exact(book_id, page_position, remote)
    if type(page_position) ~= "table" or type(remote) ~= "table" or remote.has_chapter_offset == false
        or tostring(page_position.chapter_uid) ~= tostring(remote.chapter_uid) then
        return nil
    end
    local path, xpointer = document_path(self.get_document()), self:_page_xpointer()
    if not path or not xpointer then return nil end
    local exact = copy(page_position)
    exact.chapter_offset = tonumber(remote.chapter_offset) or exact.chapter_offset
    exact.summary = remote.summary or exact.summary
    exact.percent = tonumber(remote.percent) or exact.percent
    exact.precise = true
    self.exact_page = { book_id = tostring(book_id), path = path, xpointer = xpointer, position = exact }
    self:_persist(book_id, { exact_page = self.exact_page })
    return copy(exact)
end

--- The kept exact position when the reader is on its page (see _remember_exact), else nil.
function ProgressSync:_exact_here(book_id, path, book)
    local kept = self.exact_page
    if not (type(kept) == "table" and kept.book_id == tostring(book_id)) then
        kept = type(book) == "table" and book.exact_page or nil
    end
    if type(kept) ~= "table" or kept.path ~= path or type(kept.position) ~= "table" then return nil end
    if self:_page_xpointer() ~= kept.xpointer then return nil end
    return copy(kept.position)
end

function ProgressSync:_apply_remote(remote, context, options)
    options = options or {}
    local jump = self:_jump_for(remote, context.book)
    local target, reason = PositionMapper.remote_to_local(
        context.chapters,
        remote,
        {
            is_full_book = context.is_full_book,
            document_chapters = context.is_range and context.document_chapters or nil,
            current_chapter_uid = uid_of(context.current_chapter),
            within = jump.within,
        }
    )
    if not target then return false, reason end
    jump.within = target.within
    jump.fraction = target.fraction

    if target.requires_chapter_open then
        self:_clear_verified("switching_chapter")
        self.dirty = false
        self.pending_store.jump = {
            book_id = context.book_id,
            chapter_uid = uid_of(target.chapter),
            fraction = target.fraction,
            jump = jump,
            remote = copy(remote),
            notify = options.manual == true,
            undo = options.undo,
            created_at = self.now(),
        }
        self.state = "switching_chapter"
        local open_ok, opened, open_error = pcall(
            self.open_chapter, context.book, target.chapter)
        if not open_ok or opened == false then
            self.pending_store.jump = nil
            self.state = "error"
            return false, (open_ok and open_error or opened)
                or "target_chapter_unavailable"
        end
        return true
    end
    local ok, detail = self:_goto(jump, context)
    if not ok then return false, detail or "jump_failed" end
    local precise = detail == "precise"
    self:_note_own_position()
    self.dirty = false
    self:_mark_verified(
        context.book_id,
        "remote_selected",
        self.local_position,
        remote
    )
    self:_agree(context.book_id, remote)
    if options.undo then
        self.notify("remote_applied_undo", {
            position = remote,
            title = chapter_title(context.chapters, remote.chapter_uid),
            undo = function() self:undo_jump(options.undo) end,
        })
    elseif options.manual then
        self.notify("remote_applied", { position = remote })
    end
    self.scheduler:scheduleIn(0.15, function()
        local position = self:capture_local()
        if position then
            -- The page shown holds the cloud's place: that is where the reader is.
            position = precise and self:_remember_exact(context.book_id, position, remote) or position
            self.local_position = position
            self.dirty = false
            self:_persist(context.book_id, {
                last_local_position = position,
            })
        end
    end)
    return true
end

--- options.after_next_paint: start once KOReader has painted the screen that comes next.
function ProgressSync:_upload_snapshot(position, reason, show_result, options)
    if type(position) ~= "table" then return false end
    local book_id = tostring(position.book_id or self.current_book_id or "")
    if book_id == "" or self.uploading then return false end
    self:_persist(book_id, {
        pending_upload_position = position,
        pending_upload_reason = reason or "unspecified",
    })
    if not self.is_online() then
        self.state = "offline"
        if show_result then self.notify("offline", {}) end
        return false
    end
    self.uploading = true
    self.state = "uploading"
    UPLOADS_RUNNING[book_id] = true
    local attempts = 0
    local attempt
    local function finish(ok, accepted, outcome)
        if ok and not accepted and type(outcome) == "table"
            and outcome.error_kind == "busy"
            and attempts < BUSY_RETRY_LIMIT then
            self.scheduler:scheduleIn(BUSY_RETRY_SECONDS, attempt)
            return
        end
        UPLOADS_RUNNING[book_id] = nil
        self.uploading = false
        if ok and accepted then
            self.state = "verified"
            self.dirty = false
            self.last_uploaded_position = copy(position)
            self:_persist(book_id, {
                last_local_position = position,
                last_uploaded_position = position,
                -- The cloud has what this device shows: the two agree on it now.
                agreed_position = position,
                last_upload_at = self.now(),
                pending_upload_position = false,
                pending_upload_reason = false,
                last_sync_error = false,
            })
            log("info", "upload accepted:",
                "book=", book_id,
                "percent=", tostring(position.percent),
                "reason=", tostring(reason))
            if show_result then
                self.notify("upload_success", { position = position })
            end
            return
        end
        local error_message = ok and type(outcome) == "table"
            and outcome.error or outcome
        self.state = "error"
        self:_persist(book_id, {
            last_sync_error = tostring(error_message or "upload_failed"),
        })
        log("warn", "upload failed:", tostring(error_message))
        if show_result then
            self.notify("upload_failed", {
                error = tostring(error_message or "upload_failed"),
            })
        end
    end
    attempt = function()
        attempts = attempts + 1
        if not self.upload_position_async then
            finish(pcall(self.upload_position, book_id, copy(position), 0))
            return
        end
        -- Sent from a child process, answered later: the requests never hold KOReader up
        -- (leaving a book showed the App only after them).
        local answered = false
        local ok, err = pcall(self.upload_position_async, book_id, copy(position), 0,
            function(accepted, outcome)
                if answered then return end
                answered = true
                finish(true, accepted, outcome)
            end)
        if not ok then
            if answered then
                log("warn", "progress upload result failed:", tostring(err))
            else
                answered = true
                finish(false, nil, err)
            end
        end
    end
    local function start()
        -- An upload nobody waits for (suspend, close, interval) is quiet background work: no
        -- offline notice, no name lookup on KOReader's thread (it froze a Kindle woken offline).
        local started = self.run_online("progress_upload", attempt,
            not show_result and { silent_offline = true, background = true } or nil)
        if not started then
            UPLOADS_RUNNING[book_id] = nil
            self.uploading = false
            self.state = "offline"
        end
        return started == true
    end
    if options and options.after_next_paint then
        -- Two ticks (KOReader's tickAfterNext): the paint of what the next tick shows comes in
        -- between. Until then the position waits as pending, counted as on its way.
        self.scheduler:scheduleIn(0, function() self.scheduler:scheduleIn(0, start) end)
        return true
    end
    return start()
end

function ProgressSync:_keep_local(local_position, remote, options)
    options = options or {}
    self.dirty = not PositionMapper.same_position(local_position, remote)
    self:_mark_verified(
        local_position.book_id,
        "local_selected",
        local_position,
        remote
    )
    if options.upload_now then
        self:_upload_snapshot(local_position, options.reason, options.manual == true)
    elseif options.manual then
        self.notify("local_kept", { position = local_position })
    end
end

--- The position both sides last agreed on (the cloud had it while this device showed it).
function ProgressSync:_agree(book_id, position)
    if type(position) ~= "table" then return end
    self:_persist(book_id, { agreed_position = position })
end

--- Which side wins when the two differ, as 觅阅 decides (nothing is asked): "local" or
-- "remote", and why. Each side is compared with the position they last agreed on: only one
-- moved, that one; both moved, the later one; never agreed, the cloud (with an undo). Moved
-- means another place (PositionMapper.same_place), never another percent.
function ProgressSync:_winner(local_position, remote, book_id)
    -- Pages turned since this check began (its answer came late, or it waited for the network):
    -- reading here is newest. Pages turned before it are in local_position and compared below.
    if self.moved_during_check then return "local", "reading_here" end
    local book = self.get_book(book_id)
    book = type(book) == "table" and book or {}
    local baseline = book.agreed_position or book.last_uploaded_position
    if type(baseline) ~= "table" then return "remote", "never_agreed" end
    local local_moved = not PositionMapper.same_place(local_position, baseline)
    local remote_moved = not PositionMapper.same_place(remote, baseline)
    if local_moved and not remote_moved then return "local", "only_local_moved" end
    if remote_moved and not local_moved then return "remote", "only_remote_moved" end
    -- This device last moved: in this session, else as kept at the last close or suspend.
    local local_at = tonumber(self.moved_at) or tonumber(book.local_changed_at)
    local remote_at = tonumber(remote.updated_at)
    if local_at and remote_at and local_at > remote_at then return "local", "local_later" end
    return "remote", "remote_later"
end

--- Where the reader is now, to come back to after a jump: this file's own position (KOReader
-- restores it when the file is opened again), else the page fraction.
function ProgressSync:_return_point(local_position)
    local document = self.get_document()
    local point = { path = document_path(document), position = copy(local_position) }
    if document and type(document.getXPointer) == "function" then
        local ok, xpointer = pcall(document.getXPointer, document)
        if ok and type(xpointer) == "string" then point.xpointer = xpointer end
    end
    if not point.xpointer then point.fraction = self:_local_fraction() end
    return point
end

--- 撤回 a jump to the cloud position: back to the page left, which then goes up (the reader
-- chose it). Another chapter file left is opened again; the sync of that open uploads it.
function ProgressSync:undo_jump(point)
    if type(point) ~= "table" then return false end
    local path = document_path(self.get_document())
    if point.path and path and point.path ~= path then
        if self.open_file then self.open_file(point.path) end
        return true
    end
    if point.xpointer and self.goto_xpointer then
        self.goto_xpointer(point.xpointer)
    elseif point.fraction then
        self.goto_fraction(point.fraction)
    end
    self:_note_own_position()
    self.dirty = false
    if point.position then
        self.local_position = copy(point.position)
        self:_upload_snapshot(point.position, "undo_cloud_jump", false)
    end
    return true
end

function ProgressSync:_resolve(local_position, remote, context, options)
    options = options or {}
    self.local_position = copy(local_position)
    self.remote_position = copy(remote)

    -- The same place: the chapter and its offset within a line (觅阅's rule). A percent apart
    -- says nothing there: a long book's chapter is far less than one.
    if PositionMapper.same_place(local_position, remote) then
        trace(trigger_of(options), "same", nil, percents(local_position, remote))
        self.dirty = false
        self:_mark_verified(
            context.book_id,
            "positions_match",
            local_position,
            remote
        )
        self:_agree(context.book_id, remote)
        if options.manual then
            self.notify("already_synced", { position = local_position })
        end
        return
    end

    local winner, why = self:_winner(local_position, remote, context.book_id)
    log("info", "progress differs:", "book=", context.book_id, "winner=", winner, "why=", why,
        "local=", tostring(local_position.percent), "remote=", tostring(remote.percent))
    Diagnostics.record("progress_sync", percents(local_position, remote,
        { outcome = winner, reason = why, trigger = trigger_of(options) }))
    if winner == "remote" then
        local ok, reason = self:_apply_remote(remote, context, {
            manual = options.manual,
            undo = self:_return_point(local_position),
        })
        if not ok then
            self.state = "error"
            Diagnostics.record("progress_sync", { outcome = "jump_failed" })
            self.notify("jump_failed", { error = reason })
        end
    else
        -- Read here in this session: the close uploads it; otherwise it goes up now.
        self:_keep_local(local_position, remote, {
            manual = options.manual,
            upload_now = why ~= "reading_here",
            reason = "local_" .. why,
        })
    end
end

function ProgressSync:_schedule_pull_retry(options, retry_token)
    local attempt = (options.retry or 0) + 1
    if attempt > PULL_MAX_RETRIES then
        log("warn", "pull retries exhausted:",
            "book=", tostring(self.current_book_id))
        trace(trigger_of(options), "gave_up", nil, { attempt = options.retry })
        return false
    end
    local generation = self.generation
    self.scheduler:scheduleIn(PULL_RETRY_DELAY_SECONDS, function()
        if generation ~= self.generation then return end
        if retry_token ~= self.pull_retry_token then return end
        if self.verified or self.pulling then return end
        self:_pull({
            manual = false,
            trigger = "retry",
            retry = attempt,
            retry_token = retry_token,
        })
    end)
    log("info", "pull retry scheduled:",
        "book=", tostring(self.current_book_id),
        "attempt=", tostring(attempt),
        "delay=", tostring(PULL_RETRY_DELAY_SECONDS))
    return true
end

function ProgressSync:_pull(options)
    options = options or {}
    local trigger = trigger_of(options)
    if self.pulling then
        trace(trigger, "skipped", "busy")
        return false
    end
    local retry_token = options.retry_token
    if retry_token == nil then
        self.pull_retry_token = self.pull_retry_token + 1
        retry_token = self.pull_retry_token
        -- A new check (its retries go on with it): pages turned from now on are reading here.
        self.moved_during_check = false
    elseif retry_token ~= self.pull_retry_token then
        return false
    end
    local local_position, reason, context = self:capture_local()
    if not local_position then
        if not (options.manual == true
            and reason == "catalog_unavailable"
            and type(self.refresh_catalog) == "function") then
            trace(trigger, "skipped", error_code(reason), { attempt = options.retry })
            if options.manual then
                self.notify("local_unavailable", { error = reason })
            end
            return false
        end
    end
    if not self.settings:is_api_configured()
        and not self.settings:is_cookie_configured() then
        trace(trigger, "skipped", "not_logged_in")
        if options.manual then self.notify("authentication_required", {}) end
        return false
    end
    if not self.is_online() then
        trace(trigger, "offline", "link", { attempt = options.retry })
        self.state = "offline"
        if options.manual then
            self.notify("offline", {})
        else
            self:_schedule_pull_retry(options, retry_token)
        end
        return false
    end

    local generation = self.generation
    self.pulling = true
    self.state = "pulling"
    local started = self.run_online("progress_pull", function()
        if not local_position then
            local book_id = tostring(self.detect_book() or "")
            local refresh_ok, refreshed, refresh_error = pcall(
                self.refresh_catalog, book_id)
            if not refresh_ok then
                refresh_error = refreshed
                refreshed = nil
            end
            self.document_context = nil
            local_position, reason, context = self:capture_local()
            if not local_position then
                self.pulling = false
                self.state = "error"
                trace(trigger, "failed", error_code(refresh_error or reason))
                self.notify("local_unavailable", {
                    error = refresh_error or reason,
                })
                return
            end
            if type(refreshed) ~= "table" or #refreshed == 0 then
                log("warn", "catalog refresh returned no chapters for:", book_id)
            end
        end
        -- The cloud's answer, compared and acted on in KOReader's process.
        local function answered(remote, pull_error)
            self.pulling = false
            if generation ~= self.generation
                or tostring(self.detect_book() or "") ~= context.book_id then
                trace(trigger, "skipped", "book_changed")
                return
            end
            if not remote then
                trace(trigger, "failed", error_code(pull_error))
                self.state = "error"
                self:_persist(context.book_id, {
                    last_pull_at = self.now(),
                    last_sync_error = tostring(pull_error),
                })
                if options.manual then
                    self.notify("pull_failed", { error = tostring(pull_error) })
                end
                return
            end
            self:_place_remote(remote, context)
            self:_persist(context.book_id, {
                last_remote_position = remote,
                last_local_position = local_position,
                last_pull_at = self.now(),
                last_sync_error = false,
            })
            if self:_resend_pending(local_position, remote, context, options) then return end
            self:_resolve(local_position, remote, context, options)
        end
        -- The requests (and the renewal of an expired session) run in a child process when there
        -- is one: on a Kindle woken in a network after a time offline they held the UI loop for
        -- seconds, one after another.
        if self.fetch_remote_async and self.fetch_remote_async(context.book_id, context.chapters,
            function(remote, pull_error)
                local ok, err = pcall(answered, remote, pull_error)
                if not ok then
                    self.pulling = false
                    self.state = "error"
                    log("warn", "progress check answer failed:", tostring(err))
                end
            end) then
            return
        end
        answered(self:_fetch_remote(context.book_id, context.chapters))
    end, { silent_offline = true, background = options.manual ~= true or nil })
    if not started then
        trace(trigger, "offline", "online_check", { attempt = options.retry })
        self.pulling = false
        self.state = "offline"
        if options.manual then
            self.notify("offline", {})
        else
            self:_schedule_pull_retry(options, retry_token)
        end
    end
    return started == true
end

------------------------------------------------------------------------------
-- Positions whose upload failed (pending_upload_position in the book record): only the newest
-- per book is kept, and it is sent again without asking the reader anything.

local CLEAR_PENDING = { pending_upload_position = false, pending_upload_reason = false,
    pending_upload_failures = false }

--- On open: when the cloud has not been written since this book's failed upload, the local
--- position is the newest one and goes out without the conflict question. A newer cloud
--- write replaces the pending position and the usual comparison decides.
function ProgressSync:_resend_pending(local_position, remote, context, options)
    local book = self.get_book(context.book_id)
    local pending = type(book) == "table" and book.pending_upload_position
    if type(pending) ~= "table" then return false end
    -- Left waiting by another account: never sent with this login.
    if not AccountData.matches(self.settings) then return false end
    if cloud_newer(pending, remote) then
        self:_persist(context.book_id, CLEAR_PENDING)
        log("info", "pending progress replaced by a newer cloud position:", "book=", context.book_id)
        return false
    end
    trace(trigger_of(options), "resent_pending", nil, percents(local_position, remote))
    self:_mark_verified(context.book_id, "pending_upload", local_position, remote)
    self.dirty = true
    self:_upload_snapshot(local_position, "pending_upload", options and options.manual == true)
    return true
end

--- Suspend or close of a session that could not check the cloud (opened or woken without
--- network, or the check failed): nothing goes up from it, but where the reader got to waits to
--- be sent like a failed upload, when reading here is known to go on from the cloud's position:
--- a position of this book waits already (replaced: the newest is kept), or the reader left the
--- position both sides last agreed on (never agreed: the cloud decides when checked, _winner).
--- Any other position counts, also within a chapter (same_place takes an estimated position
--- anywhere in the chapter for the same place). It carries the time of the last page turn: a
--- cloud write after it drops it (cloud_newer).
function ProgressSync:_keep_unchecked(position, reason)
    if self.verified or not self.moved_at or type(position) ~= "table" then return false end
    local config = self:_config()
    if config.pull_on_open ~= true or config.upload_on_close ~= true then return false end
    local book_id = tostring(position.book_id or self.current_book_id or "")
    if book_id == "" then return false end
    -- On the way to the cloud's position in another chapter file: the reader follows the cloud.
    local jump = self.pending_store.jump
    if type(jump) == "table" and tostring(jump.book_id) == book_id then return false end
    local book = self.get_book(book_id)
    book = type(book) == "table" and book or {}
    local waiting = book.pending_upload_position
    local from = type(waiting) == "table" and waiting or book.agreed_position or book.last_uploaded_position
    if type(from) ~= "table" or PositionMapper.same_position(position, from) then return false end
    local kept = copy(position)
    kept.captured_at = self.moved_at
    self:_persist(book_id, { pending_upload_position = kept, pending_upload_reason = reason })
    log("info", "unchecked progress kept for later:", "book=", book_id, "percent=", tostring(kept.percent))
    return true
end

--- Books with a position waiting to be sent (同步阅读数据 counts them).
function ProgressSync:pending_count()
    local count = 0
    for _id, book in pairs(self.settings:get("books", {})) do
        if type(book) == "table" and type(book.pending_upload_position) == "table" then
            count = count + 1
        end
    end
    return count
end

function ProgressSync:_pending_failed(book_id, err)
    local book = self.get_book(book_id) or {}
    local failures = (tonumber(book.pending_upload_failures) or 0) + 1
    if failures >= PENDING_MAX_FAILURES then
        local patch = copy(CLEAR_PENDING)
        patch.last_sync_error = tostring(err or "upload_failed")
        self:_persist(book_id, patch)
        log("warn", "pending progress given up:", "book=", book_id, "error=", tostring(err))
        return "dropped"
    end
    self:_persist(book_id, { pending_upload_failures = failures, last_sync_error = tostring(err or "upload_failed") })
    log("warn", "pending progress kept:", "book=", book_id, "failures=", failures, "error=", tostring(err))
    return "kept"
end

-- One book: "sent", "dropped" (the cloud is newer or already there, or given up), "kept" or
-- "busy" (a report is running: try again later).
function ProgressSync:_flush_one(book_id)
    local book = self.get_book(book_id)
    local pending = type(book) == "table" and book.pending_upload_position
    if type(pending) ~= "table" then return "dropped" end
    local ok_chapters, chapters = pcall(self.get_chapters, book)
    local remote, fetch_error = self:_fetch_remote(book_id, ok_chapters and chapters or nil)
    if not remote then return self:_pending_failed(book_id, fetch_error or "cloud progress unavailable") end
    local newer = cloud_newer(pending, remote)
    if newer or PositionMapper.same_position(pending, remote) then
        self:_persist(book_id, CLEAR_PENDING)
        log("info", "pending progress dropped:", "book=", book_id,
            "reason=", newer and "cloud_newer" or "already_in_cloud")
        return "dropped"
    end
    local ok, accepted, outcome = pcall(self.upload_position, book_id, copy(pending), 0)
    if ok and accepted then
        local patch = copy(CLEAR_PENDING)
        patch.last_uploaded_position = pending
        patch.last_upload_at = self.now()
        patch.last_sync_error = false
        self:_persist(book_id, patch)
        log("info", "pending progress sent:", "book=", book_id, "percent=", tostring(pending.percent))
        return "sent"
    end
    if ok and type(outcome) == "table" and outcome.error_kind == "busy" then return "busy" end
    return self:_pending_failed(book_id, ok and type(outcome) == "table" and outcome.error or outcome)
end

--- _flush_one through upload_position_async: the cloud position is fetched in the child (check)
--- and the waiting one is sent only when the cloud is older and elsewhere. done(outcome), once:
--- "sent", "dropped", "kept" or "busy".
function ProgressSync:_flush_one_async(book_id, done)
    local ok_book, book = pcall(self.get_book, book_id)
    local pending = ok_book and type(book) == "table" and book.pending_upload_position
    if type(pending) ~= "table" then return done("dropped") end
    UPLOADS_RUNNING[book_id] = true
    local answered = false
    local function answer(accepted, outcome)
        if answered then return end
        answered = true
        UPLOADS_RUNNING[book_id] = nil
        outcome = type(outcome) == "table" and outcome or { error = outcome }
        local verdict
        local ok, err = pcall(function()
            if outcome.skipped == "cloud_newer" or outcome.skipped == "already_in_cloud" then
                self:_persist(book_id, CLEAR_PENDING)
                log("info", "pending progress dropped:", "book=", book_id, "reason=", outcome.skipped)
                verdict = "dropped"
            elseif accepted then
                local patch = copy(CLEAR_PENDING)
                patch.last_uploaded_position = pending
                patch.last_upload_at = self.now()
                patch.last_sync_error = false
                self:_persist(book_id, patch)
                log("info", "pending progress sent:", "book=", book_id, "percent=", tostring(pending.percent))
                verdict = "sent"
            elseif outcome.error_kind == "busy" then
                verdict = "busy"
            else
                verdict = self:_pending_failed(book_id, outcome.error or "upload_failed")
            end
        end)
        if not ok then
            log("warn", "pending progress failed:", "book=", book_id, "error=", tostring(err))
            verdict = "kept"
        end
        done(verdict)
    end
    local ok, err = pcall(self.upload_position_async, book_id, copy(pending), 0, answer, {
        -- In the child: the cloud may have moved on since (another device), or have it already.
        check = function()
            local ok_chapters, chapters = pcall(self.read_chapters or self.get_chapters, book)
            local remote, fetch_error = self:_fetch_remote(book_id, ok_chapters and chapters or nil)
            if not remote then return { error = fetch_error or "cloud progress unavailable" } end
            if cloud_newer(pending, remote) then return { skipped = "cloud_newer" } end
            if PositionMapper.same_position(pending, remote) then return { skipped = "already_in_cloud" } end
            return nil
        end,
    })
    if not ok then answer(false, { error = tostring(err) }) end
end

--- Send again the positions whose upload failed, for every book but the open one (its reading
--- session handles it). on_done({ sent, dropped, kept }). Quiet: nothing is shown.
function ProgressSync:flush_pending(on_done)
    local result = { sent = 0, dropped = 0, kept = 0 }
    local open_book = tostring(self.detect_book() or "")
    local queue = {}
    for book_id, book in pairs(self.settings:get("books", {})) do
        if type(book) == "table" and type(book.pending_upload_position) == "table" then
            -- The open book's reading session sends it; an upload on its way is answered soon.
            if tostring(book_id) == open_book or UPLOADS_RUNNING[tostring(book_id)] then
                result.kept = result.kept + 1
            else
                queue[#queue + 1] = tostring(book_id)
            end
        end
    end
    table.sort(queue)
    -- Positions another account left waiting are never sent with this login.
    if #queue == 0 or self.flushing or not self.is_online() or not AccountData.matches(self.settings) then
        result.kept = result.kept + #queue
        if on_done then on_done(result) end
        return false
    end
    self.flushing = true
    local function finish()
        self.flushing = false
        if on_done then on_done(result) end
    end
    if self.upload_position_async then
        -- One book after the other, each checked and sent from a child process: this runs as the
        -- App appears (and when Wi-Fi is back), where requests made here held it up.
        local index = 0
        local next_book
        next_book = function()
            index = index + 1
            local book_id = queue[index]
            if not book_id then return finish() end
            self:_flush_one_async(book_id, function(outcome)
                if outcome == "busy" then
                    result.kept = result.kept + #queue - index + 1
                    return finish()
                end
                result[outcome] = result[outcome] + 1
                next_book()
            end)
        end
        local started = self.run_online("progress_flush", next_book, { silent_offline = true, background = true })
        if not started then
            result.kept = result.kept + #queue
            finish()
        end
        return started == true
    end
    local started = self.run_online("progress_flush", function()
        for index, book_id in ipairs(queue) do
            local ok, outcome = pcall(self._flush_one, self, book_id)
            if not ok then
                log("warn", "pending progress failed:", "book=", book_id, "error=", tostring(outcome))
                outcome = "kept"
            end
            if outcome == "busy" then
                result.kept = result.kept + #queue - index + 1
                break
            end
            result[outcome] = result[outcome] + 1
        end
        finish()
    end, { silent_offline = true })
    if not started then
        result.kept = result.kept + #queue
        finish()
    end
    return started == true
end

function ProgressSync:_apply_pending_jump(book_id)
    local pending = self.pending_store.jump
    if pending and self.now() - (tonumber(pending.created_at) or 0) > PENDING_JUMP_SECONDS then
        self.pending_store.jump, pending = nil, nil
    end
    if not pending or tostring(pending.book_id) ~= tostring(book_id) then
        return false
    end
    local local_position, _reason, context = self:capture_local()
    local opened = context and context.current_chapter
        and tostring(context.current_chapter.chapterUid or context.current_chapter.chapterId)
            == tostring(pending.chapter_uid)
    -- A file with several chapters (章节版) opened for one of them.
    if context and not opened and context.is_range then
        for _i, uid in ipairs(context.document_chapters or {}) do
            if tostring(uid) == tostring(pending.chapter_uid) then opened = true end
        end
    end
    if not opened then return false end
    self.pending_store.jump = nil
    local jump = pending.jump or { fraction = pending.fraction }
    if pending.remote then
        -- The chapter's source came with its download: locate the cloud position in it now.
        local fresh = self:_jump_for(pending.remote, context.book)
        if fresh.located then
            local target = PositionMapper.remote_to_local(context.chapters, pending.remote, {
                is_full_book = context.is_full_book,
                document_chapters = context.is_range and context.document_chapters or nil,
                current_chapter_uid = uid_of(context.current_chapter),
                within = fresh.within,
            })
            fresh.fraction = target and target.fraction or jump.fraction
            jump = fresh
        end
    end
    local ok, detail = self:_goto(jump, context)
    if not ok then
        self.state = "error"
        trace("open", "pending_jump", "jump_failed")
        self.notify("jump_failed", { error = detail })
        return true
    end
    local precise = detail == "precise"
    trace("open", "pending_jump", "applied", percents(local_position, pending.remote))
    self:_note_own_position()
    self.dirty = false
    self:_mark_verified(
        book_id,
        "remote_chapter_applied",
        local_position,
        pending.remote
    )
    self:_agree(book_id, pending.remote)
    if pending.undo then
        self.notify("remote_applied_undo", {
            position = pending.remote,
            title = chapter_title(context.chapters, pending.chapter_uid),
            undo = function() self:undo_jump(pending.undo) end,
        })
    elseif pending.notify then
        self.notify("remote_applied", { position = pending.remote })
    end
    self.scheduler:scheduleIn(0.15, function()
        local position = self:capture_local()
        if position then
            -- The page shown holds the cloud's place: that is where the reader is.
            position = precise and self:_remember_exact(book_id, position, pending.remote) or position
            self.local_position = position
            self:_persist(book_id, { last_local_position = position })
        end
    end)
    return true
end

function ProgressSync:cancel_pending_jump(reason)
    if not self.pending_store.jump then return false end
    self.pending_store.jump = nil
    self.dirty = false
    self.state = "unverified"
    self:_clear_verified(tostring(reason or "pending_jump_cancelled"))
    return true
end

--- Back to `left`, where this device left the book, in the open file (opened at `opened`): the
--- jump made to a cloud position. The position there, or nil when the file does not hold it.
function ProgressSync:_return_to(left, book_id, opened)
    local context = self.document_context
    if type(context) ~= "table" or context.book_id ~= tostring(book_id) then return nil end
    local jump = self:_jump_for(left, context.book)
    local target = PositionMapper.remote_to_local(context.chapters, left, {
        is_full_book = context.is_full_book,
        document_chapters = context.is_range and context.document_chapters or nil,
        current_chapter_uid = uid_of(context.current_chapter),
        within = jump.within,
    })
    if not target or target.requires_chapter_open then
        log("info", "the place this device left is not in the open file:", "book=", book_id)
        return nil
    end
    jump.within = target.within
    jump.fraction = target.fraction
    local ok, detail = self:_goto(jump, context)
    if not ok then return nil end
    self:_note_own_position()
    local here = self:capture_local()
    if not here then return nil end
    if detail == "precise" then here = self:_remember_exact(book_id, here, left) or here end
    log("info", "opened at another page: back where this device left the book:", "book=", book_id,
        "opened=", tostring(opened and opened.percent), "left=", tostring(left.percent))
    Diagnostics.record("reopen_returned", percents(opened or {}, {}, { left_percent = tonumber(left.percent) }))
    return here
end

function ProgressSync:on_reader_ready()
    self.generation = self.generation + 1
    local generation = self.generation
    -- Opened by the App's 继续阅读: where this device left the book (airead.lib.reopen_note).
    local reopen = ReopenNote.take()
    self.current_book_id = nil
    self.local_position = nil
    self.remote_position = nil
    self.document_context = nil
    self.verified = false
    self.dirty = false
    self.moved_at, self.moved_during_check = nil, false
    self.own_xpointer, self.own_fraction = nil, nil
    self.state = "waiting"
    trace("open", "scheduled")

    self.scheduler:scheduleIn(OPEN_DELAY_SECONDS, function()
        if generation ~= self.generation then return end
        local book_id = self.detect_book()
        if not book_id or is_mp_book(book_id) then
            self.state = "unsupported"
            trace("open", "skipped", book_id and "mp_book" or "not_weread")
            return
        end
        book_id = tostring(book_id)
        self.current_book_id = book_id
        if self:_apply_pending_jump(book_id) then return end

        local local_position, reason = self:capture_local()
        if not local_position then
            self.state = "unsafe"
            log("warn", "local position unavailable:", tostring(reason))
            trace("open", "skipped", error_code(reason))
            return
        end
        -- Opened to go on where this device left the book, but at another page: that page was
        -- not read here (KOReader's saved page in a file that changed). Back there first.
        if reopen and reopen.book_id == book_id and not self.moved_at
            and not PositionMapper.same_place(local_position, reopen.position) then
            local_position = self:_return_to(reopen.position, book_id, local_position) or local_position
        end
        self.local_position = local_position
        self:_persist(book_id, { last_local_position = local_position })
        if self:_config().pull_on_open ~= true then
            self.state = "unverified"
            trace("open", "skipped", "pull_off")
            return
        end
        self:_pull({ manual = false, trigger = "open" })
    end)
end

--- After a jump of ours the reader is where we put it: that page is not the reader moving.
function ProgressSync:_note_own_position()
    self.own_xpointer, self.own_fraction = nil, nil
    local document = self.get_document()
    if document and type(document.getXPointer) == "function" then
        local ok, xpointer = pcall(document.getXPointer, document)
        if ok and type(xpointer) == "string" then self.own_xpointer = xpointer end
    end
    if not self.own_xpointer then self.own_fraction = self:_local_fraction() end
end

function ProgressSync:_is_own_position(xpointer)
    if xpointer and self.own_xpointer then return xpointer == self.own_xpointer end
    local fraction = self.own_fraction and self:_local_fraction()
    return fraction ~= nil and math.abs(fraction - self.own_fraction) < 1e-6
end

--- The reader went to another page (not where a jump of ours put it).
function ProgressSync:reader_moved()
    self.moved_at = self.now()
    self.moved_during_check = true
end

function ProgressSync:on_page_update()
    if not self.current_book_id then return end
    -- A page turn only has to be noticed: compare the page position; the page text is read
    -- when a position is needed (reports, suspend, close, sync).
    local known = self.local_position and self.local_position.xpointer
    local document = known and self.get_document()
    if document and type(document.getXPointer) == "function" then
        local ok, xpointer = pcall(document.getXPointer, document)
        if ok and type(xpointer) == "string" then
            if xpointer ~= known then
                self.dirty = true
                if not self:_is_own_position(xpointer) then self:reader_moved() end
            end
            return
        end
    end
    local position = self:capture_local()
    if not position then return end
    if self.local_position
        and not PositionMapper.same_position(position, self.local_position) then
        self.dirty = true
        if not self:_is_own_position(nil) then self:reader_moved() end
    end
    self.local_position = position
end

function ProgressSync:on_close_document()
    local position = self:capture_local() or self.local_position
    -- Where the book was left (the shelf shows it as the reading progress), and when this
    -- device last moved in it (which side read later when both moved).
    if type(position) == "table" and (position.book_id or self.current_book_id) then
        self:_persist(position.book_id or self.current_book_id, {
            last_local_position = position,
            local_changed_at = self.moved_at or nil,
        })
    end
    if position and self.verified
        and self:_config().upload_on_close == true then
        if not self.local_position
            or not PositionMapper.same_position(position, self.local_position) then
            self.dirty = true
        end
        if self.dirty then
            -- Started now, the upload's process would take the CPU from showing the App or the
            -- file browser (a Kindle has one core): it waits until that has been painted.
            self:_upload_snapshot(position, "document_close", false, { after_next_paint = true })
        end
    elseif position then
        self:_keep_unchecked(position, "document_close")
    end
    self.generation = self.generation + 1
    self.current_book_id = nil
    self.verified = false
    self.local_position = nil
    self.remote_position = nil
    self.document_context = nil
    self.streams = nil
end

function ProgressSync:on_suspend()
    self.suspended_at = self.now()
    if self.moved_at and self.current_book_id then
        self:_persist(self.current_book_id, { local_changed_at = self.moved_at })
    end
    local position = self:capture_local() or self.local_position
    if position and self.local_position
        and not PositionMapper.same_position(position, self.local_position) then
        self.dirty = true
    end
    if position and self.verified and self.dirty
        and self:_config().upload_on_close == true then
        self:_upload_snapshot(position, "suspend", false)
    elseif position then
        self:_keep_unchecked(position, "suspend")
    end
end

function ProgressSync:on_resume()
    local slept = self.suspended_at and self.now() - self.suspended_at or 0
    self.suspended_at = nil
    if slept >= RESUME_RECHECK_SECONDS
        and self:_config().pull_on_open == true then
        -- Checked again as on opening: pages turned before the sleep are not reading here since
        -- the check (another device may have read on meanwhile). Their time was kept on suspend
        -- (local_changed_at) for the comparison.
        self.moved_at = nil
        self:_clear_verified("resume_recheck")
        self:_pull({ manual = false, trigger = "resume" })
    end
end

function ProgressSync:sync_now()
    return self:_pull({ manual = true })
end

--- The network is back: an open book whose check on opening could not run (offline, retries
-- used up) is checked now. true when a check started.
function ProgressSync:recheck_if_unverified()
    if not self.current_book_id or self.verified or self.pulling then return false end
    if self:_config().pull_on_open ~= true then return false end
    return self:_pull({ manual = false, trigger = "network" }) == true
end

function ProgressSync:position_for_report(book_id)
    local current = self.detect_book()
    if not current or tostring(current) ~= tostring(book_id)
        or is_mp_book(book_id) then
        return nil, nil, false
    end
    if not self.verified then
        return nil, "progress_unverified", true
    end
    local position, reason = self:capture_local()
    if not position then
        return nil, reason or "position_unavailable", true
    end
    if self.local_position
        and not PositionMapper.same_position(position, self.local_position) then
        self.dirty = true
    end
    self.local_position = position
    -- Until the reader moves, reading time goes out with the cloud position as it is: the
    -- page top here is rarely the exact place another device saved.
    local remote = self.remote_position
    if not self.dirty and type(remote) == "table" and remote.chapter_uid ~= nil
        and remote.has_chapter_offset ~= false then
        return {
            book_id = tostring(book_id),
            chapter_uid = remote.chapter_uid,
            chapter_idx = remote.chapter_idx,
            chapter_offset = remote.chapter_offset,
            percent = math.floor(tonumber(remote.cloud_percent or remote.percent) or 0),
            summary = remote.summary or "",
            captured_at = self.now(),
            echo = true,
        }, nil, true
    end
    return position, nil, true
end

function ProgressSync:status()
    return {
        state = self.state,
        book_id = self.current_book_id,
        verified = self.verified,
        dirty = self.dirty,
        pulling = self.pulling == true,
        uploading = self.uploading == true,
        local_position = copy(self.local_position),
        remote_position = copy(self.remote_position),
    }
end

return ProgressSync
