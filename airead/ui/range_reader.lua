--[[--
Reading a book's 章节版 files (plugin mixin; airead.lib.range_plan). A chapter opens in the file
holding it, or is downloaded (with the chapters between it and a file near it) into one; the
previous and next chapter stay inside the file and go on in the neighbouring file at its ends.
While the reader reads, the chapters after it are downloaded in the background (相邻章节预加载)
into the same file, which the reader takes up when it gets to the end of what it has open
(airead.lib.range_files puts the new file in place when KOReader lets go of the old one).
]]

local ConfirmBox = require("ui/widget/confirmbox")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local Content = require("airead.lib.content")
local Diagnostics = require("airead.lib.diagnostics")
local Downloader = require("airead.lib.downloader")
local PluginUtil = require("airead.lib.plugin_util")
local RangeFiles = require("airead.lib.range_files")
local RangePlan = require("airead.lib.range_plan")
local ReaderAnchor = require("airead.lib.reader_anchor")
local StandbyGuard = require("airead.lib.standby_guard")
local WeRead = require("airead.lib.protocol")
local logger = require("airead.lib.logger")

local _ = PluginUtil.tr
local T = PluginUtil.T
local file_exists = PluginUtil.file_exists

local M = {}

-- Whether the plugin instance's own screen is still there: its reader with a document, or the
-- file manager KOReader shows. A download finishes in the instance that started it; a reader
-- closed since keeps no document and has no openFile (opening through it ended KOReader).
local function screen_alive(plugin)
    local ui = plugin.ui
    if not ui then return false end
    if ui.document then return true end
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return type(FileManager) == "table" and FileManager.instance == ui
end

-- A chapter to show once its file has opened: { path, uid, remember, created_at }. Kept for the
-- whole process: the file opens in another plugin instance.
local pending_open
local PENDING_OPEN_SECONDS = 120
-- Reading ahead: start when fewer chapters than this are left after the one being read...
local READ_AHEAD_LEFT = 3
-- ...and fetch at least this many (相邻章节预加载 may ask for more).
local READ_AHEAD_BATCH = 10
-- After a failed read-ahead, wait this long before trying again.
local READ_AHEAD_RETRY_SECONDS = 120
-- Not in the first seconds after a file opens: the open reads the databases the download's
-- process writes into (reader_lifecycle asks again a little later).
local READ_AHEAD_GRACE_SECONDS = 2

local function uid_of(chapter)
    return tostring(chapter and (chapter.chapterUid or chapter.chapterId) or "")
end

local function index_in(chapters, uid)
    for index, chapter in ipairs(chapters or {}) do
        if uid_of(chapter) == tostring(uid) then return index end
    end
    return nil
end

local function plan_has(file, uid)
    for _i, entry in ipairs(file and file.chapters or {}) do
        if uid_of(entry.chapter) == tostring(uid) then return true end
    end
    return false
end

local function job_has(job, uid)
    for _i, file in ipairs(job and job.range and job.range.files or {}) do
        if plan_has(file, uid) then return true end
    end
    return false
end

--- The book's record as saved (its files change while it is read), and its catalogue.
function M:rangeBook(book)
    local book_id = book and (book.book_id or book.bookId)
    local record = book_id and self.settings.get_book and self.settings:get_book(book_id) or nil
    if type(record) ~= "table" then record = book end
    local chapters = self:ensureChaptersLoaded(record)
    if (type(chapters) ~= "table" or #chapters == 0) and type(book.chapters) == "table" then
        chapters = book.chapters
        record.chapters = chapters
    end
    return record, chapters
end

-- What the plan needs to know: the book's range workspace (chapters already fetched) and the
-- file open in the reader (a file joining it keeps its place).
local function plan_options(self, book, extra)
    local workspace = Content.range_workspace(self.settings, book)
    local options = {
        exists = file_exists,
        rendered = function(chapter, index) return Content.range_chapter_exists(workspace, chapter, index) end,
        prefer_path = self.ui and self.ui.document and self.ui.document.file or nil,
    }
    for key, value in pairs(extra or {}) do options[key] = value end
    return options
end

--- The open document when it is one of a book's 章节版 files: { book, book_id, chapters,
--- range, path }. Kept until the file or the book records change.
function M:rangeDocument()
    local document = self.ui and self.ui.document
    local path = document and document.file
    if not path then return nil end
    local generation = self.settings.books_generation or 0
    local known = self._range_document
    if known and known.path == path and known.generation == generation then return known.value end
    local value
    local book_id = self.detectWeReadBook and self:detectWeReadBook()
    if book_id and not WeRead.is_mp_book(book_id) then
        local book = self.settings.get_book and self.settings:get_book(book_id)
        local chapters = book and self:ensureChaptersLoaded(book)
        local range = type(chapters) == "table" and RangePlan.for_path(book, chapters, path, file_exists)
        if range then
            value = { book = book, book_id = tostring(book_id), chapters = chapters, range = range, path = path }
        end
    end
    self._range_document = { path = path, generation = generation, value = value }
    return value
end

--- The chapter at the top of the page in a range file: its catalogue index and DocFragment.
function M:rangeCurrentIndex(context)
    context = context or self:rangeDocument()
    local document = self.ui and self.ui.document
    if not context or not document then return nil end
    local ok, xpointer = pcall(document.getXPointer, document)
    local fragment = ok and ReaderAnchor.fragment_of(xpointer) or 1
    local index = context.range.first + math.max(1, fragment) - 1
    return math.min(index, context.range.last), fragment
end

-- Go to chapter `uid` in the open document (a 章节版 file), at its start.
function M:rangeGoto(uid, remember)
    local document = self.ui and self.ui.document
    local path = document and document.file
    if not path then return false end
    local book_id = self.detectWeReadBook and self:detectWeReadBook()
    local book = book_id and self.settings.get_book and self.settings:get_book(book_id)
    local descriptor = book and type(book.annotation_documents) == "table" and book.annotation_documents[path]
    local fragment
    for position, chapter in ipairs(descriptor and descriptor.chapters or {}) do
        if uid_of(chapter) == tostring(uid) then
            fragment = position
            break
        end
    end
    if not fragment then return false end
    if remember and self.ui.link then self.ui.link:addCurrentLocationToStack() end
    self.ui:handleEvent(Event:new("GotoXPointer", ("/body/DocFragment[%d]"):format(fragment)))
    return true
end

-- Open the 章节版 file `path` at chapter `uid` (in place when it is the open document).
function M:rangeOpenAt(path, uid, remember)
    local document = self.ui and self.ui.document
    if document and document.file == path then return self:rangeGoto(uid, remember) end
    pending_open = { path = path, uid = tostring(uid), created_at = os.time() }
    self:openFile(path)
    return true
end

-- The chapter (catalogue index) of the page KOReader saved for the 章节版 file of `range`
-- (DocFragment k is the file's chapter k), or nil when the file has no saved page.
local function saved_chapter_index(range)
    local ok, xpointer = pcall(function()
        local DocSettings = require("docsettings")
        if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(range.path) then return nil end
        return DocSettings:open(range.path).data.last_xpointer
    end)
    local fragment = ok and ReaderAnchor.fragment_of(xpointer) or nil
    return fragment and range.first + fragment - 1 or nil
end

--- Open the book again in its 章节版 file `path`, at chapter `uid` (where this device left it):
--- KOReader's saved page in the file when that page is in the chapter, else the chapter's start
--- (files joined since, or a file never opened). The file open in the reader opens as it is.
--- False when `path` is not the book's 章节版 file holding that chapter.
function M:rangeReopen(book, chapters, path, uid)
    local range = RangePlan.for_path(book, chapters, path, file_exists)
    local index = range and index_in(chapters, uid)
    if not index or index < range.first or index > range.last then return false end
    local open = self.ui and self.ui.document and self.ui.document.file
    local saved = open ~= path and saved_chapter_index(range) or nil
    logger.info("range reopen:", "chapter=", tostring(index), "file=", tostring(range.first) .. "-" .. tostring(range.last),
        "saved page in chapter=", tostring(saved), "open=", tostring(open == path))
    if open == path or saved == index then
        self:openFile(path)
        return true
    end
    return self:rangeOpenAt(path, uid)
end

--- Open `chapter` of `book` to read it: in the file holding it (going there in the open one),
--- else waiting for the download fetching it, else downloading it into a 章节版 file.
-- opts: remember (a jump: KOReader's location history keeps the place left), on_failed(reason).
function M:openWeReadChapter(book, chapter, opts)
    opts = opts or {}
    local record, chapters = self:rangeBook(book)
    local uid = uid_of(chapter)
    local index = index_in(chapters, uid)
    local function failed(reason)
        if opts.on_failed then pcall(opts.on_failed, reason) end
        return false
    end

    -- The open file's new version holds it: reopen the file (KOReader lets go of it and the
    -- new one is put in place), at that chapter.
    local open_path = self.ui and self.ui.document and self.ui.document.file
    local waiting = open_path and RangeFiles.waiting(open_path)
    if waiting and plan_has(waiting.file, uid) then
        pending_open = { path = open_path, uid = uid, created_at = os.time() }
        Diagnostics.mark("open")
        self.ui:reloadDocument()
        return true
    end
    local range = index and RangePlan.find(record, chapters, uid, file_exists)
    if range then return self:rangeOpenAt(range.path, uid, opts.remember) end
    local cached = record.cached_chapters and record.cached_chapters[uid]
    if cached and file_exists(cached) then
        self:openFile(cached)
        return true
    end
    if not index then
        -- Not in the catalogue: one chapter file, the old way.
        return self:downloadChapterAndRead(record, chapter)
    end

    -- Being downloaded: wait for it.
    local book_id = record.book_id or record.bookId
    local job = Downloader.rangeJob(book_id)
    -- Downloaded: open it (once more through here; a chapter that could not be fetched stops
    -- there instead of being downloaded again). A download can end while the Kindle shows its
    -- lock screen: nothing opens over it, the chapter waits until the device is awake.
    local reopen = function(ok, reason)
        StandbyGuard.when_awake(function()
            -- The reader was left meanwhile: the chapter is kept for later, nothing opens.
            if not screen_alive(self) then return end
            if not ok then return failed(reason) end
            local next_opts = {}
            for key, value in pairs(opts) do next_opts[key] = value end
            next_opts.retried = true
            UIManager:scheduleIn(0.1, function() self:openWeReadChapter(record, chapter, next_opts) end)
        end)
    end
    if job and job_has(job, uid) then
        if self.downloader:promoteRange(book_id, reopen) then return true end
    end
    if self.downloader:promotePrefetch(record, chapter) then return true end
    if opts.retried then
        self:showInfo(_("This chapter could not be downloaded."))
        return failed("not_downloaded")
    end

    -- Download it, with the chapters between it and a file a few chapters away; far from every
    -- file it starts one of its own. Planned on what is downloaded already (the new version of
    -- a file waiting for the reader included).
    local planning = RangeFiles.with_waiting(record, book_id)
    local plan = RangePlan.plan(planning, chapters, index, index, plan_options(self, record))
    if plan and plan.far then
        plan = RangePlan.plan(planning, chapters, index, index, plan_options(self, record, { separate = true }))
    end
    if not plan then return failed("no_catalog") end
    return self.downloader:startRange(record, chapters, plan, { on_complete = reopen })
end

------------------------------------------------------------------------------
-- The reader's side.

--- After a file opened: go to the chapter it was opened for. Before progress sync looks at
--- the position (reader_lifecycle onReaderReady).
function M:onRangeReaderReady()
    self._range_document = nil
    self._read_ahead_fragment = nil
    local pending = pending_open
    pending_open = nil
    local path = self.ui and self.ui.document and self.ui.document.file
    if not pending then return false end
    if pending.path ~= path or os.time() - pending.created_at > PENDING_OPEN_SECONDS then
        logger.info("range: chapter to open dropped:", pending.path ~= path and "another file opened" or "too late")
        return false
    end
    local went = self:rangeGoto(pending.uid, false)
    if not went then logger.info("range: chapter to open not in the file:", tostring(pending.uid)) end
    return went
end

--- KOReader closed a file and saved its settings (airead.lib.reader_lifecycle): a new version
--- of it waiting goes in place now.
function M:onRangeCloseDocument(path)
    self._range_document = nil
    self._range_opened = nil
    if not path then return false end
    local installed = RangeFiles.release(path,
        function() return self.settings:get("books", {}) end,
        function(books)
            self.settings:set("books", books)
            self.settings:flush()
        end)
    if installed then logger.info("range file put in place:", path) end
    return installed
end

--- The chapter after (delta 1) or before (-1) the one being read in a 章节版 file, or nil
--- and whether the book ends there.
function M:rangeAdjacentChapter(delta)
    local context = self:rangeDocument()
    if not context then return nil end
    local index = self:rangeCurrentIndex(context)
    local target = index and context.chapters[index + delta]
    return target, context
end

--- At the end of a 章节版 file's content: the next chapter (in its new version, the next file
--- or a download). False when the book has no more chapters.
function M:rangeContinue()
    local context = self:rangeDocument()
    if not context then return nil end
    local target = context.chapters[context.range.last + 1]
    if not target then return false end
    self:openWeReadChapter(context.book, target)
    return true
end

-- How many chapters 相邻章节预加载 keeps ahead, or nil when it is off.
local function read_ahead_count(self)
    local cache = self.settings:get("cache", {})
    if type(cache) ~= "table" or cache.auto_prefetch_next_chapter ~= true then return nil end
    return math.max(READ_AHEAD_BATCH, math.floor(tonumber(cache.prefetch_chapter_count) or 1))
end

--- While a 章节版 file is read: when few chapters are left after the one being read, download
--- the next ones in the background (相邻章节预加载). Cheap on a page turn: only a new chapter
--- is looked at.
function M:maybeReadAhead()
    local context = self:rangeDocument()
    if not context then return false end
    local index, fragment = self:rangeCurrentIndex(context)
    if not index or fragment == self._read_ahead_fragment then return false end
    local opened = self._range_opened
    if not opened or opened.path ~= context.path then
        self._range_opened = { path = context.path, at = os.time() }
        return false
    end
    if os.time() - opened.at < READ_AHEAD_GRACE_SECONDS then return false end
    self._read_ahead_fragment = fragment
    local count = read_ahead_count(self)
    if not count or context.range.last - index >= READ_AHEAD_LEFT then return false end
    if context.range.last >= #context.chapters then return false end
    if RangeFiles.waiting(context.path) or Downloader.rangeJob(context.book_id) then return false end
    if self._read_ahead_failed_at and os.time() - self._read_ahead_failed_at < READ_AHEAD_RETRY_SECONDS then
        return false
    end
    if self.isNetworkConnected and not self:isNetworkConnected() then return false end
    local book = self.settings:get_book(context.book_id) or context.book
    local range = RangePlan.for_path(book, context.chapters, context.path, file_exists)
    local plan = range and RangePlan.extension(book, context.chapters, range, count, plan_options(self, book))
    if not plan or #plan.files == 0 then return false end
    local title = book.title or ""
    logger.info("reading ahead:", "book_id=", context.book_id, "chapters=", tostring(#plan.fetch))
    return self.downloader:startRange(book, context.chapters, plan, {
        silent = true,
        on_complete = function(ok, value)
            if ok then
                self._read_ahead_failed_at = nil
                if type(value) == "table" and (tonumber(value.fetched) or 0) > 0 and self.showPrefetchNotice then
                    -- Not over the lock screen (the read-ahead goes on while the Kindle is locked).
                    StandbyGuard.when_awake(function()
                        self:showPrefetchNotice(T(_("Downloaded the next %1 chapters of %2"), value.fetched, title), 1)
                    end)
                end
            elseif value ~= "manual_download" and value ~= "busy" then
                self._read_ahead_failed_at = os.time()
            end
        end,
    })
end

--- 相邻章节预加载 while a book is read one chapter per file (downloads of older versions): the
--- chapters after chapter `index` that no file holds yet come into a 章节版 file in the
--- background. False when there is nothing to do.
function M:readAheadAfter(book, chapters, index)
    local count = read_ahead_count(self)
    if not count or type(chapters) ~= "table" or not index then return false end
    local first = index + 1
    while chapters[first] and file_exists(book.cached_chapters and book.cached_chapters[uid_of(chapters[first])]) do
        first = first + 1
    end
    local last = math.min(#chapters, index + count)
    if first > last then return false end
    local book_id = book.book_id or book.bookId
    if Downloader.rangeJob(book_id) then return false end
    if self._read_ahead_failed_at and os.time() - self._read_ahead_failed_at < READ_AHEAD_RETRY_SECONDS then
        return false
    end
    local planning = RangeFiles.with_waiting(book, book_id)
    local plan = RangePlan.plan(planning, chapters, first, last, plan_options(self, book, { gap_limit = 0 }))
    if plan and plan.far then
        plan = RangePlan.plan(planning, chapters, first, last, plan_options(self, book, { separate = true }))
    end
    if not plan or #plan.files == 0 then return false end
    logger.info("reading ahead after a chapter file:", "book_id=", tostring(book_id), "chapters=", tostring(#plan.fetch))
    return self.downloader:startRange(book, chapters, plan, {
        silent = true,
        on_complete = function(ok, value)
            if ok then
                self._read_ahead_failed_at = nil
            elseif value ~= "manual_download" and value ~= "busy" then
                self._read_ahead_failed_at = os.time()
            end
        end,
    })
end

------------------------------------------------------------------------------
-- 下载章节范围: chapters first..last of the catalogue into 章节版 files.

--- Download chapters first..last (catalogue indices) of `book`; far from the chapters already
--- downloaded, ask whether to fill the chapters between. on_done(ok) after the download.
function M:downloadChapterRange(book, chapters, first, last, on_done)
    local record = self:rangeBook(book)
    first, last = math.min(first, last), math.max(first, last)
    local function finish(ok)
        if on_done then pcall(on_done, ok) end
    end
    local function start(plan)
        if not plan or #plan.files == 0 then
            self:showTransientInfo(_("These chapters are already downloaded."), 2)
            return finish(true)
        end
        self.downloader:startRange(record, chapters, plan, {
            -- The list refreshed and the question asked once the device is awake (not over
            -- the lock screen).
            on_complete = function(ok, value) StandbyGuard.when_awake(function()
                finish(ok)
                if not ok then return end
                local opened = chapters[first]
                UIManager:show(ConfirmBox:new{
                    text = T(_("Downloaded chapters %1–%2 (%3 newly downloaded).\n\nRead now?"), first, last,
                        tostring(type(value) == "table" and value.fetched or 0)),
                    ok_text = _("Read now"),
                    ok_callback = function() self:openWeReadChapter(record, opened) end,
                    cancel_text = _("Close"),
                })
            end) end,
        })
    end
    local planning = RangeFiles.with_waiting(record)
    local function plan_for(extra)
        return RangePlan.plan(planning, chapters, first, last, plan_options(self, record, extra))
    end
    local plan = plan_for({ gap_limit = RangePlan.MANUAL_GAP_LIMIT })
    if not plan then return finish(false) end
    if not plan.far then return start(plan) end
    local dialog
    dialog = require("ui/widget/buttondialog"):new{
        title = T(_("Chapters %1–%2 are %3 chapters away from the chapters already downloaded. Download the chapters between too, so the reading goes on from one to the other?"),
            first, last, plan.far.gap),
        buttons = {
            { { text = T(_("Download the %1 chapters between too"), plan.far.gap), callback = function()
                UIManager:close(dialog)
                start(plan_for({ merge_far = true }))
            end } },
            { { text = _("Keep them in a separate file"), callback = function()
                UIManager:close(dialog)
                start(plan_for({ separate = true }))
            end } },
            { { text = _("Cancel"), callback = function()
                UIManager:close(dialog)
                finish(false)
            end } },
        },
    }
    UIManager:show(dialog)
end

--- 下载后续章节 (reading toolbar): the next 10 / 50 chapters after the one being read, or
--- a range picked from the chapter list.
function M:chromeDownloadAhead()
    local book = self.chromeBook and self:chromeBook()
    if not book then return end
    local record, chapters = self:rangeBook(book)
    if type(chapters) ~= "table" or #chapters == 0 then
        self:showTransientInfo(_("No chapters available."), 2)
        return
    end
    local context = self.chromeChapterContext and self:chromeChapterContext()
    local current = context and context.index or 0
    local dialog
    local buttons = {}
    for _i, count in ipairs({ 10, 50 }) do
        local first, last = current + 1, math.min(#chapters, current + count)
        if first <= last then
            buttons[#buttons + 1] = { { text = T(_("The next %1 chapters"), last - first + 1), callback = function()
                UIManager:close(dialog)
                self:downloadChapterRange(record, chapters, first, last)
            end } }
        end
    end
    buttons[#buttons + 1] = { { text = _("Choose chapters…"), callback = function()
        UIManager:close(dialog)
        self:showChapterDownloadSelection(record, chapters)
    end } }
    buttons[#buttons + 1] = { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } }
    dialog = require("ui/widget/buttondialog"):new{ title = _("Download chapters"), buttons = buttons }
    UIManager:show(dialog)
end

--- Test hook: the chapter waiting for its file to open.
function M._pendingOpen() return pending_open end

return M
