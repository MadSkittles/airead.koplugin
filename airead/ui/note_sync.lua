--[[--
Sync of local notes to WeRead (plugin mixin), closed-source style: 划线 and 写想法 made in
a WeRead book are saved in KOReader at once and queued for WeRead; deleting a synced
highlight removes it there too; likes and comments on friends' thoughts are queued the
same way. The queue (airead.lib.write_queue) survives offline periods and restarts.
WeRead's -2041 (captcha) pauses every write until the book is reopened.

Ranges come from the chapter source the downloader caches (annotation store "original"),
located with airead.lib.app.range_locator. Remote ids are kept in the annotation store
(kind "remote_bookmark", keyed by the local highlight).
]]

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local AccountData = require("airead.lib.account_data")
local Locator = require("airead.lib.app.range_locator")
local NotesModel = require("airead.lib.app.notes_model")
local WriteModel = require("airead.lib.app.write_model")
local PluginUtil = require("airead.lib.plugin_util")
local logger = require("airead.lib.logger")

local _ = PluginUtil.tr

local M = {}

local FLUSH_DELAY = 0.2

--- Stable key of a local highlight or page bookmark (KOReader keeps datetime and the
-- position for its lifetime).
function M.localId(item)
    return tostring(item and item.datetime or "") .. "|" .. tostring(item and (item.pos0 or item.page) or "")
end

function M:weReadAnnotationStore()
    if not self._weread_store then
        self._weread_store = require("airead.lib.annotation_store"):new(self.settings)
    end
    return self._weread_store
end

function M:weReadWriteQueue()
    if not self._write_queue then
        self._write_queue = require("airead.lib.write_queue"):new(self:weReadAnnotationStore())
    end
    return self._write_queue
end

function M:weReadPositionHint(pos0)
    local doc = self.ui and self.ui.document
    if not doc or not doc.getPageFromXPointer then return nil end
    local ok, page = pcall(doc.getPageFromXPointer, doc, pos0)
    local count = doc:getPageCount()
    if ok and page and count and count > 1 then return (page - 1) / (count - 1) end
    return nil
end

--- WeRead range of `text` (selected at pos0) in the open chapter, or nil.
function M:weReadSelectionRange(text, pos0)
    local book_id = self._chrome_book_id
    local uid = self.chromeChapterUid and self:chromeChapterUid()
    if not (book_id and uid) then return nil end
    local ok, spans = pcall(function()
        return self:weReadAnnotationStore():get(tostring(book_id), "original", tostring(uid))
    end)
    if not ok or type(spans) ~= "table" then return nil end
    local found = Locator.locate(spans, text, self:weReadPositionHint(pos0))
    return found and found.range or nil
end

-- Books with queued writes (a small id set in settings, for 同步阅读数据).
function M:markWeReadPendingBook(book_id, pending)
    local books = self.settings:get("pending_write_books", {})
    books = type(books) == "table" and books or {}
    if (books[book_id] == true) == (pending == true) then return end
    books[book_id] = pending and true or nil
    self.settings:set("pending_write_books", books)
    self.settings:flush()
end

function M:queueWeReadWrite(op)
    local book_id = self._chrome_book_id
    if not book_id then return nil end
    local id = self:weReadWriteQueue():enqueue(tostring(book_id), op)
    self:markWeReadPendingBook(tostring(book_id), true)
    self:flushWeReadWrites(book_id)
    return id
end

--- { total, notes (划线/想法), bookmarks (书签), interactions (点赞/评论), books, last_sync }
-- over all books. 读完 only counts in the total.
function M:weReadPendingSummary()
    local summary = { total = 0, notes = 0, bookmarks = 0, interactions = 0, books = 0,
        last_sync = self.settings:get("last_write_sync", nil) }
    local books = self.settings:get("pending_write_books", {})
    for book_id in pairs(type(books) == "table" and books or {}) do
        local ok, pending = pcall(function() return self:weReadWriteQueue():pending(book_id) end)
        if ok and #pending > 0 then
            summary.books = summary.books + 1
            for _i, op in ipairs(pending) do
                summary.total = summary.total + 1
                if op.type == "like_review" or op.type == "comment_review" then
                    summary.interactions = summary.interactions + 1
                elseif op.type == "add_bookmark" and type(op.payload) == "table" and op.payload.type == 0 then
                    summary.bookmarks = summary.bookmarks + 1
                elseif op.type ~= "mark_finished" then
                    summary.notes = summary.notes + 1
                end
            end
        end
    end
    return summary
end

--- 立即同步: send the queued writes of every book; on_report(book_id, report) after each.
function M:syncAllWeReadWrites(on_report)
    local books = self.settings:get("pending_write_books", {})
    for book_id in pairs(type(books) == "table" and books or {}) do
        self:flushWeReadWrites(book_id, function(report) if on_report then on_report(book_id, report) end end)
    end
end

--- A queued write whose answer was lost (airead.lib.write_queue): the cloud's copy of it as a
--- response ({ bookmarkId } / { reviewId }), nil when it is not there or cannot be told. Raises
--- on network errors (the queue then waits).
function M:weReadCloudCopy(book_id, op)
    if not self.settings:is_api_configured() then return nil end
    local payload = type(op) == "table" and op.payload or {}
    if op.type == "add_bookmark" then
        local marks = self.client:gateway("/book/bookmarklist", { bookId = tostring(book_id) })
        for _i, mark in ipairs(type(marks) == "table" and marks.updated or {}) do
            if tostring(mark.chapterUid) == tostring(payload.chapterUid) and mark.range == payload.range then
                return { bookmarkId = mark.bookmarkId }
            end
        end
    elseif op.type == "add_review" then
        local mine = self.client:gateway("/review/list/mine", { bookid = tostring(book_id), count = 100 })
        for _i, entry in ipairs(type(mine) == "table" and mine.reviews or {}) do
            local review = type(entry) == "table" and (entry.review or entry) or {}
            if tostring(review.chapterUid) == tostring(payload.chapterUid) and review.range == payload.range
                and (review.content or "") == (payload.content or "") then
                return { reviewId = review.reviewId }
            end
        end
    end
    return nil
end

--- Send queued writes of the book (when online, logged in and not paused).
function M:flushWeReadWrites(book_id, on_report)
    book_id = book_id and tostring(book_id) or (self._chrome_book_id and tostring(self._chrome_book_id))
    if not book_id or self._weread_writes_paused then return end
    if not (self.settings:is_cookie_configured() and self:isNetworkConnected()) then return end
    UIManager:scheduleIn(FLUSH_DELAY, function()
        if self._weread_writes_paused then return end
        -- Writes another account left waiting are never sent with this login.
        if not AccountData.matches(self.settings) then return end
        local store = self:weReadAnnotationStore()
        local report = self:weReadWriteQueue():flush(book_id, function(op)
            if op.type == "edit_review" then return self:sendWeReadThoughtEdit(book_id, op) end
            return self.client:web_write(WriteModel.path(op.type), op.payload)
        end, function(op)
            -- The answer was lost last time: not sent twice when WeRead already has it.
            return self:weReadCloudCopy(book_id, op)
        end)
        local kept_local = false
        for _i, done in ipairs(report.done) do
            local op, response = done.op, done.response or {}
            if op.type == "add_bookmark" and op.local_id and response.bookmarkId then
                store:put(book_id, "remote_bookmark", op.local_id, response.bookmarkId)
            elseif op.type == "add_review" and op.local_id and response.reviewId then
                store:put(book_id, "remote_review", op.local_id, response.reviewId)
                self:rememberWeReadThoughtText(book_id, op.local_id, op.payload.content)
            elseif op.type == "mark_finished" and type(op.payload) == "table" then
                self:confirmWeReadFinished(book_id, op.payload.finishInfo == 1)
            elseif op.type == "edit_review" and op.local_id then
                if response.skipped == "gone" then
                    -- Deleted in the WeRead app: later edits of the note stay on this device.
                    store:write(book_id, { { kind = "remote_review", key = op.local_id } })
                end
                if response.skipped == nil or response.skipped == "same" then
                    self:rememberWeReadThoughtText(book_id, op.local_id, op.payload.content)
                else
                    kept_local = true
                    logger.info("thought edit kept on this device:", tostring(response.skipped))
                end
            end
        end
        if kept_local then
            require("airead.ui.app.widgets").toast(
                _("This thought was changed in the WeRead app, so your edit stays on this device only."))
        end
        for _i, op in ipairs(report.failed) do
            logger.warn("WeRead write dropped:", tostring(op.type), tostring(op.last_error))
        end
        if not report.stopped then
            self.settings:set("last_write_sync", os.time())
            self.settings:flush()
        end
        if #self:weReadWriteQueue():pending(book_id) == 0 then self:markWeReadPendingBook(book_id, false) end
        if report.stopped == "captcha" then
            self._weread_writes_paused = true
            self:showInfo(_("WeRead asks for a verification, so syncing is paused. Open weread.qq.com in a browser, pass the check, then reopen the book."))
        end
        if on_report then on_report(report) end
    end)
end

--- 读完 reached WeRead: the change made here no longer shows on its own (unless it was changed
--- again meanwhile), and the cached shelf shows WeRead's new state until the next refresh.
function M:confirmWeReadFinished(book_id, finished)
    local books = self.settings:get("books", {})
    local record = type(books) == "table" and books[book_id] or nil
    if type(record) == "table" and record.finish_changed_at and record.finish_reading == finished then
        record.finish_changed_at = nil
        self.settings:set("books", books)
        self.settings:flush()
    end
    local value = finished and 1 or 0
    local db = self.library_db
    local shelf = db and db:getShelf() or nil
    if type(shelf) == "table" then
        local changed = false
        for _i, book in ipairs(shelf) do
            if tostring(book.bookId or book.book_id or "") == book_id and book.finishReading ~= value then
                book.finishReading, changed = value, true
            end
        end
        if changed then db:cacheShelf(shelf, db:getShelfArchives()) end
    end
    for _i, book in ipairs(self.app_shelf_snapshot and self.app_shelf_snapshot.books or {}) do
        if tostring(book.bookId or book.book_id or "") == book_id then book.finishReading = value end
    end
end

-- /web/review/single answers this for a thought that is not there any more (verified on a
-- real account: written, deleted, read again).
local REVIEW_GONE = -2031

--- The text WeRead has for the thought of local note `id` (to tell edits made elsewhere).
function M:rememberWeReadThoughtText(book_id, id, text)
    local store = self:weReadAnnotationStore()
    local meta = store:get(book_id, "thought_meta", id)
    meta = type(meta) == "table" and meta or {}
    meta.synced = text
    store:put(book_id, "thought_meta", id, meta)
end

--- An edit of a synced thought, sent only over the cloud's current copy
--- (airead.lib.app.write_model.thought_edit): with WeRead's visibility, and not at all when the
--- thought was deleted, edited or given pictures in the WeRead app (answered as a success with
--- `skipped`, so the queue moves on). Raises while the copy cannot be read (the queue waits).
function M:sendWeReadThoughtEdit(book_id, op)
    -- "write not sent" (airead.lib.net_errors): held back here, so certainly not on WeRead.
    local ok, answer = pcall(self.client.get_review, self.client, op.payload.reviewId)
    if not ok then
        error("write not sent: its WeRead copy could not be read (" .. tostring(answer) .. ")", 0)
    end
    local code = type(answer) == "table" and tonumber(answer.errCode or answer.errcode) or nil
    if code == -2041 then return answer end -- a verification demand: every write stops
    if code and code ~= 0 and code ~= REVIEW_GONE then
        error("write not sent: its WeRead copy could not be read (errCode " .. tostring(code) .. ")", 0)
    end
    local meta = self:weReadAnnotationStore():get(book_id, "thought_meta", op.local_id)
    local edit, why = WriteModel.thought_edit(answer, op.payload, type(meta) == "table" and meta.synced or nil)
    if not edit then return { succ = 1, skipped = why } end
    return self.client:web_write(WriteModel.path(op.type), edit)
end

--- Queue 划线 for the local annotation at `index`. false when it stays local only.
function M:syncWeReadHighlight(index)
    local item = self.ui.annotation.annotations[index]
    if not item or not self._chrome_book_id then return false end
    local range = self:weReadSelectionRange(item.text, item.pos0)
    if not range then
        require("airead.ui.app.widgets").toast(_("Highlight saved on this device only"))
        return false
    end
    local book = self.chromeBook and self:chromeBook() or nil
    self:queueWeReadWrite({
        type = "add_bookmark",
        local_id = M.localId(item),
        payload = WriteModel.bookmark_payload{
            book_id = self._chrome_book_id,
            chapter_uid = self:chromeChapterUid(),
            chapter_idx = self.chromeChapterIdx and self:chromeChapterIdx() or 0,
            book_version = book and book.version,
            range = range,
            text = item.text,
            drawer = item.drawer,
        },
    })
    return true
end

--- Queue a 页书签 for `item` (a KOReader page bookmark) whose page starts with page_text.
function M:syncWeReadPageBookmark(item, page_text)
    if not item or not self._chrome_book_id or type(page_text) ~= "string" then return false end
    -- The page's first characters locate its start in the chapter source.
    local index, seen = 1, 0
    while index <= #page_text and seen < 24 do
        local byte = page_text:byte(index)
        index = index + (byte < 128 and 1 or byte < 224 and 2 or byte < 240 and 3 or 4)
        seen = seen + 1
    end
    local probe = page_text:sub(1, index - 1)
    local range = self:weReadSelectionRange(probe, item.page)
    if not range then
        require("airead.ui.app.widgets").toast(_("Bookmark saved on this device only"))
        return false
    end
    local book = self.chromeBook and self:chromeBook() or nil
    self:queueWeReadWrite({
        type = "add_bookmark",
        local_id = M.localId(item),
        payload = WriteModel.page_bookmark_payload{
            book_id = self._chrome_book_id,
            chapter_uid = self:chromeChapterUid(),
            chapter_idx = self.chromeChapterIdx and self:chromeChapterIdx() or 0,
            book_version = book and book.version,
            start = tonumber(range:match("^(%d+)")),
            text = page_text,
        },
    })
    return true
end

--- 读完 (true) or 取消读完 (false) for the open book.
function M:markWeReadFinished(finished)
    if not self._chrome_book_id then return nil end
    return self:queueWeReadWrite({
        type = "mark_finished", payload = WriteModel.finish_payload(self._chrome_book_id, finished),
    })
end

--- A local highlight, page bookmark or thought was deleted: remove it on WeRead too, or
-- just drop it from the queue when it was never sent.
function M:onAiReadHighlightDeleted(item)
    local book_id = self._chrome_book_id and tostring(self._chrome_book_id)
    if not book_id or not item then return end
    local id = M.localId(item)
    local queue = self:weReadWriteQueue()
    for _i, op in ipairs(queue:pending(book_id)) do
        if (op.type == "add_bookmark" or op.type == "add_review") and op.local_id == id then
            queue:remove(book_id, op.id)
        end
    end
    local store = self:weReadAnnotationStore()
    local remote = store:get(book_id, "remote_bookmark", id)
    if remote then
        store:write(book_id, { { kind = "remote_bookmark", key = id } })
        self:queueWeReadWrite({ type = "remove_bookmark", payload = { bookmarkId = remote }, local_id = id })
    end
    self:deleteWeReadThought(book_id, id)
end

--- Queue the deletion of the synced thought of local note `id` (a public thought would
-- otherwise stay visible to others).
function M:deleteWeReadThought(book_id, id)
    local store = self:weReadAnnotationStore()
    local review = store:get(book_id, "remote_review", id)
    if not review then return end
    store:write(book_id, { { kind = "remote_review", key = id }, { kind = "thought_meta", key = id } })
    self:queueWeReadWrite({ type = "delete_review", payload = { reviewId = review }, local_id = id })
end

--- The note of a local highlight was edited or removed: edit or delete the synced thought
-- (or change / drop it while still queued). Notes that never were a WeRead thought stay local.
function M:onAiReadNoteChanged(item)
    local book_id = self._chrome_book_id and tostring(self._chrome_book_id)
    if not book_id or not item then return end
    local id = M.localId(item)
    local note = type(item.note) == "string" and item.note:match("%S") and item.note or nil
    local queue = self:weReadWriteQueue()
    for _i, op in ipairs(queue:pending(book_id)) do
        if op.type == "add_review" and op.local_id == id then
            if note then
                queue:update(book_id, op.id, function(queued) queued.payload.content = note end)
            else
                queue:remove(book_id, op.id)
            end
            return
        end
    end
    if not note then return self:deleteWeReadThought(book_id, id) end
    local store = self:weReadAnnotationStore()
    local review = store:get(book_id, "remote_review", id)
    if not review then return end
    local meta = store:get(book_id, "thought_meta", id)
    local cookies = self.settings:get("cookies", {})
    self:queueWeReadWrite({
        type = "edit_review",
        local_id = id,
        payload = WriteModel.review_edit_payload{
            review_id = review,
            book_id = book_id,
            content = note,
            -- Unknown visibility stays private (写想法 defaults to 私密).
            private = not (type(meta) == "table" and meta.private == false),
            vid = type(cookies) == "table" and cookies.wr_vid or nil,
        },
    })
end

--- Queue 写想法 for the local annotation at `index` with its note.
function M:syncWeReadThought(index, content, private)
    local item = self.ui.annotation.annotations[index]
    if not item or not self._chrome_book_id then return false end
    -- Remember the visibility for the 笔记 page (私密想法 / 公开想法).
    pcall(function()
        self:weReadAnnotationStore():put(tostring(self._chrome_book_id), "thought_meta", M.localId(item),
            { private = private and true or false })
    end)
    local range = self:weReadSelectionRange(item.text, item.pos0)
    if not range then
        require("airead.ui.app.widgets").toast(_("Thought saved on this device only"))
        return false
    end
    self:queueWeReadWrite({
        type = "add_review",
        local_id = M.localId(item),
        payload = WriteModel.review_payload{
            book_id = self._chrome_book_id,
            chapter_uid = self:chromeChapterUid(),
            range = range,
            abstract = item.text,
            content = content,
            private = private,
        },
    })
    return true
end

------------------------------------------------------------------------------
-- 笔记 page

-- Notes made in the WeRead app (read-only, official gateway): asked at most this often per
-- book, kept per book in the account's database ("my_notes:<book id>") for offline use.
local CLOUD_NOTES_EVERY = 60
local cloud_notes_asked = {}
-- A tap on a note in another chapter file: its chapter opens, then the passage is looked for.
local pending_note_jump

local function cloud_key(book_id) return "my_notes:" .. tostring(book_id) end

local function clock(self)
    return type(self.now) == "function" and self.now() or os.time()
end

-- What the 笔记 page needs of the two answers, so the kept copy stays small.
local function slim_marks(response)
    local out = { updated = {}, chapters = {} }
    for _i, mark in ipairs(type(response) == "table" and type(response.updated) == "table" and response.updated or {}) do
        out.updated[#out.updated + 1] = { chapterUid = mark.chapterUid, chapterIdx = mark.chapterIdx,
            markText = mark.markText, range = mark.range, bookmarkId = mark.bookmarkId }
    end
    for _i, chapter in ipairs(type(response) == "table" and type(response.chapters) == "table" and response.chapters or {}) do
        out.chapters[#out.chapters + 1] = { chapterUid = chapter.chapterUid, chapterIdx = chapter.chapterIdx,
            title = chapter.title }
    end
    return out
end

local function slim_reviews(response)
    local out = { reviews = {} }
    for _i, entry in ipairs(type(response) == "table" and type(response.reviews) == "table" and response.reviews or {}) do
        local review = type(entry) == "table" and (entry.review or entry) or {}
        if review.abstract and review.chapterUid then
            out.reviews[#out.reviews + 1] = { review = { reviewId = review.reviewId, content = review.content,
                abstract = review.abstract, chapterUid = review.chapterUid, range = review.range,
                isPrivate = review.isPrivate, chapterName = review.chapterName } }
        end
    end
    return out
end

function M:weReadNoteRows(only_bookmarks)
    local book_id = self._chrome_book_id and tostring(self._chrome_book_id)
    local meta = {}
    if book_id then
        local ok, list = pcall(function() return self:weReadAnnotationStore():list(book_id, "thought_meta") end)
        if ok and type(list) == "table" then meta = list end
    end
    local rows = NotesModel.items(self.ui.annotation and self.ui.annotation.annotations, {
        only_bookmarks = only_bookmarks,
        privacy = function(id) return type(meta[id]) == "table" and meta[id].private or nil end,
    })
    local kept = not only_bookmarks and book_id and self.library_db and self.library_db:getShelfExtra(cloud_key(book_id))
    if type(kept) ~= "table" then return rows end
    local book = self.chromeBook and self:chromeBook() or nil
    local chapters = book and self.ensureChaptersLoaded and self:ensureChaptersLoaded(book) or nil
    chapters = type(chapters) == "table" and chapters or {}
    local cloud = NotesModel.cloud_rows(kept.marks, kept.reviews, chapters)
    if #cloud == 0 then return rows end
    local titles = {}
    for _i, chapter in ipairs(chapters) do titles[#titles + 1] = chapter.title end
    return NotesModel.merge(rows, cloud, titles)
end

--- Fetch the open book's notes made in the WeRead app (at most once a minute), then on_done()
-- once they are kept. Quiet offline and without the API key; the kept ones stay listed.
function M:weReadNotesRefresh(on_done)
    local book_id = self._chrome_book_id and tostring(self._chrome_book_id)
    if not book_id or not self.library_db or not self.settings:is_api_configured() then return false end
    local now = clock(self)
    if (cloud_notes_asked[book_id] or -math.huge) + CLOUD_NOTES_EVERY > now then return false end
    cloud_notes_asked[book_id] = now
    return self:runOnlineTask(_("Notes"), function()
        local ok_marks, marks = pcall(self.client.gateway, self.client, "/book/bookmarklist", { bookId = book_id })
        local ok_reviews, reviews = pcall(self.client.gateway, self.client, "/review/list/mine",
            { bookid = book_id, count = 100 })
        if not ok_marks then logger.warn("my underlines unavailable:", PluginUtil.log_error(marks)) end
        if not ok_reviews then logger.warn("my thoughts unavailable:", PluginUtil.log_error(reviews)) end
        if not (ok_marks or ok_reviews) then return end
        local kept = self.library_db:getShelfExtra(cloud_key(book_id))
        kept = type(kept) == "table" and kept or {}
        self.library_db:cacheShelfExtra(cloud_key(book_id), {
            fetched_at = now,
            marks = ok_marks and slim_marks(marks) or kept.marks,
            reviews = ok_reviews and slim_reviews(reviews) or kept.reviews,
        })
        if on_done then on_done() end
    end, nil, { silent_offline = true }) ~= false
end

-- Go to a passage found by airead.lib.reader_anchor; the reader moved there on purpose (the
-- progress sync then keeps it there).
local function go_to_found(self, found, keep_way_back)
    logger.info("note passage found:", "how=", tostring(found.how))
    if keep_way_back and self.ui.link then self.ui.link:addCurrentLocationToStack() end
    if found.xpointer then
        self.ui:handleEvent(Event:new("GotoXPointer", found.xpointer, found.xpointer))
    elseif found.percent then
        self.ui:handleEvent(Event:new("GotoPercent", found.percent))
    end
    if self.progress_sync then self.progress_sync.moved_at = os.time() end
end

local function find_note(self, target)
    local _position, _reason, context = self.progress_sync:capture_local()
    local search = {}
    for key, value in pairs(target) do search[key] = value end
    search.document_chapters = context and context.document_chapters
    return require("airead.lib.reader_anchor").find(self.ui.document, search)
end

--- A note made in the WeRead app: its passage in its chapter; a chapter kept in another file is
-- opened first and the passage looked for once it is open.
function M:jumpToCloudNote(row)
    local target = { chapter_uid = tostring(row.chapter_uid), text = row.anchor, within = 0 }
    local found, why = find_note(self, target)
    if found then
        go_to_found(self, found, true)
        return true
    end
    if why ~= "chapter_not_in_document" then return false end
    local book = self.chromeBook and self:chromeBook() or nil
    for _i, chapter in ipairs(book and self:ensureChaptersLoaded(book) or {}) do
        if tostring(chapter.chapterUid or chapter.chapterId) == target.chapter_uid then
            pending_note_jump = { book_id = tostring(self._chrome_book_id), target = target, created_at = os.time() }
            self:openChapter(book, chapter)
            return true
        end
    end
    return false
end

--- After a chapter opened for a note: find the passage there, before the progress sync's own
-- check on opening (which then sees that the reader moved).
function M:onCloudNoteReaderReady()
    local pending = pending_note_jump
    pending_note_jump = nil
    if not pending or os.time() - pending.created_at > 120 then return end
    UIManager:scheduleIn(0.2, function()
        local book_id = self.detectWeReadBook and self:detectWeReadBook() or self._chrome_book_id
        if tostring(book_id or "") ~= pending.book_id or not self.ui.document then return end
        local found = find_note(self, pending.target)
        if found then go_to_found(self, found, false) end
    end)
end

function M:weReadNotesHeader()
    local book = self.chromeBook and self:chromeBook() or nil
    local state = self.chromeState and self:chromeState() or {}
    local title = book and book.title or (self.ui.doc_props and self.ui.doc_props.display_title) or ""
    return {
        title = title,
        -- This device's notes and those made in the WeRead app.
        stats = NotesModel.stats(state.percent_text or "0%", #self:weReadNoteRows(false), state.reading_minutes, _),
    }
end

--- Jump to a note; KOReader's location history lets 「‹ 返回原进度」 bring the reader back.
function M:jumpToWeReadNote(shell, row)
    if shell then shell:close() end
    if row and row.cloud then return self:jumpToCloudNote(row) end
    if not row or not row.position then return end
    if self.ui.link then self.ui.link:addCurrentLocationToStack() end
    if self.ui.rolling then
        self.ui:handleEvent(Event:new("GotoXPointer", row.position, row.position))
    else
        self.ui:handleEvent(Event:new("GotoPage", row.position))
    end
end

function M:showWeReadNotes()
    return self:chromeShowPage(require("airead.ui.app.notes_page"):new(self))
end

------------------------------------------------------------------------------
-- Likes and comments

function M:likeWeReadThought(review_id, like)
    return self:queueWeReadWrite({
        type = "like_review", payload = { reviewId = review_id, isUnlike = not like },
    })
end

function M:commentWeReadThought(review_id, content)
    return self:queueWeReadWrite({
        type = "comment_review", payload = { reviewId = review_id, content = content },
    })
end

return M
