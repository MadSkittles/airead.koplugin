-- Book/chapter download engine.
--
-- Extracted from main.lua as an independent, dependency-injected object so the
-- plugin entry point keeps only thin menu wrappers. The host injects the API
-- client, settings, and a small set of UI/framework callbacks; the engine owns
-- the whole async download state machine and the device standby guard.
--
-- Standby guard: long downloads must not let the device suspend mid-transfer.
-- Every scheduled step runs through _scheduleGuarded, which wraps the step in
-- xpcall and always releases the guard (and closes the dialog + reports the
-- error) if the step throws. This is critical: a bare UIManager:scheduleIn that
-- threw would leak the guard and leave the device unable to sleep until reboot.

local ConfirmBox = require("ui/widget/confirmbox")
local UIManager = require("ui/uimanager")
local logger = require("airead.lib.logger")
local time = require("ui/time")
local T = require("ffi/util").template

local Content = require("airead.lib.content")
local Diagnostics = require("airead.lib.diagnostics")
local ErrorText = require("airead.lib.error_text")
local DownloadDialog = require("airead.ui.download_dialog")
local Footnotes = require("airead.lib.footnotes")
local I18n = require("airead.lib.i18n")
local RangeFiles = require("airead.lib.range_files")
local RateLimit = require("airead.lib.rate_limit")
local StandbyGuard = require("airead.lib.standby_guard")
local WeRead = require("airead.lib.protocol")
local WorkerSettings = require("airead.lib.worker_settings")

local function _(text)
    return I18n.tr(text)
end

-- What the reader is told when a download stops before its end.
local function cancel_notice(dl)
    if dl.cancel_reason == "rate_limited" then
        return _("WeRead asked to slow down. The download stopped and continues from here next time."), 4
    end
    return _("Download cancelled"), 2
end

local function log_error(err)
    local text = tostring(err):gsub("[%c]+", " ")
    if #text > 500 then
        return text:sub(1, 500) .. "..."
    end
    return text
end

local function display_error(err)
    return ErrorText.describe(err)
end

local READER_BOOK_FIELDS = {
    -- psvts_at: when the reader session was opened (Content reuses a recent one).
    "book_id", "title", "author", "psvts", "psvts_at", "pclts", "token", "reader_url",
    "chapter_uid", "chapter_idx", "chapter_offset", "progress", "summary",
    "_content_format", "cache_dir",
}

local function reader_book(book)
    local snapshot = {}
    for _, key in ipairs(READER_BOOK_FIELDS) do snapshot[key] = book[key] end
    return snapshot
end

local function apply_reader_book(book, updated)
    -- Include nil values when a fresh reader session drops old credentials.
    for _, key in ipairs(READER_BOOK_FIELDS) do book[key] = updated[key] end
end

local Downloader = {}
Downloader.__index = Downloader
local RESUME_SKIP_BATCH_SIZE = 25
-- 章节版 downloads running, by book id: one per book in this KOReader process, whichever
-- plugin instance (file manager, reader) started it.
local running_ranges = {}
-- Footnote pass: chapters per step, and how long one step may run.
local FOOTNOTE_BATCH_SIZE = 25
local FOOTNOTE_STEP_SECONDS = 0.25

-- Seconds from the start of one chapter's download to the start of the next, by how many
-- chapters this download has fetched so far: 觅阅's cadence (0.45 / 0.6 / 0.8 / 1.0 s per
-- request, three requests a chapter). Deep into a long book that is about the rate at which
-- WeRead accepted a 777-chapter download without asking to slow down (3.45 s and four
-- requests per chapter), while short books and the first chapters go quickly.
local CHAPTER_PACE = {
    { upto = 8, seconds = 1.35 },
    { upto = 40, seconds = 1.8 },
    { upto = 120, seconds = 2.4 },
    { seconds = 3.0 },
}

function Downloader.chapter_interval(fetched)
    fetched = tonumber(fetched) or 1
    for _i, lane in ipairs(CHAPTER_PACE) do
        if not lane.upto or fetched <= lane.upto then return lane.seconds end
    end
end

-- o = {
--   client, settings,                       -- injected dependencies
--   show_info(text), show_transient(text, timeout),
--   refresh_ui(), refresh_shelf(),
--   open_file(path), safe_callback(label, fn),
--   require_login(cookie, api_key), run_online_task(label, fn),
--   background_worker,                         -- host framework
-- }
-- Callbacks that show something or open a book (the shelf's cached marks repaint it).
local AWAKE_CALLBACKS = { "show_info", "show_transient", "open_file", "refresh_shelf" }

function Downloader:new(o)
    o = o or {}
    setmetatable(o, self)
    -- A Kindle may show its lock screen during a long download (airead.lib.standby_guard):
    -- messages and an opened book wait until it is awake; awake, they run at once.
    for _i, name in ipairs(AWAKE_CALLBACKS) do
        local callback = o[name]
        if type(callback) == "function" then
            o[name] = function(...)
                local args, count = { ... }, select("#", ...)
                StandbyGuard.when_awake(function() return callback(unpack(args, 1, count)) end)
            end
        end
    end
    return o
end

function Downloader:recover()
    -- A SIGKILL/OOM cannot run the normal finally path. A fresh plugin process
    -- owns no active download, so it is safe to clear the persistent Kindle
    -- powerd flag and remove disk artifacts left by the previous process.
    StandbyGuard.recover()
    local ok, removed = pcall(Content.cleanup_stale_downloads, self.settings)
    if not ok then
        logger.warn("stale download recovery failed:", log_error(removed))
        return false
    end
    if tonumber(removed) and removed > 0 then
        logger.info("stale download artifacts removed:", tostring(removed))
    end
    return true
end

function Downloader:_cleanupWorkspace(dl)
    if not dl or not dl.workspace then return end
    local workspace = dl.workspace
    dl.workspace = nil
    if dl.state then dl.state.workspace = nil end
    Content.cleanup_download_workspace(workspace)
end

-- A resumable full-book workspace is intentionally retained after a failure,
-- cancellation or crash.  It only contains downloaded book material under the
-- cache directory; credentials and settings remain untouched.
function Downloader:_preserveWorkspace(dl, reason)
    self:_releaseStandby(dl)
    if dl and dl.progress_dialog then
        dl.progress_dialog:close()
        dl.progress_dialog = nil
    end
    logger.info("full-book download checkpoint retained:",
        "reason=", tostring(reason or "paused"),
        "completed=", tostring(dl and dl.completed_count or 0),
        "total=", tostring(dl and dl.total or 0))
    self:_notifyCompletion(dl, false, reason or "paused")
    self:_finishJob(dl)
end

function Downloader:_restoreFullDownloadCheckpoint(dl)
    local completed = Content.full_download_completed_chapters(
        dl.workspace, dl.chapters)
    local selected = {}
    local completed_count = 0
    for chapter_index, chapter in ipairs(dl.chapters) do
        if completed[chapter_index] then
            table.insert(selected, chapter)
            completed_count = completed_count + 1
        end
    end
    dl.completed = completed
    dl.selected = selected
    dl.completed_count = completed_count
    return completed_count
end

-- Keep the device awake during long book downloads (reference counted so
-- multiple concurrent jobs share a single guard).
function Downloader:_beginStandby()
    self._standby_ref = (self._standby_ref or 0) + 1
    if self._standby_ref == 1 then
        self._standby_token = StandbyGuard.acquire()
    end
end

function Downloader:_endStandby()
    local ref = self._standby_ref or 0
    if ref <= 0 then
        return
    end
    self._standby_ref = ref - 1
    if self._standby_ref == 0 then
        StandbyGuard.release(self._standby_token)
        self._standby_token = nil
    end
end

function Downloader:_releaseStandby(dl)
    if dl and dl.standby_guard then
        dl.standby_guard = nil
        self:_endStandby()
    end
end

--- How a download ended, for the diagnostics log: a reason code ("cancelled", "rate_limited",
-- ...) or "error" with its kind; an error's own text is left out (it may name a file).
local function log_completion(dl, ok, value)
    local code = ok and "ok" or (type(value) == "string" and value:match("^[%w_]+$")) or "error"
    local elapsed = dl.started_at and tonumber(time.now() - dl.started_at)
    Diagnostics.record("download_done", {
        result = code,
        kind = code == "error" and ErrorText.kind(value) or nil,
        stage = dl.kind == "range" and (dl.silent and "range_ahead" or "range")
            or dl.prefetch and "prefetch" or dl.suffix,
        chapters = dl.kind == "range" and dl.fetched or dl.selected and #dl.selected or dl.completed_count,
        failed = type(dl.failed) == "table" and #dl.failed or tonumber(dl.failed),
        seconds = elapsed and math.floor(elapsed / 1e6 + 0.5) or nil,
    })
end

function Downloader:_notifyCompletion(dl, ok, value)
    if not dl or dl.completion_notified then return end
    dl.completion_notified = true
    log_completion(dl, ok, value)
    if type(dl.on_complete) ~= "function" then return end
    local called, err = pcall(dl.on_complete, ok == true, value)
    if not called then
        logger.warn("download completion callback failed:",
            log_error(err))
    end
end

function Downloader:_finishJob(dl)
    if self._active_job == dl then
        self._active_job = nil
    end
    local pending = self._pending_start
    if pending and not self._active_job then
        self._pending_start = nil
        local scheduled = { pending = pending }
        self._scheduled_start = scheduled
        UIManager:scheduleIn(0.1, function()
            if self._scheduled_start ~= scheduled then return end
            self._scheduled_start = nil
            if pending.range then
                self:startRange(pending.book, pending.chapters, pending.range, pending.options)
            else
                self:start(pending.book, pending.chapters, pending.suffix, pending.options)
            end
        end)
    end
end

function Downloader:_cancelScheduledPrefetch(reason)
    local scheduled = self._scheduled_start
    local pending = scheduled and scheduled.pending
    if not pending or not pending.options or not pending.options.prefetch then
        return false
    end
    self._scheduled_start = nil
    local book = pending.book or {}
    local chapter = pending.chapters and pending.chapters[1] or {}
    logger.info("scheduled prefetch cancelled:",
        "book_id=", tostring(book.book_id or book.bookId or ""),
        "chapter_uid=", tostring(chapter.chapterUid or chapter.chapterId or ""),
        "reason=", tostring(reason or "cancelled"))
    return true
end

function Downloader:getActivePrefetch()
    local job = self._active_job
    if job and job.prefetch and not job.cancelled then
        return job
    end
end

function Downloader:cancelPrefetch(reason)
    local cancelled_scheduled = self:_cancelScheduledPrefetch(reason)
    if self._pending_start and self._pending_start.options
        and self._pending_start.options.prefetch then
        local pending = self._pending_start
        local pending_book = pending.book or {}
        local pending_chapter = pending.chapters and pending.chapters[1] or {}
        logger.info("pending prefetch cancelled:",
            "book_id=", tostring(pending_book.book_id or pending_book.bookId or ""),
            "chapter_uid=", tostring(pending_chapter.chapterUid
                or pending_chapter.chapterId or ""),
            "reason=", tostring(reason or "cancelled"))
        self._pending_start = nil
    end
    local job = self:getActivePrefetch()
    if not job then return cancelled_scheduled end
    job.cancelled = true
    job.cancel_reason = reason or "cancelled"
    if job.worker_handle and self.background_worker then
        self.background_worker:cancel(job.worker_handle, job.cancel_reason)
    end
    local chapter = job.chapters and job.chapters[1] or {}
    logger.info("active prefetch cancelled:",
        "book_id=", tostring(job.book
            and (job.book.book_id or job.book.bookId) or ""),
        "chapter_uid=", tostring(chapter.chapterUid or chapter.chapterId or ""),
        "reason=", tostring(job.cancel_reason))
    if job.progress_dialog then
        job.progress_dialog:close()
        job.progress_dialog = nil
    end
    return true
end

function Downloader:isPrefetching(book, chapter)
    local job = self:getActivePrefetch()
    local target = job and job.chapters and job.chapters[1]
    local job_book_id = job and job.book and (job.book.book_id or job.book.bookId)
    local book_id = book and (book.book_id or book.bookId)
    local target_uid = target and (target.chapterUid or target.chapterId)
    local chapter_uid = chapter and (chapter.chapterUid or chapter.chapterId)
    return job ~= nil
        and tostring(job_book_id or "") == tostring(book_id or "")
        and tostring(target_uid or "") == tostring(chapter_uid or "")
end

function Downloader:promotePrefetch(book, chapter)
    local job = self:getActivePrefetch()
    local target = job and job.chapters and job.chapters[1]
    local job_book_id = job and job.book and (job.book.book_id or job.book.bookId)
    local book_id = book and (book.book_id or book.bookId)
    local target_uid = target and (target.chapterUid or target.chapterId)
    local chapter_uid = chapter and (chapter.chapterUid or chapter.chapterId)
    if tostring(job_book_id or "") ~= tostring(book_id or "")
        or tostring(target_uid or "") ~= tostring(chapter_uid or "") then
        return false
    end
    job.open_on_complete = true
    job.promoted = true
    self:_ensureProgressDialog(job)
    return true
end

function Downloader:isPromotedPrefetch(book, chapter)
    return self:isPrefetching(book, chapter)
        and self._active_job.promoted == true
end

function Downloader:_ensureProgressDialog(dl)
    if dl.progress_dialog then return dl.progress_dialog end
    local progress_dialog = DownloadDialog:new{
        title = dl.stage_title or T(_("Downloading: %1"), dl.book.title or ""),
        description = dl.resumable and _("You can cancel at any time. Completed chapters are kept.\nChoose Download full book again to resume.") or nil,
        progress_max = dl.total,
        buttons = {{
            {
                text = _("Cancel download"),
                callback = function()
                    local dismiss = dl.progress_dialog and dl.progress_dialog.dismiss_callback
                    if dl.kind == "range" then
                        self:cancelRange(dl, "cancelled")
                    elseif dl.prefetch then
                        self:cancelPrefetch("cancelled")
                    else
                        dl.cancelled = true
                        dl.cancel_reason = dl.cancel_reason or "cancelled"
                    end
                    if dl.progress_dialog then
                        dl.progress_dialog:close()
                        dl.progress_dialog = nil
                    end
                    -- Trapper resumes the suspended download and kills its child.
                    if dismiss then dismiss() end
                    -- Waiting for the next chapter's turn: stop now, not when it comes.
                    local paced = dl.paced_step
                    if paced and dl.cancelled then
                        dl.paced_step = nil
                        if UIManager.unschedule then UIManager:unschedule(paced) end
                        paced()
                    end
                end,
            },
        }},
    }
    dl.progress_dialog = progress_dialog
    progress_dialog:show()
    if dl.stage_progress then
        progress_dialog:reportProgress(dl.stage_progress)
    end
    self.refresh_ui()
    return progress_dialog
end

local function file_exists(path)
    if not path then return false end
    local handle = io.open(path, "rb")
    if not handle then return false end
    handle:close()
    return true
end

function Downloader:_prefetchStage(dl, state)
    local stage = state and state.stage
    local title
    if stage == "reader" then
        title = T(_("Preparing chapter %1/%2"), "1", "1")
    elseif stage == "source" then
        local attempt = tonumber(state.attempt) or 1
        if attempt > 1 then
            title = T(_("Retrying chapter %1/%2 · attempt %3"), "1", "1",
                tostring(attempt - 1))
        else
            local chapter = dl.chapters[1] or {}
            title = T(_("Downloading chapter %1/%2: %3"), "1", "1",
                chapter.title or tostring(chapter.chapterUid or ""))
        end
    elseif stage == "images" then
        title = T(_("Downloading images · chapter %1/%2"), "1", "1")
    elseif stage == "footnotes" then
        title = T(_("Processing footnotes · chapter %1/%2"), "1", "1")
    elseif stage == "epub" then
        title = _("Building EPUB...")
    else
        title = T(_("Processing chapter %1/%2"), "1", "1")
    end
    self:_setStage(dl, title, stage == "epub" and 1 or 0)
end

function Downloader:_applyPrefetchResult(dl, result)
    self:_releaseStandby(dl)
    dl.worker_handle = nil
    if dl.progress_dialog then
        dl.progress_dialog:close()
        dl.progress_dialog = nil
    end
    if self._active_job ~= dl then return end
    if dl.cancelled then
        self:_notifyCompletion(dl, false, dl.cancel_reason or "cancelled")
        self:_finishJob(dl)
        return
    end
    if type(result) ~= "table" or result.ok ~= true
        or type(result.value) ~= "table" or not file_exists(result.value.path) then
        local reason = type(result) == "table" and result.error or "worker_no_result"
        self:_notifyCompletion(dl, false, reason)
        self:_finishJob(dl)
        return
    end

    local value = result.value
    if value.auth and not WorkerSettings.merge(self.settings,
        dl.auth_fingerprint, value.auth) then
        logger.info("skip worker auth write-back: parent auth changed")
    end
    local book_id = tostring(dl.book.book_id or dl.book.bookId or "")
    local chapter = dl.chapters[1] or {}
    local uid = tostring(value.chapter_uid or chapter.chapterUid
        or chapter.chapterId or "1")
    local books = self.settings:get("books", {})
    local record = books[book_id] or books[tonumber(book_id)] or {}
    local function apply(target)
        target.cached_chapters = target.cached_chapters or {}
        target.cached_chapters[uid] = value.path
        target.cache_dir = value.cache_dir or target.cache_dir
        target.reader_url = target.reader_url or value.reader_url
        if value.annotation_document then
            target.annotation_documents = target.annotation_documents or {}
            target.annotation_documents[value.path] = value.annotation_document
        end
    end
    apply(dl.book)
    if record ~= dl.book then apply(record) end
    record.book_id = record.book_id or dl.book.book_id or dl.book.bookId
    books[book_id] = record
    self.settings:set("books", books)
    self.settings:flush()
    self.refresh_shelf()
    logger.info("prefetch worker completed:", "book_id=", book_id,
        "chapter_uid=", uid, "path=", value.path)
    self:_notifyCompletion(dl, true, value.path)
    self:_finishJob(dl)
    if dl.open_on_complete then self.open_file(value.path) end
end

function Downloader:_startPrefetchWorker(dl)
    local worker = self.background_worker
    if not worker or not worker:available() then
        self:_applyPrefetchResult(dl, {
            ok = false, error = "worker_unavailable",
        })
        return false
    end
    local ChapterWorker = require("airead.lib.chapter_prefetch_worker")
    local ok, handle = worker:start {
        kind = "chapter",
        queue = true,
        replace_active = true,
        timeout = 180,
        task = function(context)
            return ChapterWorker.run(self.settings, self.client, dl.book,
                dl.chapters[1], context)
        end,
        on_launch = function(pid, available_kb)
            if self._active_job ~= dl then return end
            self:_beginStandby()
            dl.standby_guard = true
            logger.info("prefetch worker started:", "pid=", tostring(pid),
                "available_kb=", tostring(available_kb or "unknown"))
        end,
        on_progress = function(state)
            if self._active_job == dl then self:_prefetchStage(dl, state) end
        end,
        on_done = function(result)
            self:_applyPrefetchResult(dl, result)
        end,
    }
    if ok then
        dl.worker_handle = handle
        return true
    end
    return false
end

-- Only network-heavy work runs in the child; checkpoints, settings and UI stay
-- in the parent. Reuse KOReader's pipe transport and cancellation/reaping.
function Downloader:_runInterruptible(dl, task)
    if dl.cancelled then return nil end
    if not dl.trapper then return task() end
    local dialog = dl.progress_dialog
    local fingerprint = WorkerSettings.fingerprint(self.settings)
    local completed, result = dl.trapper:dismissableRunInSubprocess(function()
        local auth_result = WorkerSettings.capture(self.settings)
        local ok, value = xpcall(task, debug.traceback)
        return { ok = ok, value = value, auth = auth_result() }
    end, dialog)
    if dialog then dialog.dismiss_callback = nil end
    if dl.cancelled then return nil end
    if not completed then error("could not start download worker") end
    if not result then error("download worker returned no result") end
    if result.auth then WorkerSettings.merge(self.settings, fingerprint, result.auth) end
    if not result.ok then error(result.value, 0) end
    return result.value
end

-- Schedule any download step behind xpcall so an uncaught error always releases
-- the standby guard, closes the progress dialog, and reports the failure.
-- Returns the scheduled function (for UIManager:unschedule).
function Downloader:_scheduleGuarded(dl, step_fn, delay)
    local scheduled = function()
        local function run()
            local ok, err = xpcall(step_fn, debug.traceback)
            if not ok and dl.standby_guard then
                logger.err("download step failed:", log_error(err))
                if dl.resumable then
                    self:_preserveWorkspace(dl, err)
                else
                    self:_releaseStandby(dl)
                    self:_cleanupWorkspace(dl)
                    if dl.progress_dialog then
                        dl.progress_dialog:close()
                        dl.progress_dialog = nil
                    end
                    self:_notifyCompletion(dl, false, err)
                    self:_finishJob(dl)
                end
                if not dl.prefetch then
                    self.show_info(T(_("Download failed:\n%1"), display_error(err)))
                end
            end
        end
        if dl.trapper then dl.trapper:wrap(run) else run() end
    end
    UIManager:scheduleIn(delay or 0.1, scheduled)
    return scheduled
end

local function seconds_since(started)
    if not started then return math.huge end
    local elapsed = time.now() - started
    if time.to_s then return tonumber(time.to_s(elapsed)) end
    return tonumber(elapsed) / 1e6
end

--- The next chapter once its time has come (Downloader.chapter_interval after the previous one
--- started), or after the usual short step when nothing more is to be fetched. A cancel during
--- the wait runs it at once (see the progress dialog's cancel button).
function Downloader:_scheduleNextChapter(dl, min_delay)
    local delay = min_delay or 0.1
    if dl.fetch_started_at and dl.index <= dl.total then
        delay = math.max(delay, Downloader.chapter_interval(dl.fetched or 1) - seconds_since(dl.fetch_started_at))
    end
    local step
    step = self:_scheduleGuarded(dl, function()
        if dl.paced_step == step then dl.paced_step = nil end
        self:_step(dl)
    end, delay)
    dl.paced_step = step
end

-- Public entry: start downloading the given chapters as one EPUB.
function Downloader:start(book, chapters, suffix, options)
    options = options or {}
    chapters = type(chapters) == "table" and chapters or {}
    if options.prefetch and self.is_connected and not self.is_connected() then
        if type(options.on_complete) == "function" then
            pcall(options.on_complete, false, "offline")
        end
        return false
    end
    if options.prefetch and self.settings.is_cookie_configured
        and not self.settings:is_cookie_configured() then
        if type(options.on_complete) == "function" then
            pcall(options.on_complete, false, "authentication_required")
        end
        return false
    end
    if not options.prefetch and not self.require_login(true, false) then
        if type(options.on_complete) == "function" then
            pcall(options.on_complete, false, "authentication_required")
        end
        return false
    end

    local scheduled = self._scheduled_start
    if scheduled then
        local scheduled_prefetch = scheduled.pending
            and scheduled.pending.options
            and scheduled.pending.options.prefetch == true
        if scheduled_prefetch then
            self:_cancelScheduledPrefetch(
                options.prefetch and "replaced" or "manual_download")
        else
            if not options.prefetch then
                self.show_transient(_("Another download is already in progress."), 1)
            end
            return false
        end
    end

    local active = self._active_job
    if active then
        if options.prefetch then
            if active.prefetch then
                self:cancelPrefetch("replaced")
                self._pending_start = {
                    book = book,
                    chapters = chapters,
                    suffix = suffix,
                    options = options,
                }
                return true
            end
            return false
        end
        if active.prefetch or (active.kind == "range" and active.silent) then
            if active.kind == "range" then
                self:cancelRange(active, "manual_download")
            else
                self:cancelPrefetch("manual_download")
            end
            self._pending_start = {
                book = book,
                chapters = chapters,
                suffix = suffix,
                options = options,
            }
            return true
        end
        self.show_transient(_("Another download is already in progress."), 1)
        return false
    end

    local total = #chapters
    local resumable = (suffix or "book") == "full"
        and not options.single_chapter
        and not options.separate_chapters
    local dl = {
        book = book,
        chapters = chapters,
        suffix = suffix or "book",
        index = 1,
        cancelled = false,
        selected = {},
        bodies = {},
        assets = {},
        assets_by_uid = {},
        state = {},
        total = total,
        failed = {},
        resumable = resumable,
        completed = {},
        completed_count = 0,
        annotation_failed_batches = 0,
        footnote_scans = {},
        footnote_stats = {
            candidates = 0,
            converted = 0,
            image_notes = 0,
            backlinks = 0,
            removed_note_blocks = 0,
            unresolved = 0,
            fallback = 0,
        },
        single_chapter = options.single_chapter == true,
        separate_chapters = options.separate_chapters == true,
        include_annotations = false,
        open_on_complete = options.open_on_complete == true,
        offer_read = options.offer_read ~= false,
        silent_completion = options.silent_completion == true,
        prefetch = options.prefetch == true,
        start_delay = tonumber(options.start_delay) or 0,
        on_start = options.on_start,
        on_complete = options.on_complete,
        started_at = time.now(),
        auth_fingerprint = WorkerSettings.fingerprint(self.settings),
    }
    self._active_job = dl

    local task_label = options.single_chapter and _("Download chapter and read") or _("Download full book")
    local task_runner = function(callback)
        return self.run_online_task(task_label, callback)
    end
    local function notifyStart()
        if dl.start_notified or type(dl.on_start) ~= "function" then return end
        dl.start_notified = true
        local called, start_err = pcall(dl.on_start)
        if not called then
            logger.warn("download start callback failed:", log_error(start_err))
        end
    end
    if dl.prefetch then
        notifyStart()
        UIManager:scheduleIn(math.max(0.1, dl.start_delay), function()
            if self._active_job ~= dl then return end
            if dl.cancelled then
                self:_notifyCompletion(dl, false, dl.cancel_reason or "cancelled")
                self:_finishJob(dl)
                return
            end
            self:_startPrefetchWorker(dl)
        end)
        return true
    end
    local function initializeDownload()
        if dl.cancelled then
            self:_notifyCompletion(dl, false, dl.cancel_reason or "cancelled")
            self:_finishJob(dl)
            return
        end
        local ok_init, err_init = pcall(function()
            self:_setStage(dl, _("Connecting to WeRead..."))
            local updated = self:_runInterruptible(dl, function()
                Content.ensure_reader_state(self.client, book)
                return reader_book(book)
            end)
            if dl.cancelled then return end
            apply_reader_book(book, updated)
            self:_setStage(dl, _("Preparing download..."))
            local cache = self.settings.get
                and self.settings:get("cache", {}) or {}
            if dl.resumable and Content.open_full_download_workspace then
                dl.workspace = Content.open_full_download_workspace(
                    self.settings, book)
                dl.state.workspace = dl.workspace
                dl.state.css = Content.load_full_download_css(dl.workspace)
                dl.state.used_asset_names = Content.full_download_workspace_used_asset_names(
                    dl.workspace)
                self:_restoreFullDownloadCheckpoint(dl)
            elseif cache.download_book_images and Content.create_download_workspace then
                dl.workspace = Content.create_download_workspace(
                    self.settings, book)
                dl.state.workspace = dl.workspace
            end
        end)
        if dl.cancelled then self:_step(dl); return end
        if not ok_init then
            logger.err("initialize book download failed:", log_error(err_init))
            self:_cleanupWorkspace(dl)
            if dl.progress_dialog then
                dl.progress_dialog:close()
                dl.progress_dialog = nil
            end
            if type(options.on_complete) == "function" then
                pcall(options.on_complete, false, err_init)
            end
            dl.completion_notified = true
            self:_finishJob(dl)
            if not dl.prefetch then
                self.show_info(T(_("Download failed:\n%1"), display_error(err_init)))
            end
            return
        end

        self:_beginStandby()
        dl.standby_guard = true
        notifyStart()

        self:_scheduleGuarded(dl, function() self:_step(dl) end)
    end
    -- Paint before run_online_task checks connectivity (which may resolve DNS)
    -- and before initializeDownload opens the reader session or local cache.
    dl.stage_title = _("Checking network...")
    self:_ensureProgressDialog(dl)
    local ffiutil = require("ffi/util")
    if type(ffiutil.runInSubProcess) == "function" then
        local ok, trapper = pcall(require, "ui/trapper")
        if ok then dl.trapper = trapper end
    end
    local started = task_runner(function()
        if dl.trapper then dl.trapper:wrap(initializeDownload) else initializeDownload() end
    end)
    if started == false then
        if dl.progress_dialog then
            dl.progress_dialog:close()
            dl.progress_dialog = nil
        end
        self:_notifyCompletion(dl, false, "offline")
        self:_finishJob(dl)
    end
    return started ~= false
end

------------------------------------------------------------------------------
-- 章节版 downloads (airead.lib.range_plan): a background process fetches and packs
-- (airead.lib.range_worker), and the files are put in place here (airead.lib.range_files).

--- The 章节版 download running for the book, or nil.
function Downloader.rangeJob(book_id)
    return running_ranges[tostring(book_id or "")]
end

-- The book file open in KOReader's reader (whichever plugin instance shows it).
local function open_document_path()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    local reader = ok and type(ReaderUI) == "table" and ReaderUI.instance or nil
    return reader and reader.document and reader.document.file or nil
end

--- Fetch and pack `plan` (RangePlan.plan) of `book` (`chapters`: its catalogue). options:
-- silent (chapters read ahead: no dialog, no message, gives way to any other download),
-- on_complete(ok, value) (value: { files = { { path, waiting, first, last } }, fetched,
-- failed } or the reason). Returns whether it started (or waits for a download it stopped).
function Downloader:startRange(book, chapters, plan, options)
    options = options or {}
    local book_id = tostring(book.book_id or book.bookId or "")
    local function refuse(reason)
        if type(options.on_complete) == "function" then pcall(options.on_complete, false, reason) end
        return false
    end
    if type(plan) ~= "table" or type(plan.files) ~= "table" then return refuse("no_plan") end
    if #plan.files == 0 then
        if type(options.on_complete) == "function" then
            pcall(options.on_complete, true, { files = {}, fetched = 0, failed = 0 })
        end
        return true
    end
    if #plan.fetch > 0 then
        if options.silent then
            if self.is_connected and not self.is_connected() then return refuse("offline") end
            if self.settings.is_cookie_configured and not self.settings:is_cookie_configured() then
                return refuse("authentication_required")
            end
        elseif not self.require_login(true, false) then
            return refuse("authentication_required")
        end
    end
    local running = running_ranges[book_id]
    local active = self._active_job
    if running or active or self._scheduled_start then
        if options.silent then return refuse("busy") end
        local other = running or active
        local stoppable = other and (other.prefetch or (other.kind == "range" and other.silent))
        if not stoppable then
            self.show_transient(_("Another download is already in progress."), 1)
            return refuse("busy")
        end
        -- The chapters read ahead give way; this download starts when they have stopped.
        if other.kind == "range" then
            other.waiters[#other.waiters + 1] = function()
                UIManager:scheduleIn(0.1, function() self:startRange(book, chapters, plan, options) end)
            end
            local owner = other.owner or self
            owner:cancelRange(other, "manual_download")
        else
            self:cancelPrefetch("manual_download")
            self._pending_start = { range = plan, book = book, chapters = chapters, options = options }
        end
        return true
    end

    local dl = {
        kind = "range",
        range = plan,
        book = book,
        book_id = book_id,
        chapters = chapters,
        silent = options.silent == true,
        total = math.max(1, #plan.fetch),
        on_complete = options.on_complete,
        started_at = time.now(),
        auth_fingerprint = WorkerSettings.fingerprint(self.settings),
        owner = self,
        waiters = {},
    }
    local worker = self.range_worker or self.background_worker
    if not worker or not worker:available() then
        self._active_job = dl
        self:_applyRangeResult(dl, { ok = false, error = "worker_unavailable" })
        return false
    end
    dl.worker = worker
    running_ranges[book_id] = dl
    self._active_job = dl
    if not dl.silent then
        dl.stage_title = T(_("Downloading: %1"), book.title or "")
        self:_ensureProgressDialog(dl)
    end
    local RangeWorker = require("airead.lib.range_worker")
    local started, handle = worker:start{
        kind = "range",
        queue = true,
        timeout = 240,
        task = function(context)
            return RangeWorker.run(self.settings, self.client, book, plan, context,
                { interval = Downloader.chapter_interval })
        end,
        on_launch = function(pid, available_kb)
            self:_beginStandby()
            dl.standby_guard = true
            logger.info("range download started:", "pid=", tostring(pid), "book_id=", book_id,
                "fetch=", tostring(#plan.fetch), "files=", tostring(#plan.files),
                "available_kb=", tostring(available_kb or "unknown"))
        end,
        on_progress = function(state) self:_rangeStage(dl, state) end,
        on_done = function(result) self:_applyRangeResult(dl, result) end,
    }
    if started then dl.worker_handle = handle end
    return started == true
end

--- The reader waits for the download running for the book: show its progress (and what goes
--- wrong) and call `waiter(ok, value)` when it ends. False when none is running.
function Downloader:promoteRange(book_id, waiter)
    local job = running_ranges[tostring(book_id or "")]
    if not job or job.cancelled then return false end
    job.silent = false
    if waiter then job.waiters[#job.waiters + 1] = waiter end
    local owner = job.owner or self
    job.stage_title = job.stage_title or T(_("Downloading: %1"), job.book.title or "")
    owner:_ensureProgressDialog(job)
    return true
end

function Downloader:cancelRange(job, reason)
    job = job or (self._active_job and self._active_job.kind == "range" and self._active_job) or nil
    if not job or job.cancelled then return false end
    job.cancelled = true
    job.cancel_reason = reason or "cancelled"
    if job.worker_handle and job.worker then job.worker:cancel(job.worker_handle, job.cancel_reason) end
    if job.progress_dialog then
        job.progress_dialog:close()
        job.progress_dialog = nil
    end
    return true
end

function Downloader:_rangeStage(dl, state)
    local stage = type(state) == "table" and state.stage
    local title, progress
    if stage == "reader" then
        title = _("Connecting to WeRead...")
    elseif stage == "chapter" then
        dl.current = tonumber(state.current) or dl.current or 1
        local attempt = tonumber(state.attempt) or 1
        if attempt > 1 then
            title = T(_("Retrying chapter %1/%2 · attempt %3"), tostring(dl.current), tostring(dl.total),
                tostring(attempt - 1))
        else
            title = T(_("Downloading chapter %1/%2: %3"), tostring(dl.current), tostring(dl.total),
                tostring(state.title or ""))
        end
        progress = dl.current - 1
    elseif stage == "images" then
        title = T(_("Downloading images · chapter %1/%2"), tostring(dl.current or 1), tostring(dl.total))
    elseif stage == "epub" then
        title = _("Building EPUB...")
        progress = dl.total
    end
    if title then self:_setStage(dl, title, progress) end
end

--- A range download ended: its files in place (or waiting for the reader), the book record
--- saved, then the callbacks.
function Downloader:_applyRangeResult(dl, result)
    self:_releaseStandby(dl)
    dl.worker_handle = nil
    if dl.progress_dialog then
        dl.progress_dialog:close()
        dl.progress_dialog = nil
    end
    if running_ranges[dl.book_id] == dl then running_ranges[dl.book_id] = nil end
    local function done(ok, value)
        self:_notifyCompletion(dl, ok, value)
        self:_finishJob(dl)
        for _i, waiter in ipairs(dl.waiters) do
            local called, err = pcall(waiter, ok, value)
            if not called then logger.warn("range download waiter failed:", log_error(err)) end
        end
    end
    if dl.cancelled or (type(result) == "table" and result.cancelled) then
        if not dl.silent and dl.cancel_reason ~= "manual_download" then self.show_transient(cancel_notice(dl)) end
        return done(false, dl.cancel_reason or "cancelled")
    end
    local value = type(result) == "table" and result.ok == true and type(result.value) == "table" and result.value or nil
    if not value then
        local reason = type(result) == "table" and result.error or "worker_no_result"
        logger.warn("range download failed:", "book_id=", dl.book_id, "reason=", log_error(reason))
        if not dl.silent then self.show_info(T(_("Download failed:\n%1"), display_error(reason))) end
        return done(false, reason)
    end
    if value.auth and not WorkerSettings.merge(self.settings, dl.auth_fingerprint, value.auth) then
        logger.info("skip worker auth write-back: parent auth changed")
    end
    dl.fetched, dl.failed = tonumber(value.fetched) or 0, tonumber(value.failed) or 0
    local books = self.settings:get("books", {})
    local record = books[dl.book_id] or books[tonumber(dl.book_id)]
    if type(record) ~= "table" then
        record = {}
        for key, item in pairs(dl.book) do record[key] = item end
    end
    record.book_id = record.book_id or dl.book.book_id or dl.book.bookId
    record.cache_dir = value.cache_dir or record.cache_dir
    record.reader_url = record.reader_url or value.reader_url
    local is_open = self.is_open or function(path) return path == open_document_path() end
    local RangeWorker = require("airead.lib.range_worker")
    local files, install_error = {}, nil
    for _i, built in ipairs(type(value.files) == "table" and value.files or {}) do
        local file = dl.range.files[tonumber(built.index) or 0]
        if file and tonumber(built.last) and tonumber(built.last) < file.last then
            file = RangeWorker.trimmed(file, tonumber(built.last) + 1)
        end
        if file then
            local ok, state = pcall(RangeFiles.install, record, dl.book_id, file, built, { is_open = is_open })
            if ok then
                files[#files + 1] = { path = built.path, waiting = state == "waiting", first = file.first, last = file.last }
            else
                install_error = state
                logger.warn("range file not put in place:", log_error(state))
            end
        end
    end
    books[dl.book_id] = record
    self.settings:set("books", books)
    self.settings:flush()
    for _i, key in ipairs({ "cached_ranges", "cached_chapters", "annotation_documents", "cache_dir", "reader_url" }) do
        dl.book[key] = record[key]
    end
    self.refresh_shelf()
    if #files == 0 then
        local reason = install_error or (value.rate_limited and "rate_limited") or "no_chapters_downloaded"
        if not dl.silent then
            if reason == "rate_limited" then
                self.show_info(_("WeRead asked to slow down. The download stopped and continues from here next time."))
            else
                self.show_info(T(_("Download failed:\n%1"), display_error(reason)))
            end
        end
        return done(false, reason)
    end
    logger.info("range download completed:", "book_id=", dl.book_id, "fetched=", tostring(dl.fetched),
        "failed=", tostring(dl.failed), "files=", tostring(#files))
    if not dl.silent and dl.failed > 0 then
        self.show_info(T(_("Downloaded %1 chapters; %2 could not be downloaded and were left out."),
            tostring(dl.fetched), tostring(dl.failed)))
    end
    return done(true, { files = files, fetched = dl.fetched, failed = dl.failed })
end

function Downloader:_setStage(dl, title, progress)
    dl.stage_title = title
    dl.stage_progress = progress
    if not dl.progress_dialog then return end
    dl.progress_dialog:setTitle(title)
    if progress then
        dl.progress_dialog:reportProgress(progress)
    end
end

function Downloader:_perf(dl, stage, started, ...)
    local elapsed = tonumber(time.now() - started) / 1000
    logger.info("download_perf", "stage=", stage,
        "ms=", string.format("%.1f", elapsed),
        "chapter=", tostring(dl.index) .. "/" .. tostring(dl.total), ...)
end

function Downloader:_failChapter(dl, err)
    if RateLimit.is_error(err) then return self:_stopForRateLimit(dl) end
    local chapter = dl.chapters[dl.index]
    local uid = tostring(chapter and chapter.chapterUid or dl.index)
    table.insert(dl.failed, uid)
    if dl.footnote_scans then
        dl.footnote_scans[uid] = nil
    end
    logger.warn("chapter download failed:",
        "index=", tostring(dl.index) .. "/" .. tostring(dl.total),
        "chapter_uid=", uid, "error=", log_error(err))
    dl.current = nil
    dl.annotation = nil
    dl.index = dl.index + 1
    if dl.progress_dialog then
        dl.progress_dialog:reportProgress(dl.index - 1)
    end
    self:_scheduleNextChapter(dl)
end

function Downloader:_skipCompletedChapterBatch(dl)
    local first_index = dl.index
    local skipped = 0
    while dl.index <= dl.total and dl.completed[dl.index]
        and skipped < RESUME_SKIP_BATCH_SIZE do
        dl.index = dl.index + 1
        skipped = skipped + 1
    end
    if skipped == 0 then return false end
    self:_setStage(dl,
        T(_("Resuming downloaded chapter %1/%2"),
            tostring(dl.index - 1), tostring(dl.total)), dl.index - 1)
    if dl.progress_dialog then
        dl.progress_dialog:reportProgress(dl.index - 1)
    end
    logger.info("resumed completed chapter batch:",
        "first=", tostring(first_index), "count=", tostring(skipped),
        "total=", tostring(dl.total))
    self:_scheduleGuarded(dl, function() self:_step(dl) end)
    return true
end

--- WeRead said to slow down (airead.lib.rate_limit): every further request would be refused, so
--- the download stops here as a cancel does; a full download keeps what it has and continues
--- from there next time.
function Downloader:_stopForRateLimit(dl)
    logger.warn("download stopped: WeRead rate limit",
        "index=", tostring(dl.index) .. "/" .. tostring(dl.total))
    dl.cancelled = true
    dl.cancel_reason = "rate_limited"
    self:_step(dl)
end

function Downloader:_retryChapterSource(dl, err)
    if RateLimit.is_error(err) then return self:_stopForRateLimit(dl) end
    local chapter = dl.chapters[dl.index]
    local uid = tostring(chapter and chapter.chapterUid or dl.index)
    dl.chapter_source_retries = dl.chapter_source_retries or {}
    local attempt = (dl.chapter_source_retries[uid] or 0) + 1
    dl.chapter_source_retries[uid] = attempt
    if attempt > 2 then
        dl.chapter_source_retries[uid] = nil
        self:_failChapter(dl, err)
        return false
    end
    logger.warn("chapter source download failed; retrying:",
        "index=", tostring(dl.index) .. "/" .. tostring(dl.total),
        "chapter_uid=", uid, "attempt=", tostring(attempt),
        "error=", log_error(err))
    self:_setStage(dl,
        T(_("Retrying chapter %1/%2 · attempt %3"),
            tostring(dl.index), tostring(dl.total), tostring(attempt)),
        dl.index - 1)
    self:_scheduleNextChapter(dl, 0.8 * attempt)
    return true
end

local function add_footnote_stats(total, current)
    for _i, key in ipairs({
        "candidates", "converted", "image_notes", "backlinks",
        "removed_note_blocks", "unresolved",
    }) do
        total[key] = (tonumber(total[key]) or 0) + (tonumber(current and current[key]) or 0)
    end
end

function Downloader:_footnoteStep(dl)
    if dl.cancelled then
        if dl.resumable then
            self:_preserveWorkspace(dl, dl.cancel_reason or "cancelled")
        else
            self:_releaseStandby(dl)
            self:_cleanupWorkspace(dl)
            self:_notifyCompletion(dl, false, dl.cancel_reason or "cancelled")
            self:_finishJob(dl)
        end
        if not dl.prefetch then
            self.show_transient(cancel_notice(dl))
        end
        return
    end
    local job = dl.footnote_job
    if not job then
        dl.footnotes_done = true
        self:_scheduleGuarded(dl, function() self:_step(dl) end)
        return
    end
    if job.index > #dl.selected then
        dl.footnotes_done = true
        dl.footnote_job = nil
        if job.css_needed then
            dl.state.css = (dl.state.css or "") .. "\n"
                .. Footnotes.FOOTNOTES_CSS
        end
        logger.info("book footnotes processed:",
            "candidates=", tostring(dl.footnote_stats.candidates),
            "converted=", tostring(dl.footnote_stats.converted),
            "images=", tostring(dl.footnote_stats.image_notes),
            "backlinks=", tostring(dl.footnote_stats.backlinks),
            "removed_note_blocks=", tostring(dl.footnote_stats.removed_note_blocks),
            "unresolved=", tostring(dl.footnote_stats.unresolved),
            "fallback=", tostring(dl.footnote_stats.fallback))
        self:_scheduleGuarded(dl, function() self:_step(dl) end)
        return
    end

    -- Several chapters per step, ending early after FOOTNOTE_STEP_SECONDS so the screen and a
    -- cancel stay responsive (a 0.1 s step and a repaint per chapter took 91 s for 777
    -- chapters, for 1.3 s of work).
    local batch_started = time.now()
    local done = 0
    while job.index <= #dl.selected and done < FOOTNOTE_BATCH_SIZE do
        self:_footnoteChapter(dl, job)
        job.index = job.index + 1
        done = done + 1
        if time.to_s and time.to_s(time.now() - batch_started) >= FOOTNOTE_STEP_SECONDS then break end
    end
    self:_setStage(dl,
        T(_("Processing footnotes · chapter %1/%2"),
            tostring(job.index - 1), tostring(#dl.selected)), dl.total)
    self:_scheduleGuarded(dl, function() self:_footnoteStep(dl) end)
end

--- The footnotes of one chapter (job.index) of a downloaded book.
function Downloader:_footnoteChapter(dl, job)
    local chapter = (job.chapters or dl.selected)[job.index]
    local uid = tostring(chapter.chapterUid or job.index)
    local original = dl.bodies[uid]
    if dl.resumable then
        original = Content.load_full_download_chapter(
            dl.workspace, chapter, job.index)
    end
    local started = time.now()
    local ok, transformed, stats = pcall(Footnotes.transform_chapter,
        original, dl.footnote_scans[uid], job.index_data)
    if ok then
        local valid, validation_error = Footnotes.validate(transformed)
        if valid then
            if dl.resumable then
                Content.save_full_download_rendered_chapter(
                    dl.workspace, chapter, job.index, transformed)
            else
                dl.bodies[uid] = transformed
            end
            add_footnote_stats(dl.footnote_stats, stats)
            if Footnotes.has_converted(stats) then job.css_needed = true end
        else
            dl.footnote_stats.fallback = dl.footnote_stats.fallback + 1
            logger.warn("footnote transform validation failed; keeping original chapter:",
                "chapter_uid=", uid, "error=", log_error(validation_error))
            if dl.resumable then
                Content.save_full_download_rendered_chapter(
                    dl.workspace, chapter, job.index, original)
            else
                dl.bodies[uid] = original
            end
        end
    else
        dl.footnote_stats.fallback = dl.footnote_stats.fallback + 1
        logger.warn("footnote transform failed; keeping original chapter:",
            "chapter_uid=", uid, "error=", log_error(transformed))
        if dl.resumable then
            Content.save_full_download_rendered_chapter(
                dl.workspace, chapter, job.index, original)
        else
            dl.bodies[uid] = original
        end
    end
    self:_perf(dl, "footnotes", started, "chapter_uid=", uid,
        "ok=", tostring(ok), "fallback=", tostring(not ok))
end

function Downloader:_startFootnotes(dl)
    dl.footnote_scans = dl.footnote_scans or {}
    dl.footnote_stats = dl.footnote_stats or {
        candidates = 0,
        converted = 0,
        image_notes = 0,
        backlinks = 0,
        removed_note_blocks = 0,
        unresolved = 0,
        fallback = 0,
    }
    local selected = dl.resumable and dl.chapters or dl.selected
    if dl.resumable then
        -- Keep source checkpoints pristine. Footnote conversion removes
        -- consumed definitions, so its output belongs in a disposable
        -- rendering directory that can be rebuilt after an interrupted run.
        Content.reset_full_download_rendered_text(dl.workspace)
    end
    local scans = {}
    for chapter_index, chapter in ipairs(selected or {}) do
        local uid = tostring(chapter.chapterUid or chapter_index)
        if dl.resumable then
            local body = Content.load_full_download_chapter(
                dl.workspace, chapter, chapter_index)
            local scan_ok, scan = pcall(Footnotes.scan_chapter, body, chapter)
            if scan_ok then
                dl.footnote_scans[uid] = scan
            else
                logger.warn("checkpoint footnote scan failed; keeping original chapter:",
                    "chapter_uid=", uid, "error=", log_error(scan))
            end
        end
        if dl.footnote_scans[uid] then
            scans[uid] = dl.footnote_scans[uid]
        end
    end
    dl.footnote_job = {
        index = 1,
        chapters = selected,
        index_data = Footnotes.build_book_index(scans, selected),
        css_needed = false,
    }
    self:_scheduleGuarded(dl, function() self:_footnoteStep(dl) end)
end

function Downloader:_finishChapter(dl)
    if dl.cancelled then self:_step(dl); return end
    if not dl.current then return end
    local chapter = dl.current.chapter
    local cache = self.settings:get("cache")
    local stage_text
    if cache.download_book_images then
        stage_text = T(_("Downloading images · chapter %1/%2"), tostring(dl.index), tostring(dl.total))
    else
        stage_text = T(_("Processing chapter %1/%2"), tostring(dl.index), tostring(dl.total))
    end
    self:_setStage(dl,
        stage_text, dl.index - 0.1)
    local started = time.now()
    local ok, result = pcall(function()
        local function finalize()
            local xhtml, assets = Content.finalize_single_chapter_content(
                self.client, self.settings, dl.book, chapter, dl.current.xhtml, dl.state)
            return { xhtml = xhtml, assets = assets, state = dl.state }
        end
        -- Only a chapter with images to fetch needs the subprocess (a fork per chapter).
        if cache.download_book_images and Content.chapter_needs_image_fetch(chapter, dl.current.xhtml) then
            return self:_runInterruptible(dl, finalize)
        end
        return finalize()
    end)
    if dl.cancelled then self:_step(dl); return end
    self:_perf(dl, "images_and_finalize", started, "ok=", tostring(ok))
    if not ok then
        self:_failChapter(dl, result)
        return
    end
    local xhtml, chapter_assets = result.xhtml, result.assets
    dl.state = result.state
    local uid = tostring(chapter.chapterUid or dl.index)
    if dl.resumable then
        Content.save_full_download_css(dl.workspace, dl.state.css)
        Content.save_full_download_chapter(dl.workspace, chapter, dl.index, xhtml)
        dl.completed[dl.index] = true
        dl.completed_count = dl.completed_count + 1
    else
        dl.bodies[uid] = xhtml
    end
    dl.assets_by_uid = dl.assets_by_uid or {}
    dl.assets_by_uid[uid] = chapter_assets or {}
    table.insert(dl.selected, chapter)
    if not dl.resumable then
        for _i, asset in ipairs(chapter_assets or {}) do
            table.insert(dl.assets, asset)
            dl.asset_bytes = (dl.asset_bytes or 0) + (tonumber(asset.size) or 0)
        end
    end
    logger.info("download assets staged:",
        "chapter=", tostring(dl.index) .. "/" .. tostring(dl.total),
        "chapter_assets=", tostring(#(chapter_assets or {})),
        "total_asset_bytes=", tostring(dl.asset_bytes or 0),
        "lua_kb=", string.format("%.1f", collectgarbage("count")))
    dl.current = nil
    dl.annotation = nil
    dl.index = dl.index + 1
    if dl.progress_dialog then
        dl.progress_dialog:reportProgress(dl.index - 1)
    end
    self:_scheduleNextChapter(dl)
end

function Downloader:_step(dl)
    if dl.cancelled then
        if dl.resumable then
            self:_preserveWorkspace(dl, dl.cancel_reason or "cancelled")
        else
            self:_releaseStandby(dl)
            self:_cleanupWorkspace(dl)
            self:_notifyCompletion(dl, false, dl.cancel_reason or "cancelled")
            self:_finishJob(dl)
        end
        if not dl.prefetch then
            self.show_transient(cancel_notice(dl))
        end
        return
    end

    if dl.index > dl.total then
        if #dl.selected == 0 then
            if dl.progress_dialog then
                dl.progress_dialog:close()
                dl.progress_dialog = nil
            end
            self:_releaseStandby(dl)
            self:_cleanupWorkspace(dl)
            logger.err("book download failed: no chapters downloaded")
            self:_notifyCompletion(dl, false, "no_chapters_downloaded")
            self:_finishJob(dl)
            if not dl.prefetch then
                self.show_info(_("No chapters were downloaded."))
            end
            return
        end
        -- A full-book cache must be complete. Saving the chapters that happened
        -- to succeed under the stable `full.epub` path makes KOReader present a
        -- structurally valid but truncated book and replaces any previous good
        -- cache. Explicit single- or multi-chapter jobs remain best-effort.
        if dl.suffix == "full" and #dl.failed > 0 then
            if dl.progress_dialog then
                dl.progress_dialog:close()
                dl.progress_dialog = nil
            end
            if dl.resumable then
                self:_preserveWorkspace(dl, "incomplete_full_book")
            else
                self:_releaseStandby(dl)
                self:_cleanupWorkspace(dl)
            end
            logger.warn(
                "full-book download aborted after chapter failures:",
                "success=", tostring(#dl.selected),
                "failed=", tostring(#dl.failed),
                "total=", tostring(dl.total)
            )
            if not dl.resumable then
                self:_notifyCompletion(dl, false, "incomplete_full_book")
                self:_finishJob(dl)
            end
            if not dl.prefetch then
                local message = dl.resumable
                    and "Full-book download paused: %1 of %2 chapters failed.\n\nCompleted chapters were kept. Choose Download full book again to continue."
                    or "Full-book download stopped: %1 of %2 chapters failed.\n\nNo incomplete EPUB was saved. Please retry the download."
                self.show_info(T(_(message), tostring(#dl.failed), tostring(dl.total)))
            end
            return
        end
        -- The in-memory completion map is only an optimization for skipping
        -- chapters. Before packaging, read every checkpoint marker again so a
        -- partially written or externally removed chapter can never result in
        -- a truncated EPUB.
        if dl.resumable and not dl.workspace_verified then
            local completed_count = self:_restoreFullDownloadCheckpoint(dl)
            if completed_count < dl.total then
                for chapter_index = 1, dl.total do
                    if not dl.completed[chapter_index] then
                        dl.index = chapter_index
                        break
                    end
                end
                dl.footnote_scans = {}
                dl.footnotes_done = false
                self:_setStage(dl,
                    T(_("Verifying downloaded chapters %1/%2"),
                        tostring(completed_count), tostring(dl.total)),
                    completed_count)
                self:_scheduleGuarded(dl, function() self:_step(dl) end)
                return
            end
            dl.workspace_verified = true
        end
        if dl.footnote_scans and not dl.footnotes_done then
            self:_startFootnotes(dl)
            return
        end
        self:_setStage(dl, _("Building EPUB..."), dl.total)
        local save_started = time.now()
        local ok, path, chapter_paths = pcall(function()
            if (dl.single_chapter or dl.separate_chapters) and Content.ensure_book_cover
                and not (Content.book_cover_path and Content.book_cover_path(self.settings, dl.book)) then
                -- Chapter files carry no cover: the book keeps one in its folder for the lock
                -- screen (airead.ui.book_cover_fallback), fetched once in a worker.
                pcall(self._runInterruptible, self, dl, function()
                    return Content.ensure_book_cover(self.client, self.settings, dl.book)
                end)
                if dl.cancelled then return end
            end
            if dl.single_chapter then
                local chapter = dl.selected[1]
                local uid = tostring(chapter.chapterUid or 1)
                return Content.save_chapter_epub(
                    self.settings, dl.book, chapter, dl.bodies[uid],
                    (dl.assets_by_uid and dl.assets_by_uid[uid]) or dl.assets,
                    dl.state.css
                )
            end
            if dl.separate_chapters then
                local paths = {}
                for chapter_index, chapter in ipairs(dl.selected) do
                    local uid = tostring(chapter.chapterUid or chapter_index)
                    paths[uid] = Content.save_chapter_epub(
                        self.settings, dl.book, chapter, dl.bodies[uid],
                        (dl.assets_by_uid and dl.assets_by_uid[uid]) or {},
                        dl.state.css
                    )
                end
                return paths[tostring(dl.selected[1].chapterUid or 1)], paths
            end
            local cover_data
            local cover_url = WeRead.normalize_cover_url(dl.book.cover)
            if cover_url and cover_url ~= "" then
                pcall(function()
                    cover_data = self:_runInterruptible(dl, function()
                        return self.client:get_binary(cover_url)
                    end)
                end)
            end
            if dl.cancelled then return end
            if dl.resumable then
                for chapter_index, chapter in ipairs(dl.chapters) do
                    if not Content.full_download_rendered_chapter_exists(
                        dl.workspace, chapter, chapter_index) then
                        error("missing rendered chapter " .. tostring(chapter_index))
                    end
                end
            end
            -- The whole book: "<书名>【完整版】", or the file it already has.
            local whole = dl.suffix == "full" and Content.full_epub_path
                and { path = Content.full_epub_path(self.settings, dl.book) } or nil
            return Content.save_book_epub(
                self.settings, dl.book,
                dl.resumable and dl.chapters or dl.selected,
                dl.resumable and { __workspace_text_dir = dl.workspace.rendered_text_dir } or dl.bodies,
                dl.suffix,
                dl.resumable and Content.full_download_workspace_assets(dl.workspace) or dl.assets,
                dl.state.css, cover_data, whole
            )
        end)
        if dl.cancelled then self:_step(dl); return end
        if ok then
            self:_cleanupWorkspace(dl)
        end
        self:_perf(dl, "save_epub", save_started, "ok=", tostring(ok),
            "single=", tostring(dl.single_chapter))
        if dl.progress_dialog then
            dl.progress_dialog:close()
            dl.progress_dialog = nil
        end
        self:_releaseStandby(dl)
        local books = self.settings:get("books", {})
        local book_id = dl.book.book_id or dl.book.bookId
        if book_id then
            local record = books[book_id]
            if not record then
                record = {}
                for key, value in pairs(dl.book) do record[key] = value end
            end
            local function apply_cache_result(target)
                target.annotation_documents = dl.book.annotation_documents or target.annotation_documents
                target.cached_chapters = target.cached_chapters or {}
                if not ok then return end
                if dl.single_chapter then
                    local chapter = dl.selected[1]
                    target.cached_chapters[tostring(chapter.chapterUid or 1)] = path
                elseif dl.separate_chapters then
                    for chapter_index, chapter in ipairs(dl.selected) do
                        local uid = tostring(chapter.chapterUid or chapter_index)
                        target.cached_chapters[uid] = chapter_paths[uid]
                    end
                else
                    local previous_full = target.cached_full_book
                        or target.cached_file
                    for uid, cached_path in pairs(target.cached_chapters) do
                        if cached_path == previous_full or cached_path == path then
                            target.cached_chapters[uid] = nil
                        end
                    end
                    target.cached_full_book = path
                    -- Keep cached_file as a compatibility alias for existing
                    -- installs and cache-management code. Single/partial
                    -- downloads must never overwrite it.
                    target.cached_file = path
                end
            end

            apply_cache_result(dl.book)
            if record ~= dl.book then apply_cache_result(record) end
            record.cache_dir = dl.book.cache_dir or record.cache_dir
            record.reader_url = record.reader_url
                or dl.book.reader_url or WeRead.reader_url(book_id)
            dl.book.reader_url = dl.book.reader_url or record.reader_url
            books[book_id] = record
            self.settings:set("books", books)
            self.settings:flush()
        end
        self.refresh_shelf()
        if not ok then
            logger.err("save downloaded book failed:", log_error(path))
            self:_notifyCompletion(dl, false, path)
            self:_finishJob(dl)
            if not dl.prefetch then
                self.show_info(T(_("Download failed:\n%1"), display_error(path)))
            end
            return
        end
        -- Add only a combined full-book EPUB to the local collection. In
        -- separate-chapter mode `path` is an individual chapter EPUB.
        if not dl.single_chapter and not dl.separate_chapters then
            pcall(function()
                local ReadCollection = require("readcollection")
                local COLLECTION_NAME = self.settings.collection_name or "airead"
                if not ReadCollection.coll then
                    ReadCollection:_read()
                end
                if not ReadCollection.coll[COLLECTION_NAME] then
                    ReadCollection:addCollection(COLLECTION_NAME)
                end
                if not ReadCollection:isFileInCollection(path, COLLECTION_NAME) then
                    ReadCollection:addItem(path, COLLECTION_NAME)
                    ReadCollection:write({ [COLLECTION_NAME] = true })
                end
            end)
        end
        if #dl.failed > 0 then
            logger.warn(
                "book download completed with skipped chapters:",
                "success=", tostring(#dl.selected),
                "failed=", tostring(#dl.failed)
            )
        else
            logger.info("book download completed:", "chapters=", tostring(#dl.selected))
        end
        local completion_text
        if #dl.failed > 0 then
            completion_text = T(
                _("Downloaded %1 chapters; %2 failed.\n\nBook saved:\n%3\n\nRead now?"),
                tostring(#dl.selected), tostring(#dl.failed), path
            )
        else
            completion_text = T(_("Downloaded %1 chapters.\n\nBook saved:\n%2\n\nRead now?"), tostring(#dl.selected), path)
        end
        if dl.annotation_failed_batches > 0 then
            completion_text = completion_text .. "\n\n" .. T(
                _("%1 thought batch(es) failed after retries; the EPUB contains the remaining available thoughts."),
                tostring(dl.annotation_failed_batches)
            )
        end
        if dl.footnote_stats and dl.footnote_stats.unresolved > 0 then
            completion_text = completion_text .. "\n\n" .. T(
                _("%1 footnote reference(s) could not be resolved and were kept as original links."),
                tostring(dl.footnote_stats.unresolved)
            )
        end
        if dl.footnote_stats and dl.footnote_stats.fallback > 0 then
            completion_text = completion_text .. "\n\n" .. T(
                _("%1 chapter(s) kept their original footnote markup after validation fallback."),
                tostring(dl.footnote_stats.fallback)
            )
        end
        self:_perf(dl, "download_total", dl.started_at,
            "success_chapters=", tostring(#dl.selected),
            "failed_chapters=", tostring(#dl.failed),
            "failed_thought_batches=", tostring(dl.annotation_failed_batches),
            "footnotes_converted=", tostring(dl.footnote_stats and dl.footnote_stats.converted or 0),
            "footnotes_unresolved=", tostring(dl.footnote_stats and dl.footnote_stats.unresolved or 0))
        if dl.open_on_complete then
            self:_notifyCompletion(dl, true, path)
            self:_finishJob(dl)
            self.open_file(path)
            return
        end
        self:_notifyCompletion(dl, true, path)
        self:_finishJob(dl)
        if dl.silent_completion then
            return
        end
        if not dl.offer_read then
            self.show_transient(
                T(_("Downloaded %1 chapters."), tostring(#dl.selected)), 2)
            return
        end
        StandbyGuard.when_awake(function()
            UIManager:show(ConfirmBox:new{
                text = completion_text,
                ok_text = _("Read now"),
                ok_callback = self.safe_callback(_("Read now"), function()
                    self.open_file(path)
                end),
                cancel_text = _("Close"),
            })
        end)
        return
    end

    if dl.resumable and self:_skipCompletedChapterBatch(dl) then return end

    local chapter = dl.chapters[dl.index]
    self:_setStage(dl,
        T(_("Downloading chapter %1/%2: %3"), tostring(dl.index), tostring(dl.total),
            chapter.title or tostring(chapter.chapterUid)),
        dl.index - 1)
    local started = time.now()
    dl.fetched = (dl.fetched or 0) + 1
    dl.fetch_started_at = started
    local session_before = dl.book.psvts_at
    local ok, result = pcall(function()
        return self:_runInterruptible(dl, function()
            -- The chapter's requests share one connection, closed when the worker is done.
            local function fetch(pool)
                local xhtml = Content.fetch_single_chapter_source(
                    self.client, self.settings, dl.book, chapter, dl.state)
                return { xhtml = xhtml, state = dl.state, book = reader_book(dl.book),
                    connections = pool and pool.stats.opened, reused = pool and pool.stats.reused }
            end
            if type(self.client.with_keepalive) == "function" then
                return self.client:with_keepalive(fetch)
            end
            return fetch(nil)
        end)
    end)
    if dl.cancelled then self:_step(dl); return end
    self:_perf(dl, "chapter_source", started, "ok=", tostring(ok),
        "reader_page=", tostring(ok and type(result) == "table" and type(result.book) == "table"
            and result.book.psvts_at ~= session_before),
        "connections=", tostring(ok and type(result) == "table" and result.connections or "?"),
        "reused=", tostring(ok and type(result) == "table" and result.reused or "?"))
    if not ok then
        self:_retryChapterSource(dl, result)
        return
    end
    local xhtml = result.xhtml
    dl.state = result.state
    apply_reader_book(dl.book, result.book)
    if dl.chapter_source_retries then
        dl.chapter_source_retries[tostring(chapter.chapterUid or dl.index)] = nil
    end
    local uid = tostring(chapter.chapterUid or dl.index)
    local scan_ok, scan = pcall(Footnotes.scan_chapter, xhtml, chapter)
    dl.footnote_scans = dl.footnote_scans or {}
    if scan_ok then
        dl.footnote_scans[uid] = scan
    else
        logger.warn("footnote scan failed; chapter will keep original footnote markup:",
            "chapter_uid=", uid, "error=", log_error(scan))
    end
    dl.current = { chapter = chapter, xhtml = xhtml }
    self:_finishChapter(dl)
end

return Downloader
