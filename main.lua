local Event = require("ui/event")
local logger = require("airead.lib.logger")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")

local Client = require("airead.lib.client")
local BackgroundWorker = require("airead.lib.background_worker")
local Content = require("airead.lib.content")
local Downloader = require("airead.lib.downloader")
local ExternalAnnotationsDB = require("airead.lib.external_annotations_db")
local Integrations = require("airead.integrations.init")
local LibraryDB = require("airead.lib.library_db")
local Mixin = require("airead.lib.mixin")
local Migrations = require("airead.lib.migrations")
-- Startup work done in this KOReader process (see init).
local process_started = false
-- The settings, once per process: ReaderUI and FileManager each make a plugin instance, and work
-- started in one ends in the next (a progress upload answered after its book closed, a download).
-- With an object each, the older instance wrote back what it had read before the newer one saved.
local process_settings
local PluginUtil = require("airead.lib.plugin_util")
local ProgressSync = require("airead.lib.progress_sync")
local ProgressSyncDialog = require("airead.ui.progress_sync_dialog")
local QRLogin = require("airead.lib.qr_login")
local ReadReport = require("airead.lib.read_report")
local ReaderAnchor = require("airead.lib.reader_anchor")
local ReadingTimeLedger = require("airead.lib.reading_time_ledger")
local Settings = require("airead.lib.settings")
local Updater = require("airead.lib.updater")
local UpdaterUI = require("airead.ui.updater")
local WorkerSettings = require("airead.lib.worker_settings")

local _ = PluginUtil.tr

local WeReadPlugin = WidgetContainer:extend{
    name = "airead",
    is_doc_only = false,
    version = "1.2.0-beta.13",
}

-- Stable entry point used by third-party launchers such as SimpleUI and ZenUI.
function WeReadPlugin:openBookshelf()
    return self:showBookshelf()
end

-- Both SimpleUI and ZenUI discover conventional plugin launch methods.
function WeReadPlugin:launch()
    return self:openBookshelf()
end

function WeReadPlugin:onZenUIReady()
    Integrations.onZenUIReady(self)
    return true
end

function WeReadPlugin:init()
    math.randomseed(os.time())
    process_settings = process_settings or Settings:new()
    self.settings = process_settings
    self.external_annotations_db = ExternalAnnotationsDB:new(self.settings)
    self.library_db = LibraryDB:new(self.settings)
    -- 字体大小 of the App interface (设置 → 字体大小).
    pcall(function() require("airead.ui.app.theme").setFontScale(self:appFontScale()) end)
    local updater = Updater:new{
        settings = self.settings,
        current_version = self.version,
    }
    self.updater = UpdaterUI:new{
        updater = updater,
        settings = self.settings,
        is_connected = function()
            return self:isNetworkConnected()
        end,
        refresh_ui = function()
            self:refreshUI()
        end,
    }
    self.client = Client:new(self.settings)
    self.prefetch_worker = BackgroundWorker:new{
        temp_dir = self.settings.data_dir .. "/workers",
        -- A soft launch gate, not a reservation: fork uses copy-on-write and
        -- normally consumes far less than this on a 512 MB Kindle.
        min_available_kb = 64 * 1024,
    }
    -- 章节版 downloads (airead.lib.range_worker) run in their own worker: a chapter or
    -- annotation prefetch waiting in the shared one must not replace them.
    self.range_worker = BackgroundWorker:new{
        temp_dir = self.settings.data_dir .. "/workers",
        min_available_kb = 64 * 1024,
    }
    self.downloader = Downloader:new{
        client = self.client,
        settings = self.settings,
        background_worker = self.prefetch_worker,
        range_worker = self.range_worker,
        show_info       = function(text) self:showInfo(text) end,
        show_transient  = function(text, timeout) self:showTransientInfo(text, timeout) end,
        refresh_ui      = function() self:refreshUI() end,
        refresh_shelf   = function() self:refreshShelfCacheIndicators() end,
        open_file       = function(path) self:openFile(path) end,
        safe_callback   = function(label, fn) return self:safeCallback(label, fn) end,
        require_login   = function(cookie, api_key) return self:requireLogin(cookie, api_key) end,
        run_online_task = function(label, fn)
            return self:runOnlineTask(label, fn)
        end,
        is_connected = function()
            return self:isNetworkConnected()
        end,
    }
    -- Once per KOReader process, not per plugin instance (each FileManager and ReaderUI makes
    -- one): the recovery removes download leftovers, which would include a download still
    -- running in the previous instance (a chapter prefetched while reading, a book meanwhile).
    if not process_started then
        process_started = true
        -- The diagnostics log (问题反馈 → 导出诊断信息) starts each session with what ran where
        -- and how it is set up; a freeze while KOReader starts shows too.
        local Diagnostics = require("airead.lib.diagnostics")
        Diagnostics.record("plugin_start", self:diagnosticsEnvironment())
        Diagnostics.watch("start")
        Migrations.run(self.settings, self.client)
        -- Installs from before data owners were kept: the account logged in now owns what waits.
        require("airead.lib.account_data").adopt(self.settings)
        -- The lock screen's cover for chapter files (they carry none): KOReader's cover lookup
        -- falls back to the book's cover kept in its folder.
        local ok_info, BookInfo = pcall(require, "apps/filemanager/filemanagerbookinfo")
        if ok_info then pcall(require("airead.ui.book_cover_fallback").install, BookInfo) end
        self.external_annotations_db:migrateLegacySettings()
        if self.downloader.recover then
            self.downloader:recover()
        end
        -- 启动时打开 aiRead (我的 → 设置): KOReader started into its file manager, not into a
        -- book. On the first tick the App is shown in the first paint, over the file manager.
        if self.settings:get("open_app_on_start") == true and not (self.ui and self.ui.document) then
            UIManager:nextTick(function() self:openAiReadApp() end)
        end
    end
    -- Dedicated worker so QR long polls (~55 s each) neither block the UI nor queue
    -- behind prefetch jobs. Shares the prefetch temp dir (created above).
    self.login_worker = BackgroundWorker:new{
        temp_dir = self.settings.data_dir .. "/workers",
    }
    -- The progress checks' own worker: they never wait behind a download.
    self.sync_worker = BackgroundWorker:new{
        temp_dir = self.settings.data_dir .. "/workers",
        min_available_kb = 64 * 1024,
    }
    self.qr_login = QRLogin:new(self, self.client, self.settings, self.login_worker)
    self.read_report = ReadReport:new{
        settings = self.settings,
        client = self.client,
        library_db = self.library_db,
        scheduler = UIManager,
        get_document = function()
            return self.ui and self.ui.document
        end,
        detect_book = function()
            return self:detectWeReadBook()
        end,
        position_provider = function(book_id)
            if not self.progress_sync then
                return nil, "progress_sync_initializing", true
            end
            return self.progress_sync:position_for_report(book_id)
        end,
        -- Reading time while offline: kept per book and day, reported once back online.
        offline_ledger = {
            add = function(_ledger, book_id, seconds, now)
                local rows = self.library_db:loadOfflineReading()
                ReadingTimeLedger.add(rows, book_id, seconds, now)
                self.library_db:saveOfflineReading(rows)
                if self.reading_backfill then self.reading_backfill:start() end
            end,
        },
        -- The report tick runs on the UI loop: NetworkMgr:isOnline() would look a name up
        -- there (blocking), and a woken Kindle's link looks up while its Wi-Fi is gone. The link
        -- and a recent lookup made in a child process decide (airead.lib.net_probe).
        is_online = function()
            return self:backgroundNetworkReady()
        end,
    }
    self.progress_sync = ProgressSync:new{
        settings = self.settings,
        client = self.client,
        scheduler = UIManager,
        get_document = function()
            return self.ui and self.ui.document
        end,
        get_footer = function()
            return self.ui and self.ui.view and self.ui.view.footer
        end,
        detect_book = function()
            return self:detectWeReadBook()
        end,
        get_book = function(book_id)
            -- That book's files only (get("books") decodes every record).
            return self.settings:get_book(book_id)
        end,
        get_chapters = function(book)
            return self:ensureChaptersLoaded(book)
        end,
        read_chapters = function(book)
            local chapters = Content.load_catalog_cache(self.client, self.settings, book)
            if type(chapters) == "table" and #chapters > 0 then return chapters end
            return self.library_db and self.library_db:getChapters(book.book_id or book.bookId) or nil
        end,
        refresh_catalog = function(book_id)
            local book = self.settings:get("books", {})[tostring(book_id)]
            if type(book) ~= "table" then
                return nil, "book_not_found"
            end
            local ok, chapters_or_err = pcall(function()
                Content.ensure_reader_state(self.client, book)
                return Content.fetch_catalog(self.client, book)
            end)
            if not ok then
                return nil, chapters_or_err
            end
            local chapters = chapters_or_err
            if type(chapters) ~= "table" or #chapters == 0 then
                return nil, "catalog_unavailable"
            end
            local cache_ok, cache_err = Content.save_catalog_cache(
                self.client, self.settings, book, chapters)
            if not cache_ok then
                logger.warn("save chapter catalog cache failed:",
                    PluginUtil.log_error(cache_err))
            end
            if self.library_db then
                self.library_db:putChapters(book_id, chapters)
            end
            return chapters
        end,
        get_file_context = function(book, path)
            return self:getChapterInfoFromFile(book, path)
        end,
        run_online = function(kind, callback, run_options)
            -- The kind (progress_pull, progress_upload, progress_flush) names the task in the
            -- diagnostics log.
            local options = { task = kind }
            for key, value in pairs(run_options or {}) do options[key] = value end
            return self:runOnlineTask(
                _("Sync progress"), callback, nil, options)
        end,
        upload_position = function(book_id, position, elapsed_seconds)
            return self.read_report:upload_position(
                book_id, position, elapsed_seconds)
        end,
        upload_position_async = function(book_id, position, elapsed_seconds, on_done, options)
            return self.read_report:upload_position_async(
                book_id, position, elapsed_seconds, on_done, options)
        end,
        -- The check's requests in a child process: on KOReader's thread they froze a Kindle woken
        -- in a network for seconds (several requests, and the renewal of an expired session).
        -- What the child renewed comes back as from the other workers (airead.lib.worker_settings).
        fetch_remote_async = function(book_id, chapters, on_done)
            local worker = self.sync_worker
            if not (worker and worker:available()) then return false end
            local expected = WorkerSettings.fingerprint(self.settings)
            local started = worker:start{
                kind = "progress_pull",
                queue = true,
                timeout = 60,
                task = function()
                    local renewed = WorkerSettings.capture(self.settings)
                    local remote, err = self.progress_sync:_fetch_remote(book_id, chapters)
                    return { remote = remote, error = err ~= nil and tostring(err) or nil, auth = renewed() }
                end,
                on_done = function(result)
                    local value = type(result) == "table" and result.ok and type(result.value) == "table"
                        and result.value or nil
                    if value and type(value.auth) == "table" then
                        WorkerSettings.merge(self.settings, expected, value.auth)
                    end
                    if value then return on_done(value.remote, value.error) end
                    on_done(nil, type(result) == "table" and tostring(result.error or "worker failed") or "worker failed")
                end,
            }
            return started == true
        end,
        goto_fraction = function(fraction)
            -- Not rounded to a whole percent: that is several pages in a long book.
            local percent = math.max(0, math.min(1, tonumber(fraction) or 0)) * 100
            return pcall(function()
                if self.ui and self.ui.rolling
                    and self.ui.rolling.onGotoPercent then
                    self.ui.rolling:onGotoPercent(percent)
                elseif self.ui then
                    self.ui:handleEvent(Event:new("GotoPercent", percent))
                else
                    error("reader unavailable")
                end
            end)
        end,
        open_chapter = function(book, chapter)
            return self:openProgressTargetChapter(book, chapter)
        end,
        -- Precise positions (reflowable documents only): the text at the top of the page,
        -- located in the chapter source cached at download.
        capture_anchor = function()
            if not (self.ui and self.ui.rolling and self.ui.document) then return nil end
            return ReaderAnchor.capture(self.ui.document)
        end,
        get_chapter_source = function(book, chapter_uid)
            local book_id = book and (book.book_id or book.bookId)
            if not book_id then return nil end
            return self:weReadAnnotationStore():get(
                tostring(book_id), "original", tostring(chapter_uid))
        end,
        goto_position = function(target)
            if not (self.ui and self.ui.rolling and self.ui.document) then
                return false, "not_reflowable"
            end
            local found, reason = ReaderAnchor.find(self.ui.document, target)
            if not found then return false, reason end
            if found.xpointer then
                -- The marker shows the line of a found text for a moment.
                self.ui:handleEvent(Event:new("GotoXPointer", found.xpointer,
                    found.how == "text" and found.xpointer or nil))
            else
                self.ui:handleEvent(Event:new("GotoPercent", found.percent))
            end
            return true, found.how
        end,
        is_online = function()
            return self:isNetworkConnected()
        end,
        -- 撤回 after following the cloud position: the chapter file left, or the page in this one.
        open_file = function(path)
            self:openFile(path)
        end,
        goto_xpointer = function(xpointer)
            if not (self.ui and self.ui.document) then return false end
            self.ui:handleEvent(Event:new("GotoXPointer", xpointer))
            return true
        end,
        notify = function(code, data)
            ProgressSyncDialog.notify(code, data)
        end,
    }
    -- Background work refused while the network was not known usable (a woken Kindle) goes on
    -- once a lookup finds it usable: the open book's check first.
    require("airead.lib.net_probe").set_listener(function()
        if self.progress_sync then self.progress_sync:recheck_if_unverified() end
    end)
    self:startReadingTimeBackfill()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    self.integrations = Integrations
    self.integrations.register(self)
    local read_report = self.settings:get("read_report")
    if read_report.enabled
        and read_report.mode == "manual"
        and read_report.book_id ~= ""
        and read_report.report_on_open == false then
        self.read_report:maybe_start("plugin_start")
    end
    self._reader_session_gen = 0
    self.updater:schedule_auto_check()
    logger.info("initialized:", "version=", self.version)
    updater:cleanup_backup()
    self:maybeReopenAiReadApp()
end

Mixin.apply(WeReadPlugin, {
    (require("airead.ui.common")),
    (require("airead.ui.menu")),
    (require("airead.ui.cache")),
    (require("airead.ui.read_report")),
    (require("airead.ui.library")),
    (require("airead.ui.range_reader")),
    (require("airead.ui.annotations_controller")),
    (require("airead.ui.xpointer_overlay_controller")),
    (require("airead.ui.annotation_sync_controller")),
    (require("airead.ui.annotation_switches")),
    (require("airead.ui.own_notes_controller")),
    (require("airead.ui.reader_navigation")),
    (require("airead.lib.reader_lifecycle")),
    (require("airead.ui.app_controller")),
    (require("airead.ui.reader_chrome")),
    (require("airead.ui.ai_ask")),
    (require("airead.ui.friend_thoughts")),
    (require("airead.ui.note_sync")),
    (require("airead.ui.app_settings")),
    (require("airead.ui.reading_stats_controller")),
    (require("airead.ui.app_downloads")),
    (require("airead.ui.reader_toc")),
    (require("airead.ui.app_shelf_add")),
    (require("airead.ui.app_cache")),
    (require("airead.ui.app_local_books")),
})

return WeReadPlugin
