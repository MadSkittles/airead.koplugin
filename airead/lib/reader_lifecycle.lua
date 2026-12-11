-- KOReader event lifecycle and reader-state orchestration.
local Content = require("airead.lib.content")
local Diagnostics = require("airead.lib.diagnostics")
local logger = require("airead.lib.logger").scoped("Prefetch")
local UIManager = require("ui/uimanager")
local PluginUtil = require("airead.lib.plugin_util")
local RangePlan = require("airead.lib.range_plan")
local WeRead = require("airead.lib.protocol")
local _ = PluginUtil.tr
local T = PluginUtil.T
local display_error = PluginUtil.display_error
local file_exists = PluginUtil.file_exists
local log_error = PluginUtil.log_error

local M = {}

-- Seconds after a 章节版 file opens before the chapters after it are fetched.
local READ_AHEAD_AFTER_OPEN = 3

-- KOReader v2026.03 assumes ReaderHighlight's visible box cache has already
-- been populated when a tap arrives. During a fast document switch there is a
-- short window after ReaderReady where the cache is still nil, and the native
-- handler crashes while taking its length. Keep the compatibility guard local
-- to the reader instance and leave KOReader's normal handler unchanged once
-- the cache has been initialized.
function M:_installReaderHighlightTapGuard()
    local highlight = self.ui and self.ui.highlight
    if not highlight or type(highlight.onTap) ~= "function" then
        return false
    end
    if self._reader_highlight_guard_target == highlight then
        return true
    end
    self:_removeReaderHighlightTapGuard()

    local original = highlight.onTap
    self._reader_highlight_guard_target = highlight
    self._reader_highlight_original_on_tap = original
    highlight.onTap = function(highlight_self, arg, ges)
        local view_highlight = highlight_self.view and highlight_self.view.highlight
        if ges and view_highlight and type(view_highlight.visible_boxes) ~= "table" then
            view_highlight.visible_boxes = {}
        end
        return original(highlight_self, arg, ges)
    end
    return true
end

function M:_removeReaderHighlightTapGuard()
    local highlight = self._reader_highlight_guard_target
    local original = self._reader_highlight_original_on_tap
    if highlight and original and highlight.onTap ~= original then
        highlight.onTap = original
    end
    self._reader_highlight_guard_target = nil
    self._reader_highlight_original_on_tap = nil
end

function M:onShowAiRead()
    self:showAccountStatus()
end

function M:onAiReadSyncProgress()
    local book_id = self:detectWeReadBook()
    if not book_id or WeRead.is_mp_book(book_id) then
        self:showTransientInfo(
            _("This action requires an open WeRead book."), 1)
        return false
    end
    if not self:requireLogin(true, false) then
        return false
    end
    self.progress_sync:sync_now()
    return true
end

function M:handleEndOfBook(status_self)
    local action = G_reader_settings and G_reader_settings:readSetting("end_document_action") or "pop-up"
    local book_id = self:detectWeReadBook()
    if not book_id then
        return self._orig_onEndOfBook(status_self)
    end

    -- The end of a 章节版 file is not the end of the book: read on in the next chapter.
    if self.rangeContinue and self:rangeContinue() then return true end

    local books = self.settings:get("books", {})
    local book = books[book_id]
    self:ensureChaptersLoaded(book)
    local file = self.ui.document and self.ui.document.file
    local current_idx, current_ch, is_full_book = self:getChapterInfoFromFile(book, file)
    local next_ch = (not is_full_book) and current_idx and book.chapters[current_idx + 1]

    if action == "next_file" then
        if next_ch then
            self:openChapter(book, next_ch)
        else
            self:showInfo(_("You have reached the last chapter."))
        end
        return true
    end

    -- For every other end-of-document action, prefer our WeRead navigation
    -- dialog. This intentionally overrides the global end_document_action
    -- (pop-up, book_status, …) for WeRead books; fall back to the native
    -- handler only when the dialog cannot be built.
    if self:showEndOfBookDialog(book_id) then
        return true
    end

    return self._orig_onEndOfBook(status_self)
end

function M:onReaderReady()
    local ready_started = Diagnostics.now_ms()
    self._reader_session_gen = (self._reader_session_gen or 0) + 1
    local perf = PluginUtil.reader_open_perf
    local opened = perf("reader_ready_begin", nil, "session=", self._reader_session_gen)
    self:_teardownThoughtInterception()
    self:_installReaderHighlightTapGuard()

    local weread_book_id = self:detectWeReadBook()
    -- First, so an open whose later steps fail still shows in the diagnostics log.
    Diagnostics.record("reader_open", { kind = weread_book_id and "weread" or "other" })
    Diagnostics.watch("reader_open")
    self._app_local_reader = nil
    -- Cache it so the per-tap handler (_onThoughtTap) does not have to re-scan
    -- the whole book table on every screen tap.
    self._current_weread_book_id = weread_book_id
    if weread_book_id then
        -- Always register the tap interception: even when annotations are hidden
        -- we must intercept taps on thought links to suppress the native footnote
        -- popup. Visibility is decided inside _onThoughtTap / applyAnnotationVisibility.
        self:_setupThoughtInterception()
        if self:annotationsShown()
            and not (self._usesUnifiedAnnotations and self:_usesUnifiedAnnotations()) then
            local db_session_gen = self._reader_session_gen
            UIManager:scheduleIn(0.1, function()
                if db_session_gen ~= self._reader_session_gen
                    or self._current_weread_book_id ~= weread_book_id then
                    return
                end
                self:_ensureThoughtDB(weread_book_id)
            end)
        end
        if self.setupWeReadReaderChrome then self:setupWeReadReaderChrome(weread_book_id) end
        -- A chapter opened for a note made in the WeRead app: go to its passage.
        if self.onCloudNoteReaderReady then self:onCloudNoteReaderReady() end
        if not self._orig_onEndOfBook and self.ui.status and type(self.ui.status.onEndOfBook) == "function" then
            self._orig_onEndOfBook = self.ui.status.onEndOfBook
            self.ui.status.onEndOfBook = function(status_self)
                return self:handleEndOfBook(status_self)
            end
        end
    else
        if self._orig_onEndOfBook and self.ui.status then
            self.ui.status.onEndOfBook = self._orig_onEndOfBook
            self._orig_onEndOfBook = nil
        end
        -- Books opened from 本机书籍 read with the same interface as WeRead books.
        local file = self.ui.document and self.ui.document.file
        if self.localBookUsesAppChrome and self:localBookUsesAppChrome(file, self.ui.doc_settings)
            and self.setupWeReadReaderChrome then
            self._app_local_reader = true
            self:setupWeReadReaderChrome(nil, { local_book = true })
        end
    end

    -- Register the EPUB-safe external annotation prototype for any CREngine
    -- document. The view module remains empty until the user adds a prototype
    -- range, so unsupported/non-participating books pay only an empty module
    -- function call during paint.
    local prepared = perf("reader_setup", opened, "book_id=", weread_book_id or "local")
    self:_setupXPointerOverlayPrototype()
    perf("overlay_setup", prepared)
    if self.onUnifiedAnnotationsReady then self:onUnifiedAnnotationsReady() end

    local annotations_ready = perf("annotations_ready", opened)
    -- A 章节版 file opened for one of its chapters goes there before progress sync looks.
    if self.onRangeReaderReady then self:onRangeReaderReady() end
    self.progress_sync:on_reader_ready()
    local prefetch_session_gen = self._reader_session_gen
    UIManager:scheduleIn(0.2, function()
        if prefetch_session_gen ~= self._reader_session_gen then return end
        self:maybePrefetchNextChapter(weread_book_id)
    end)
    local _started, _title, reason = self.read_report:on_reader_ready()
    local rr = self.settings:get("read_report")
    if rr.enabled and rr.mode == "auto" and reason == "document_not_weread" and not self._app_local_reader then
        self:showTransientInfo(_("Current book is not from WeRead, reading time not reported"), 1)
    end
    perf("reader_services", annotations_ready)
    perf("reader_ready_total", opened)
    -- Our part of the open, and the whole of it since the file was asked for (openFile).
    Diagnostics.record("reader_ready", { ms = Diagnostics.now_ms() - ready_started,
        open_ms = Diagnostics.since("open", 120000) })
end

function M:onPageUpdate()
    self.progress_sync:on_page_update()
    -- Automatic underline matching waits a moment after a page turn.
    self._annotation_input_at = os.time()
    if self.maybeReadAhead then self:maybeReadAhead() end
    if self._refreshAnnotationOverlay then self:_refreshAnnotationOverlay() end
end

function M:onPosUpdate()
    if self._refreshAnnotationOverlay then self:_refreshAnnotationOverlay() end
end

--- KOReader reads input only between its tasks and paints: taps made while a book closes (seconds
-- on a Kindle) wait, then land on what replaced it. The toolbar's ← is where the App's first tab
-- (书城) is, and a restored details page has its ← there too. Two ticks on, after the paint of
-- what the next tick showed, input is held off for KOReader's usual moment after a new screen
-- (true: 0.8 s on e-ink): the taps that queued up are read then, and dropped.
local function drop_taps_made_while_closing()
    local ok, Device = pcall(require, "device")
    local input = ok and type(Device) == "table" and Device.input or nil
    UIManager:tickAfterNext(function()
        if input and input.inhibitInputUntil then
            input:inhibitInputUntil(true)
        elseif UIManager.discardEvents then -- KOReader before Input:inhibitInputUntil
            UIManager:discardEvents(true)
        end
    end)
end

function M:onCloseDocument()
    -- Remembered for the App opened next (how long the whole way back took).
    local started = Diagnostics.mark("close")
    drop_taps_made_while_closing()
    local closing_file = self.ui and self.ui.document and self.ui.document.file
    if self.teardownWeReadReaderChrome then self:teardownWeReadReaderChrome() end
    -- Capture the immutable local position while the document is still alive.
    -- The network upload is scheduled; stopping ReadReport below also frees any
    -- in-flight report slot before that scheduled upload begins.
    self.progress_sync:on_close_document()
    self._reader_session_gen = (self._reader_session_gen or 0) + 1
    self.downloader:cancelPrefetch("document_closed")
    if self._cancelUnifiedAnnotationSync then self:_cancelUnifiedAnnotationSync() end
    self._annotation_pending_prefetch = nil
    self._annotation_context = nil
    self._current_weread_book_id = nil
    self:_teardownThoughtInterception()
    self:_teardownXPointerOverlayPrototype()
    self:_removeReaderHighlightTapGuard()

    if self._orig_onEndOfBook and self.ui.status then
        self.ui.status.onEndOfBook = self._orig_onEndOfBook
        self._orig_onEndOfBook = nil
    end

    self.read_report:on_close_document()
    -- A new version of a 章节版 file goes in place once KOReader has saved the file's settings:
    -- the page left and the notes move with chapters put before the file's first one, and saved
    -- after that, KOReader's own copy would put the old positions back (the book opened again at
    -- the joined file's first chapter). A reader that is its own dialog saves them after this,
    -- when its widget closes (FlushSettings, then CloseWidget); one inside another dialog, before.
    if self.onRangeCloseDocument and closing_file then
        local ui = self.ui
        if ui and ui.dialog ~= nil and ui.dialog ~= ui then
            self:_releaseClosedRangeFile(closing_file)
        else
            self._range_closed_file = closing_file
            -- Without the widget's close (another plugin kept the event): once KOReader's close
            -- is over. A reader opening the file again does so a tick later (ReaderUI:showReader).
            UIManager:nextTick(function() self:_releaseClosedRangeFile() end)
        end
    end
    Diagnostics.record("reader_close", { ms = Diagnostics.now_ms() - started })
    Diagnostics.watch("reader_close")
end

--- The closed reader's widget closes: KOReader has saved the file's settings.
function M:onCloseWidget()
    self:_releaseClosedRangeFile()
end

-- The 章节版 file of the reader just closed, released once (airead.ui.range_reader).
function M:_releaseClosedRangeFile(path)
    path = path or self._range_closed_file
    self._range_closed_file = nil
    if not path or not self.onRangeCloseDocument then return false end
    local ok, err = pcall(self.onRangeCloseDocument, self, path)
    if not ok then logger.warn("range file release failed:", log_error(err)) end
    return ok
end

function M:showPrefetchNotice(text, timeout)
    if self.settings:get("cache").show_prefetch_notifications == false then
        return
    end
    self:showTransientInfo(text, timeout or 1)
end

function M:maybePrefetchNextChapter(book_id)
    -- 章节版 files read ahead into the same file (airead.ui.range_reader), a little after the
    -- open: its background process writes into the databases the open is reading.
    if self.rangeDocument and self:rangeDocument() then
        self.downloader:cancelPrefetch("range_document")
        local file = self.ui.document and self.ui.document.file
        UIManager:scheduleIn(READ_AHEAD_AFTER_OPEN, function()
            if self.ui and self.ui.document and self.ui.document.file == file then self:maybeReadAhead() end
        end)
        return true
    end
    local cache = self.settings:get("cache")
    if cache.auto_prefetch_next_chapter ~= true or not book_id then
        self.downloader:cancelPrefetch("prefetch_not_applicable")
        return false
    end

    local books = self.settings:get("books", {})
    local book = books[tostring(book_id)] or books[book_id]
    local chapters = self:ensureChaptersLoaded(book)
    local file = self.ui.document and self.ui.document.file
    if not book or not chapters or not file then
        self.downloader:cancelPrefetch("prefetch_context_missing")
        return false
    end
    local chapter_info = { self:getChapterInfoFromFile(book, file) }
    local current_index, is_full_book = chapter_info[1], chapter_info[3]
    local immediate = not is_full_book and current_index
        and chapters[current_index + 1] or nil
    if not immediate then
        self.downloader:cancelPrefetch("no_next_chapter")
        return false
    end

    local function uid_of(chapter)
        return tostring(chapter.chapterUid or chapter.chapterId or "")
    end
    local function downloaded(chapter)
        return file_exists(book.cached_chapters and book.cached_chapters[uid_of(chapter)])
    end
    -- 相邻章节预加载 keeps this many chapters after the current one downloaded; the first one
    -- of them still missing comes next.
    local window = math.max(1, math.floor(tonumber(cache.prefetch_chapter_count) or 1))
    local next_chapter
    for index = current_index + 1, math.min(#chapters, current_index + window) do
        if not downloaded(chapters[index]) then
            next_chapter = chapters[index]
            break
        end
    end
    if downloaded(immediate) and self.prefetchChapterAnnotations then
        self:prefetchChapterAnnotations(book, immediate)
    end
    -- The chapters after it come into a 章节版 file (airead.ui.range_reader), not one file
    -- each; the single-chapter prefetch below is left for hosts without it.
    if self.readAheadAfter then
        self.downloader:cancelPrefetch("range_read_ahead")
        self:readAheadAfter(book, chapters, current_index)
        return true
    end
    if not next_chapter then
        if not self.downloader:isPrefetching(book, immediate) then
            self.downloader:cancelPrefetch("next_chapter_cached")
        end
        return true
    end
    if self.downloader:isPrefetching(book, next_chapter) then
        return true
    end

    -- Only the immediate next chapter shows notices; the rest of the window loads quietly.
    local is_next = next_chapter == immediate
    local quiet = cache.show_prefetch_notifications == false or not is_next
    local next_uid = uid_of(next_chapter)
    local title = next_chapter.title or T(_("Chapter %1"), next_uid)
    return self.downloader:start(book, { next_chapter }, "chapter", {
        single_chapter = true,
        include_annotations = false,
        prefetch = true,
        start_delay = quiet and 0.1 or 0.7,
        silent_completion = true,
        offer_read = false,
        on_start = function()
            logger.info("started:",
                "book_id=", tostring(book_id),
                "chapter_uid=", next_uid,
                "title=", title)
            if is_next then
                self:showPrefetchNotice(
                    T(_("Prefetching next chapter: %1"), title), 0.5)
            end
        end,
        on_complete = function(ok, value)
            if ok then
                -- A promoted prefetch opens the new file immediately. Its
                -- ReaderReady path can download source data for that file
                -- when both prefetch switches are enabled, so
                -- do not fork an annotation worker only to cancel it during
                -- the document switch.
                if is_next and self.prefetchChapterAnnotations
                    and not self.downloader:isPromotedPrefetch(book, next_chapter) then
                    self:prefetchChapterAnnotations(book, next_chapter)
                end
                logger.info("succeeded:",
                    "book_id=", tostring(book_id),
                    "chapter_uid=", next_uid,
                    "title=", title)
                if is_next then
                    self:showPrefetchNotice(T(_("Next chapter prefetched: %1"), title))
                end
                -- The rest of the window, while the same chapter stays open (the downloader
                -- releases its job only after this callback).
                if window > 1 then
                    UIManager:scheduleIn(1, function()
                        if self.ui and self.ui.document and self.ui.document.file == file then
                            self:maybePrefetchNextChapter(book_id)
                        end
                    end)
                end
                return
            end
            local retry_requested = self.downloader:isPromotedPrefetch(
                book, next_chapter)
            if value == "cancelled" or value == "document_closed"
                or value == "replaced" or value == "manual_download"
                or value == "setting_disabled" or value == "prefetch_not_applicable"
                or value == "prefetch_context_missing" or value == "no_next_chapter"
                or value == "next_chapter_cached" then
                logger.info("ended without completion:",
                    "book_id=", tostring(book_id),
                    "chapter_uid=", next_uid,
                    "title=", title,
                    "reason=", tostring(value))
                return
            end
            local reason = value == "offline" and _("Network is not connected")
                or value == "low_memory" and _("Not enough free memory; prefetch skipped")
                or value == "worker_unavailable" and _("Background prefetch is unavailable")
                or value == "worker_timeout" and _("Background prefetch timed out")
                or display_error(value)
            logger.warn("failed:",
                "book_id=", tostring(book_id),
                "chapter_uid=", next_uid,
                "title=", title,
                "reason=", log_error(value))
            if is_next then
                self:showPrefetchNotice(T(_("Next chapter prefetch failed: %1"), reason))
            end
            if retry_requested then
                local source_file = file
                local retry_cache = self.settings:get("cache")
                local retry_delay = retry_cache.show_prefetch_notifications == false
                    and 0.1 or 1.1
                UIManager:scheduleIn(retry_delay, function()
                    if self.ui.document and self.ui.document.file == source_file then
                        self:downloadChapterAndRead(book, next_chapter)
                    end
                end)
            end
        end,
    })
end

function M:maybeStartReadReport()
    return self.read_report:maybe_start("menu")
end

function M:stopReadReport(reason)
    self.read_report:stop(reason or "explicit_stop")
end

function M:onSuspend()
    Diagnostics.record("suspend")
    -- Asleep is not a stall.
    Diagnostics.unwatch()
    -- Whether the network worked says nothing about after the sleep (airead.lib.net_probe).
    require("airead.lib.net_probe").invalidate()
    if self._cancelUnifiedAnnotationSync then self:_cancelUnifiedAnnotationSync() end
    self._annotation_pending_prefetch = nil
    self.progress_sync:on_suspend()
    self.read_report:on_suspend()
end

function M:onResume()
    Diagnostics.record("resume")
    Diagnostics.watch("resume")
    require("airead.lib.net_probe").invalidate()
    self.progress_sync:on_resume()
    self.read_report:on_resume()
end

--- The open file's WeRead book id (nil for other files). Many callers ask at every open, report
-- tick and top-bar repaint, so the answer is kept per file until the book records change.
function M:detectWeReadBook()
    if not self.ui.document then
        return nil
    end
    local file = self.ui.document.file
    if not file then
        return nil
    end
    local generation = self.settings.books_generation or 0
    local known = self._detected_book
    if known and known.file == file and known.generation == generation then
        return known.book_id
    end
    local book_id = self:_detectWeReadBook(file)
    self._detected_book = { file = file, generation = generation, book_id = book_id }
    return book_id
end

function M:_detectWeReadBook(file)
    local books = self.settings:get("books", {})
    for book_id, book in pairs(books) do
        if type(book) == "table" then
            local dir = Content.book_resolved_dir(
                self.settings, book_id, book):gsub("/+$", "") .. "/"
            if file == book.cached_file or file:sub(1, #dir) == dir then
                return book_id
            end
        end
    end

    -- Require a path boundary after the cache directory.
    local prefix = self.settings.cache_dir:gsub("/+$", "") .. "/"
    if file:sub(1, #prefix) == prefix then
        local rest = file:sub(#prefix + 1)
        return rest:match("^([^/]+)")
    end
    return nil
end

function M:ensureChaptersLoaded(book)
    if not book then return nil end
    if type(book.chapters) == "table" and #book.chapters > 0 then
        local book_id = book.book_id or book.bookId
        if self.library_db and book_id then
            self.library_db:putChapters(book_id, book.chapters)
        end
        local catalog_path = Content.catalog_cache_path(self.settings, book)
        if catalog_path and not file_exists(catalog_path) then
            local cache_ok, cache_err = Content.save_catalog_cache(
                self.client, self.settings, book, book.chapters)
            if not cache_ok then
                logger.warn("save chapter catalog cache failed:",
                    log_error(cache_err))
            end
        end
        return book.chapters
    end

    local book_id = book.book_id or book.bookId
    local chapters = Content.load_catalog_cache(
        self.client, self.settings, book)
    if type(chapters) == "table" and #chapters > 0 then
        if self.library_db then
            self.library_db:putChapters(book_id, chapters)
        end
        return chapters
    end

    chapters = self.library_db and self.library_db:getChapters(book_id) or nil
    if type(chapters) == "table" and #chapters > 0 then
        book.chapters = chapters
        local cache_ok, cache_err = Content.save_catalog_cache(
            self.client, self.settings, book, chapters)
        if not cache_ok then
            logger.warn("save chapter catalog cache failed:",
                log_error(cache_err))
        end
        return chapters
    end
    return nil
end

-- cached_file historically pointed at either a full-book EPUB or the most
-- recently downloaded single chapter. Treat it as a legacy full-book path only
-- when it does not map to exactly one chapter; new downloads use the explicit
-- cached_full_book field.
function M:getFullBookCachePath(book)
    if type(book) ~= "table" then return nil end
    if type(book.cached_full_book) == "string"
        and book.cached_full_book ~= "" and file_exists(book.cached_full_book) then
        return book.cached_full_book
    end
    local legacy = book.cached_file
    if type(legacy) ~= "string" or legacy == "" then return nil end
    local mapped_count = 0
    for _uid, path in pairs(book.cached_chapters or {}) do
        if path == legacy then mapped_count = mapped_count + 1 end
    end
    if mapped_count == 1 then return nil end
    return legacy
end

-- Retrieves chapter information for the given file path.
--
-- Parameters:
--   book: The book object from settings containing chapters and cached_chapters.
--   file_path: The absolute path of the currently open document.
--
-- Returns:
--   current_idx (number or nil): The index of the current chapter within book.chapters, if it's a single chapter file.
--   current_ch (table or nil): The chapter object of the current chapter, if it's a single chapter file.
--   is_full_book (boolean): True if the file maps to multiple chapters (e.g. a combined EPUB), false otherwise.
--   range (table or nil): for a 章节版 file, its range (airead.lib.range_plan: first, last, ...).
function M:getChapterInfoFromFile(book, file_path)
    if not book or not file_path or not book.chapters then
        return nil, nil, false
    end

    local mapped_count = 0
    local current_uid = nil
    for uid, path in pairs(book.cached_chapters or {}) do
        if path == file_path then
            mapped_count = mapped_count + 1
            current_uid = uid
        end
    end

    local full_book_path = self:getFullBookCachePath(book)
    if full_book_path == file_path then
        return nil, nil, true
    end

    local is_full_book = (mapped_count > 1)
    if is_full_book and type(book.cached_ranges) == "table" then
        local range = RangePlan.for_path(book, book.chapters, file_path, file_exists)
        if range then return nil, nil, true, range end
    end

    if mapped_count == 1 and current_uid then
        for i, ch in ipairs(book.chapters) do
            if tostring(ch.chapterUid) == tostring(current_uid) then
                return i, ch, is_full_book
            end
        end
    end

    return nil, nil, is_full_book
end

function M:onFlushSettings()
    if self.settings then
        self.settings:flush()
    end
end

return M
