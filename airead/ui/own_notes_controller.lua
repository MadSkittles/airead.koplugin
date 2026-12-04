--[[--
Your notes made in the WeRead app, in the text (plugin mixin; airead.lib.own_notes). They are
fetched in the background process now and then (the copy the 笔记 page lists too), matched in
the reader for the chapters around it like the other readers' underlines (the automatic work
of airead.ui.annotation_sync_controller asks here once its own work is done), and drawn in the
own style by airead.ui.xpointer_overlay. The ones this file's own KOReader highlights were
uploaded as are left to KOReader. A tap shows your thoughts first.
]]

local UIManager = require("ui/uimanager")
local OwnNotes = require("airead.lib.own_notes")
local PluginUtil = require("airead.lib.plugin_util")
local logger = require("airead.lib.logger")
local _ = PluginUtil.tr

local M = {}

-- Fetched again after this long (per book, in this KOReader session).
local REFRESH_SECONDS = 600
local fetched_at = {}

local function kept_key(book_id) return "my_notes:" .. tostring(book_id) end

--- The kept copy of your notes of `book_id` ({ fetched_at, marks, reviews }), or nil.
function M:ownNotesKept(book_id)
    local kept = self.library_db and self.library_db:getShelfExtra(kept_key(book_id))
    return type(kept) == "table" and kept or nil
end

-- The ids (bookmarkId / reviewId) this file's KOReader highlights were uploaded as.
function M:_ownNotesSkip(store, book_id)
    local skip = {}
    local annotations = self.ui and self.ui.annotation and self.ui.annotation.annotations
    if type(annotations) ~= "table" or #annotations == 0 then return skip end
    local marks = store:list(book_id, "remote_bookmark")
    local reviews = store:list(book_id, "remote_review")
    for _i, item in ipairs(annotations) do
        local id = OwnNotes.local_id(item)
        if marks[id] then skip[tostring(marks[id])] = true end
        if reviews[id] then skip[tostring(reviews[id])] = true end
    end
    return skip
end

-- Fetched here, or by the 笔记 page (which keeps the same copy), within REFRESH_SECONDS: not due.
function M:_ownNotesDue(book_id)
    local kept = self:ownNotesKept(book_id)
    local last = math.max(fetched_at[tostring(book_id)] or 0, kept and tonumber(kept.fetched_at) or 0)
    return os.time() - last >= REFRESH_SECONDS
end

-- An own-notes job ended (the book's annotation job slot is free): a job asked for meanwhile
-- runs, else the automatic work goes on (`reason`) or is asked again if it was wanted.
function M:_ownNotesJobEnded(reason)
    local pending = self._annotation_pending_prefetch
    self._annotation_pending_prefetch = nil
    if pending and self._runAnnotationJob then
        self:_runAnnotationJob(pending.context, pending.options)
        return
    end
    local wanted = self._annotation_auto_wanted
    self._annotation_auto_wanted = nil
    if reason or wanted then self:scheduleAutomaticAnnotations(reason or "waited", 0.5) end
end

--- Fetch your notes of `book_id` in the background process and keep them; on_done(ok) after,
--- then the automatic work goes on (the text follows). It is the book's annotation job
--- meanwhile (one at a time). False when it could not start: another job, or the background
--- process busy (it never waits there: a download waiting in it would be pushed out) or
--- unable to start (then it waits like a failed fetch).
function M:fetchOwnNotes(book_id, on_done)
    local worker = self.prefetch_worker
    if self._external_annotation_sync or not worker or not worker:available() or worker:busy()
        or not self.library_db then
        return false
    end
    book_id = tostring(book_id)
    -- A failed fetch waits like a done one; a cancelled one (the book closed, the device
    -- asleep) is not a fetch.
    local fetched_before = fetched_at[book_id]
    fetched_at[book_id] = os.time()
    local request = { context = { book_id = book_id }, session = self._reader_session_gen,
        automatic = true, own_notes = true, starting = true }
    self._external_annotation_sync = request
    local client = self.client
    local started, handle = worker:start{
        kind = "own_notes",
        queue = false,
        timeout = 60,
        task = function()
            local ok_marks, marks = pcall(client.gateway, client, "/book/bookmarklist", { bookId = book_id })
            local ok_reviews, reviews = pcall(client.gateway, client, "/review/list/mine",
                { bookid = book_id, count = 100 })
            return { marks = ok_marks and OwnNotes.slim_marks(marks) or nil,
                reviews = ok_reviews and OwnNotes.slim_reviews(reviews) or nil }
        end,
        on_done = function(result)
            -- Could not start (called back before start returns): the caller hears false.
            if request.starting then
                logger.warn("own notes fetch not started:", tostring(type(result) == "table" and result.error))
                return
            end
            request.worker_handle = nil
            -- Cancelled: the job slot is still this one's until here (a job queued meanwhile
            -- then runs).
            local mine = self._external_annotation_sync == request
            if mine then self._external_annotation_sync = nil end
            local value = type(result) == "table" and result.ok and type(result.value) == "table" and result.value
            local got = value and (value.marks or value.reviews) and not request.cancelled
            if got then
                -- A half that failed keeps what was kept of it.
                local kept = self:ownNotesKept(book_id) or {}
                self.library_db:cacheShelfExtra(kept_key(book_id), { fetched_at = os.time(),
                    marks = value.marks or kept.marks, reviews = value.reviews or kept.reviews })
            elseif not request.cancelled then
                logger.warn("own notes unavailable:", tostring(type(result) == "table" and result.error or "no result"))
            else
                fetched_at[book_id] = fetched_before
            end
            if on_done then on_done(got and true or false) end
            -- Matched next (what was kept before too, when the fetch failed).
            if mine then self:_ownNotesJobEnded(not request.cancelled and "own notes" or nil) end
        end,
    }
    request.starting = nil
    if not started then
        if self._external_annotation_sync == request then self._external_annotation_sync = nil end
        -- Busy: asked again later. Unable to start (low memory): waits like a failed fetch.
        if handle == "worker_busy" then fetched_at[book_id] = fetched_before end
        return false
    end
    request.worker_handle = handle
    return true
end

--- The chapters around the reader (`current` and the next of the document): your notes
--- fetched when due, else matched where they changed. Returns "fetch", "match" or nil.
function M:automateOwnNotes(context, current)
    local book_id = context.book_id
    if self:_ownNotesDue(book_id) and self:canPrefetchAnnotations() and self:fetchOwnNotes(book_id) then
        return "fetch"
    end
    local kept = self:ownNotesKept(book_id)
    if not kept then return nil end
    local External = require("airead.lib.external_annotations")
    local Chapters = require("airead.lib.annotation_chapters")
    local skip = self:_ownNotesSkip(context.store, book_id)
    local work = {}
    for index = current, math.min(#context.chapters, current + 1) do
        local uid = Chapters.uid(context.chapters[index])
        local rows = OwnNotes.rows_for_chapter(kept, uid, skip)
        local revision = OwnNotes.revision(rows)
        local range_key = Chapters.rangeKey(context.ranges[uid])
        local saved = context.store:get(book_id, "own_projection",
            context.store:projectionKey(context.document_key, uid))
        if not (saved and saved.revision == revision and saved.matcher_version == External.MATCHER_VERSION
            and saved.range_key == range_key) then
            work[#work + 1] = { uid = uid, rows = rows, revision = revision, range_key = range_key }
        end
    end
    if #work == 0 then return nil end
    self:_runOwnNotesMatch(context, work)
    return "match"
end

-- Match `work` (chapters with their rows) in the open document, a piece at a time like the
-- automatic matching (no network, waiting while pages turn); each chapter drawn when saved.
function M:_runOwnNotesMatch(context, work)
    local External = require("airead.lib.external_annotations")
    local request = { context = context, session = self._reader_session_gen, automatic = true, own_notes = true }
    self._external_annotation_sync = request
    local document = self.ui.document
    local path = document and document.file
    local thread = coroutine.create(function()
        for _i, item in ipairs(work) do
            local located = {}
            if #item.rows > 0 then
                located = External.locate(document, { { book_id = context.book_id, chapter_uid = item.uid,
                    underlines = item.rows, reviews = {} } }, {
                    chapter_ranges = context.ranges, include_items = false,
                    yield = function() coroutine.yield() end,
                })
            end
            context.store:put(context.book_id, "own_projection",
                context.store:projectionKey(context.document_key, item.uid), {
                    revision = item.revision, matcher_version = External.MATCHER_VERSION,
                    range_key = item.range_key, records = OwnNotes.records(item.rows, located),
                }, item.uid)
            context.generation = (context.generation or 0) + 1
            if self._refreshAnnotationOverlay then self:_refreshAnnotationOverlay() end
            coroutine.yield()
        end
    end)
    local step
    step = function()
        if self._external_annotation_sync ~= request or request.cancelled then return end
        if not (self.ui and self.ui.document and self.ui.document.file == path)
            or self._reader_session_gen ~= request.session then
            self._external_annotation_sync = nil
            return
        end
        local ok, err = coroutine.resume(thread)
        if not ok or coroutine.status(thread) == "dead" then
            if not ok then logger.warn("own notes matching:", tostring(err)) end
            self._external_annotation_sync = nil
            self:_ownNotesJobEnded(ok and "own matched" or nil)
            return
        end
        UIManager:scheduleIn(math.max(0.1, self:_annotationInputWait()), step)
    end
    UIManager:scheduleIn(0.1, step)
end

--- The thought popup's items for the records under a tap (Overlay:hitTestAll): your thoughts
--- first, then the other readers' on those passages (each passage once). nil when only your
--- plain underlines are there (the tap turns the page).
function M:annotationTapItems(records)
    local items, others = {}, {}
    for _i, record in ipairs(records or {}) do
        if record.style == "own_review" then
            for _j, review in ipairs(record.own and record.own.reviews or {}) do
                items[#items + 1] = { abstract = #items == 0 and (review.abstract or record.text) or nil,
                    author = _("My thought"), content = review.content }
            end
        elseif record.style ~= "own_mark" then
            others[#others + 1] = record
        end
    end
    local context, seen, bare = self._annotation_context, {}, nil
    for _i, record in ipairs(others) do
        local key = tostring(record.chapter_uid) .. ":" .. tostring(record.range)
        if not seen[key] then
            seen[key] = true
            local thoughts = record.items
            if not thoughts and context then thoughts = context.store:get(context.book_id, "thought", key) end
            if type(thoughts) == "table" and #thoughts > 0 then
                for _j, thought in ipairs(thoughts) do
                    local copy = {}
                    for field, value in pairs(thought) do copy[field] = value end
                    if #items > 0 then copy.abstract = nil else copy.abstract = copy.abstract or record.text end
                    items[#items + 1] = copy
                end
            else
                bare = bare or record
            end
        end
    end
    -- Their passage without thoughts, and nothing else here: say so.
    if #items == 0 and bare then
        items[1] = { abstract = bare.text, author = _("WeRead"),
            content = _("No thoughts were returned for this underline."), likes_count = 0 }
    end
    return #items > 0 and items or nil
end

return M
