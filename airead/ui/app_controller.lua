--[[--
App-style UI controller (plugin mixin): opens the store / shelf / me shell and
provides its data and actions on top of the existing services (library DB,
client, cover cache, book pages, menus).
]]

local UIManager = require("ui/uimanager")
local PluginUtil = require("airead.lib.plugin_util")
local AccountModel = require("airead.lib.app.account_model")
local ArticlesModel = require("airead.lib.app.articles_model")
local DerivedLogin = require("airead.lib.derived_login")
local Diagnostics = require("airead.lib.diagnostics")
local FinishState = require("airead.lib.app.finish_state")
local NetErrors = require("airead.lib.net_errors")
local RateLimit = require("airead.lib.rate_limit")
local Content = require("airead.lib.content")
local ProfileModel = require("airead.lib.app.profile_model")
local RewardsModel = require("airead.lib.app.rewards_model")
local StoreModel = require("airead.lib.app.store_model")
local BookReviews = require("airead.lib.book_reviews")
local WeRead = require("airead.lib.protocol")
local logger = require("airead.lib.logger")

local _ = PluginUtil.tr
local T = PluginUtil.T

-- Survives the plugin instance: ReaderUI and FileManager each get their own.
local AppState = { reopen_tab = nil }

local M = {}

function M:openAiReadApp(tab)
    if self.app_shell and not self.app_shell.closed then
        self.app_shell:switchTab(tab or self.app_shell.active)
        return
    end
    local AppShell = require("airead.ui.app.shell")
    local started = Diagnostics.now_ms()
    self.app_shelf_snapshot = nil
    self.app_shell = AppShell:new{
        tabs = {
            { name = "store", icon = "compass", view = require("airead.ui.app.store_tab"):new(self) },
            { name = "shelf", icon = "books", view = require("airead.ui.app.shelf_tab"):new(self) },
            { name = "me", icon = "person", view = require("airead.ui.app.profile_tab"):new(self) },
        },
        active = tab or "shelf",
        minute_refresh = function() return self.chromeStatus and self:chromeStatus().auto_refresh end,
        on_exit = function() self:closeAiReadApp() end,
        on_close = function()
            self.app_shell = nil
            if self.app_cover_loader then self.app_cover_loader:cancel() end
        end,
    }
    UIManager:show(self.app_shell)
    Diagnostics.watch("app_open")
    -- After the first paint: how long the App took to show, and the whole way back from a book
    -- closed just before (KOReader closing the document included).
    UIManager:nextTick(function()
        Diagnostics.record("app_open", { ms = Diagnostics.now_ms() - started,
            close_ms = Diagnostics.since("close", 120000) })
    end)
    UIManager:scheduleIn(1.5, function() self:appFlushPendingProgress() end)
end

--- Dispatcher action "airead_app" (gesture / key binding).
function M:onShowAiReadApp()
    if self.ui and self.ui.document then
        self:showInfo(_("Close the book to open the WeRead App."))
        return true
    end
    self:openAiReadApp()
    return true
end

--- "返回 KOReader" (and Back on the App's root page): close the App, do not bring it back after
--- reading, and leave KOReader's file browser in its start folder (home, where KOReader opens it at
--- start-up). KOReader shows the folder of the book it closes: after a book read from the App,
--- the book's download folder lay under the App.
function M:closeAiReadApp()
    AppState.reopen_tab, AppState.reopen_pages = nil, nil
    if self.app_shell then self.app_shell:close() end
    -- The file chooser's goHome: FileManager:goHome asks to set a home folder when there is none.
    local chooser = self.ui and self.ui.file_chooser
    if chooser and chooser.goHome then chooser:goHome() end
end

--- Called by closeWeReadUI() before a document opens: remember the tab and the pages opened
-- on it so the App comes back where it was when the reader closes (a book from its details
-- page, an article from the 微信文章 list), then get out of the reader's way.
function M:suspendAiReadAppForReading()
    local shell = self.app_shell
    if shell and not shell.closed then
        AppState.reopen_tab = shell.active
        AppState.reopen_pages = shell.stack
        shell:close()
    end
end

--- After a login (the account changed): the App that showed comes back fresh on the same tab,
--- without the pages of the previous account (or of none); while a book is open, when it closes.
--- tab: the App's tab before the change, nil when it was not showing.
function M:reopenAiReadAppFresh(tab)
    AppState.reopen_pages = nil
    if not tab then return end
    if self.ui and self.ui.document then
        AppState.reopen_tab = tab
        return
    end
    AppState.reopen_tab = nil
    UIManager:nextTick(function() self:openAiReadApp(tab) end)
end

--- Bring the App back on the file manager after a book opened from it is closed. This plugin
-- instance is created with the file manager; onShow below does it once KOReader shows that, the
-- next tick in case the event never comes.
function M:maybeReopenAiReadApp()
    if not AppState.reopen_tab or not self.ui or self.ui.document then return end
    UIManager:nextTick(function() self:reopenAiReadApp() end)
end

--- KOReader tells the file manager it is shown (Show) before painting it. The App put on it now
-- is painted instead (it covers the screen). Opened a tick later, the file manager was painted
-- and refreshed first whenever the book closed from a task (the reading toolbar's ← runs on the
-- next tick): a second full refresh on the way back.
function M:onShow()
    if self.ui and not self.ui.document then self:reopenAiReadApp() end
end

function M:reopenAiReadApp()
    if not AppState.reopen_tab or not self.ui or self.ui.document then return end
    local tab, pages = AppState.reopen_tab, AppState.reopen_pages
    AppState.reopen_tab, AppState.reopen_pages = nil, nil
    self:openAiReadApp(tab)
    local shell = self.app_shell
    if not shell or type(pages) ~= "table" or #pages == 0 then return end
    -- The pages belong to the plugin instance of the file manager that opened the book; this
    -- is a new one. Pages that reach the plugin through view.host follow it; a page without
    -- (a generic list whose rows were built by the old instance) ends the restored pages.
    for _i, view in ipairs(pages) do
        if type(view) ~= "table" or view.host == nil then break end
        view.host = self
        shell.stack[#shell.stack + 1] = view
    end
    if #shell.stack == 0 then return end
    local view = shell:currentView()
    if view and view.onShow then view:onShow(shell) end
    shell:refresh("flashui")
end

------------------------------------------------------------------------------
-- Shelf data

function M:getAppShelfSnapshot()
    if not self.app_shelf_snapshot then
        local db = self.library_db
        self.app_shelf_snapshot = {
            books = db and db:getShelf() or {},
            archives = db and db:getShelfArchives() or {},
            mp = db and db:getShelfExtra("mp") or nil,
            albums = db and db:getShelfExtra("albums") or nil,
        }
        -- 订阅的公众号 (fetchSubscribedAccounts) for the 公众号 folder, each with when it was last
        -- opened here (rememberMPAccount), which places the folder like a book's last reading.
        local subscribed = db and db:getShelfExtra("mp_subscribed") or nil
        if type(subscribed) == "table" and type(subscribed.accounts) == "table" then
            local records = self.settings:get("books", {})
            for _i, account in ipairs(subscribed.accounts) do
                local record = type(records) == "table" and records[account.bookId] or nil
                account.readUpdateTime = type(record) == "table" and tonumber(record.updated_at) or nil
                account.localReadTime = account.readUpdateTime
            end
            self.app_shelf_snapshot.mp_subscribed = subscribed.accounts
            self.app_shelf_snapshot.mp_subscribed_at = tonumber(subscribed.fetched_at)
        end
        -- 本机最近阅读 orders the shelf; downloaded books show where they were left.
        local here = self:appLocalReadTimes()
        local records = self.settings:get("books", {})
        for _i, book in ipairs(self.app_shelf_snapshot.books) do
            local id = tostring(book.bookId or book.book_id or "")
            book.localReadTime = here[id]
            local record = type(records) == "table" and records[id] or nil
            local position = type(record) == "table" and record.last_local_position or nil
            if type(position) == "table" and tonumber(position.percent) and self:hasCachedBookFiles(record) then
                book.localPercent = math.floor(tonumber(position.percent))
            end
            -- 读完 chosen here and not on WeRead yet shows as chosen.
            FinishState.apply(book, record)
        end
    end
    return self.app_shelf_snapshot
end

--- When each book was last read on this device: the newest of KOReader's history entries in
-- the book's download folder (book id -> epoch).
function M:appLocalReadTimes()
    local ok, ReadHistory = pcall(require, "readhistory")
    local hist = ok and type(ReadHistory) == "table" and ReadHistory.hist or nil
    if type(hist) ~= "table" or #hist == 0 then return {} end
    -- The folders from the index alone: no book record is read for this.
    local folders = {}
    for id, dir in pairs(self.settings:book_dirs()) do
        if type(dir) == "string" and dir ~= "" then
            folders[#folders + 1] = { prefix = dir .. "/", id = tostring(id) }
        end
    end
    local times = {}
    for _i, item in ipairs(hist) do
        local file = type(item) == "table" and item.file or nil
        local time = type(item) == "table" and tonumber(item.time) or nil
        if type(file) == "string" and time then
            for _j, folder in ipairs(folders) do
                if file:sub(1, #folder.prefix) == folder.prefix then
                    if time > (times[folder.id] or 0) then times[folder.id] = time end
                    break
                end
            end
        end
    end
    return times
end

function M:appShelfIsEmpty()
    return #self:getAppShelfSnapshot().books == 0
end

--- Fetch the cloud shelf (read-only /shelf/sync) and refresh caches; on_done(ok).
function M:refreshAppShelf(on_done)
    local function finish(ok)
        if on_done then on_done(ok) end
    end
    if self.app_shelf_refreshing then return end
    if not self:requireLogin(false, true) then return finish(false) end
    self.app_shelf_refreshing = true
    self:showBusy(_("Loading bookshelf..."))
    local started = self:runOnlineTask(_("Bookshelf"), function()
        local ok, snapshot = pcall(self.fetchAndCacheShelf, self)
        -- The accounts followed in WeChat are only on the e-ink protocol (after the authorization).
        if ok and self:einkClient():authorized() then
            local ok_subscribed, err = pcall(self.fetchSubscribedAccounts, self)
            if not ok_subscribed then logger.warn("subscribed public accounts failed:", PluginUtil.log_error(err)) end
        end
        self.app_shelf_refreshing = nil
        self:closeBusy()
        if ok then
            self.app_shelf_snapshot = nil
            -- Keep the classic shelf in sync with the same snapshot.
            self:applyShelfSnapshot(snapshot.books, snapshot.archives)
        else
            logger.err("app shelf refresh failed:", PluginUtil.log_error(snapshot))
            self:showInfo(T(_("Load bookshelf failed:\n%1"), PluginUtil.display_error(snapshot)))
        end
        finish(ok)
    end)
    if started == false then
        self.app_shelf_refreshing = nil
        self:closeBusy()
        finish(false)
    end
end

------------------------------------------------------------------------------
-- Covers

function M:getAppCoverLoader()
    if not self.app_cover_loader then
        local CoverLoader = require("airead.ui.app.cover_loader")
        self.app_cover_loader = CoverLoader:new{
            cache = self:getShelfCoverCache(),
            client = self.client,
            temp_dir = self.settings.data_dir .. "/workers",
            is_online = function() return self:isNetworkConnected() end,
        }
    end
    return self.app_cover_loader
end

function M:appCoverPath(book)
    if type(book) == "table" and book.local_path then return self:appLocalCoverPath(book) end
    return self:getAppCoverLoader():pathFor(book)
end

--- Fetch the missing covers of `books` (WeRead covers download, 本机书籍 covers come from
-- KOReader's cover cache); on_update() when some arrived.
function M:loadAppCovers(books, on_update)
    local cloud, device = {}, {}
    for _i, book in ipairs(books or {}) do
        if type(book) == "table" and book.local_path then device[#device + 1] = book else cloud[#cloud + 1] = book end
    end
    if #device > 0 then self:loadAppLocalCovers(device, on_update) end
    return self:getAppCoverLoader():request(cloud, on_update)
end

------------------------------------------------------------------------------
-- Store and profile data

local RECOMMEND_CONTEXT = "KOReader 微信读书插件：书城首页「猜你喜欢」"

--- /book/recommend batch; callback(list) or callback(nil, err).
function M:loadAppRecommendations(offset, count, callback)
    if not self.settings:is_api_configured() then return callback(nil, "login") end
    local started = self:runOnlineTask(_("Guess you like"), function()
        local ok, result = pcall(self.client.gateway, self.client, "/book/recommend", {
            count = count, maxIdx = offset, context = RECOMMEND_CONTEXT,
        })
        if ok then
            callback(StoreModel.recommendations(result))
        else
            logger.warn("app recommendations failed:", PluginUtil.log_error(result))
            callback(nil, result)
        end
    end)
    if started == false then callback(nil, "offline") end
end

--- Rankings and categories (/web/categories, public); cached per App session.
function M:loadAppStoreCategories(callback)
    if self.app_store_tree then return callback(self.app_store_tree) end
    local started = self:runOnlineTask(_("Bookstore"), function()
        local ok, result = pcall(self.client.get_store_categories, self.client)
        if ok then
            self.app_store_tree = StoreModel.parse_categories(result)
            callback(self.app_store_tree)
        else
            logger.warn("app store categories failed:", PluginUtil.log_error(result))
            callback(nil, result)
        end
    end)
    if started == false then callback(nil, "offline") end
end

--- One page (~20 books) of a category or ranking; callback(page) or callback(nil, err).
function M:loadAppCategoryBooks(category_id, max_index, callback)
    local started = self:runOnlineTask(_("Bookstore"), function()
        local ok, result = pcall(self.client.get_category_books, self.client, category_id, max_index)
        if ok then
            callback(StoreModel.category_books(result))
        else
            logger.warn("app category books failed:", PluginUtil.log_error(result))
            callback(nil, result)
        end
    end)
    if started == false then callback(nil, "offline") end
end

--- 书城搜索: one batch of e-book results after `max_index` (gateway /store/search); with
-- `category_id`, only the books of that category (分类内搜索).
function M:loadAppSearchBooks(keyword, max_index, callback, category_id)
    local params = { keyword = keyword, scope = 10, maxIdx = max_index or 0, count = 20 }
    local scoped = category_id and StoreModel.category_search(category_id)
    if scoped then params.categoryId, params.scope = scoped.categoryId, scoped.scope end
    local started = self:runOnlineTask(_("Search"), function()
        local ok, result = pcall(self.client.gateway, self.client, "/store/search", params)
        if ok then
            callback(StoreModel.search_books(result, max_index))
        else
            logger.warn("app search failed:", PluginUtil.log_error(result))
            callback(nil, result)
        end
    end)
    if started == false then callback(nil, "offline") end
end

--- 书城 search bar: ask for a title or author, then show the results page.
function M:showAppSearch()
    if not self.app_shell then return end
    self:showAppTextInput{
        title = _("Search WeRead"),
        hint = _("Title or author"),
        callback = function(text)
            text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then return end
            self.app_shell:push(require("airead.ui.app.search_page"):new(self, text))
        end,
    }
end

--- 「搜索 文学 的书籍」 on a category page: ask for a title or author, then show the books of
-- that category that match (entry = { id, title }).
function M:showAppCategorySearch(entry)
    if not self.app_shell or type(entry) ~= "table" then return end
    self:showAppTextInput{
        title = T(_("Search %1 books"), entry.title or ""),
        hint = _("Title or author"),
        callback = function(text)
            text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then return end
            self.app_shell:push(require("airead.ui.app.search_page"):new(self, text, entry))
        end,
    }
end

--- Open a ranking/category list; groups with sub-categories open a chooser first.
function M:openAppCategory(entry, is_ranking)
    if not self.app_shell or type(entry) ~= "table" then return end
    if type(entry.sub) == "table" and #entry.sub > 0 then
        local rows = {}
        for _i, sub in ipairs(entry.sub) do
            rows[#rows + 1] = {
                title = sub.title,
                subtitle = sub.total and T(_("%1 books"), sub.total) or nil,
                callback = function() self:openAppCategory(sub, false) end,
            }
        end
        self.app_shell:push(require("airead.ui.app.list_page"):new(entry.title, rows))
        return
    end
    self.app_shell:push(require("airead.ui.app.category_page"):new(self, entry, is_ranking))
end

function M:appAccountName()
    local account = self.settings:get("account", {})
    return type(account) == "table" and type(account.name) == "string" and account.name ~= ""
        and account.name or nil
end

--- Whether there is a login (我的 shows the way in without one).
function M:appLoggedIn()
    return self.settings:is_cookie_configured()
end

-- 我的 as last read, kept for the next time the page opens (library_db shelf extras).
local PROFILE_KEY = "app_profile"

local function overlay(base, fresh)
    local out = {}
    for key, value in pairs(type(base) == "table" and base or {}) do out[key] = value end
    for key, value in pairs(type(fresh) == "table" and fresh or {}) do out[key] = value end
    return out
end

--- The reads behind 我的: nickname, the 账户 row ("书币 18.60 | 会员卡还剩 20 天", read-only web
--- reads) and reading time. A value that could not be read is left out. renewal_needed: a child
--- process found the web session expired (NetErrors.renewal_needed).
function M:fetchAppProfile()
    local client = self.client
    local profile = {}
    if self.settings:is_cookie_configured() then
        local account = self:fetchAppAccountData()
        profile.account_text = self:appAccountSubtitle(account)
        profile.renewal_needed = account.renewal_needed
    end
    local ok_user, user = pcall(client.gateway, client, "/user", {})
    if ok_user and type(user) == "table" and type(user.name) == "string" and user.name ~= "" then
        profile.name = user.name
    end
    local ok_all, overall = pcall(client.gateway, client, "/readdata/detail", { mode = "overall", baseTime = 0 })
    local ok_week, weekly = pcall(client.gateway, client, "/readdata/detail", { mode = "weekly", baseTime = os.time() })
    for key, value in pairs(ProfileModel.summary(ok_all and overall or nil, ok_week and weekly or nil)) do
        profile[key] = value
    end
    return profile
end

function M:appProfileWorker()
    if not self.app_profile_worker then
        self.app_profile_worker = require("airead.lib.background_worker"):new{
            temp_dir = self.settings.data_dir .. "/workers",
        }
    end
    return self.app_profile_worker
end

--- Nickname, 账户 row and reading time for 我的: callback(profile) fires at once with what was kept
--- from last time, then with the new answer. The reads run in a background worker (a child
--- process), so the page takes taps meanwhile; they took seconds on a Kindle, with the page
--- frozen until they were done.
function M:loadAppProfile(callback)
    local kept = overlay({ name = self:appAccountName() },
        self.library_db and self.library_db:getShelfExtra(PROFILE_KEY))
    callback(kept)
    if not self.settings:is_api_configured() or not self:isNetworkConnected() then return end
    self:appReadProfile(kept, callback, false)
end

function M:appReadProfile(kept, callback, renewed)
    local function apply(fresh)
        local profile = overlay(kept, fresh)
        profile.renewal_needed = nil
        if self.library_db then self.library_db:cacheShelfExtra(PROFILE_KEY, profile) end
        callback(profile)
        return profile
    end
    local started, why = self:appProfileWorker():start{
        kind = "profile",
        task = function()
            -- This child's copy of the client: an expired web session is left to KOReader's process.
            self.client.renewal_disabled = true
            return self:fetchAppProfile()
        end,
        on_done = function(result)
            local fresh = type(result) == "table" and result.ok and type(result.value) == "table"
                and result.value or nil
            if not fresh then return end
            local profile = apply(fresh)
            if fresh.renewal_needed and not renewed then
                self:runOnlineTask(_("Account"), function()
                    if pcall(self.client.renew_cookie, self.client) then
                        self:appReadProfile(profile, callback, true)
                    end
                end, nil, { silent_offline = true })
            end
        end,
    }
    if started or why == "worker_busy" then return end
    -- No child process here (or too little memory for one): the reads run here, as before.
    self:runOnlineTask(_("Reading statistics"), function()
        apply(self:fetchAppProfile())
    end, nil, { silent_offline = true })
end

------------------------------------------------------------------------------
-- Actions

function M:appOpenBook(book)
    local id = type(book) == "table" and (book.bookId or book.book_id) or nil
    if not id then return end
    if WeRead.is_mp_book(id) then return self:showAppMpAccount(book) end
    if not self.app_shell then return self:showBookRecord(book) end
    self.app_shell:push(require("airead.ui.app.book_page"):new(self, book))
end

--- A book you are reading (书架, 书城「最近阅读」): open it for reading at once, as the
--- reference App does; a 公众号 shows its article list. The details page (appOpenBook)
--- stays for books found in the store and for a long press.
function M:appReadBook(book)
    local id = type(book) == "table" and (book.bookId or book.book_id) or nil
    if not id then return end
    if WeRead.is_mp_book(id) then return self:showAppMpAccount(book) end
    self:appStartReading(book)
end

--- /web/book/info details; callback(info) or callback(nil, err).
function M:loadAppBookInfo(book_id, callback)
    local started = self:runOnlineTask(_("Book details"), function()
        local ok, info = pcall(self.client.get_web_book_info, self.client, book_id)
        if ok and type(info) == "table" then
            callback(info)
        else
            logger.warn("app book info failed:", PluginUtil.log_error(info))
            callback(nil, info)
        end
    end)
    if started == false then callback(nil, "offline") end
end

--- Open the book for reading: cached files first, otherwise download the chapter at
-- the saved reading position (or the first chapter) and open it. Opening a document
-- closes the App (closeWeReadUI); the App returns when reading ends.
function M:appStartReading(book)
    local record = self:prepareBookRecord(book)
    if not record then return end
    if self:hasCachedBookFiles(record) then return self:openBookForReading(record) end
    self:loadChapters(record, function(chapters)
        if type(chapters) ~= "table" or #chapters == 0 then
            self:showInfo(_("No chapters available."))
            return
        end
        local target = chapters[1]
        for _i, chapter in ipairs(chapters) do
            if record.chapter_uid ~= nil and tostring(chapter.chapterUid) == tostring(record.chapter_uid) then
                target = chapter
                break
            end
        end
        self:appOpenChapterNow(record, target)
    end)
end

--- Open `chapter` of `book` now: in the file holding it, or download it (into a 章节版 file,
-- airead.ui.range_reader) and open it when done (no confirmation, like the reference App).
-- opts: remember (a jump the reader may come back from).
function M:appOpenChapterNow(book, chapter, opts)
    return self:openWeReadChapter(book, chapter, opts)
end

--- 书评 of `book`: the App page in `shell` (filter: "all" | "good" | "fair" | "poor"), or the
-- plain review list outside the App.
function M:showAppBookReviews(book, filter, shell)
    local record = self:prepareBookRecord(book) or book
    if shell then
        if not self:requireLogin(false, true) then return end
        shell:push(require("airead.ui.app.reviews_page"):new(self, record, filter))
        return
    end
    self:showBookReviews(record)
end

--- Reviews of a book for the App 书评 page (gateway /review/list, read-only):
-- callback(airead.lib.book_reviews list) or callback(nil, err).
function M:loadAppBookReviews(book_id, list_type, callback)
    local started = self:runOnlineTask(_("Book reviews"), function()
        local ok, result = pcall(function()
            return BookReviews.normalize_list(self.client:get_book_reviews(book_id, list_type, 20))
        end)
        if ok then
            callback(result)
        else
            logger.warn("app book reviews failed:", PluginUtil.log_error(result))
            callback(nil, result)
        end
    end)
    if started == false then callback(nil, "offline") end
end

--- Native KOReader text input. opts: { title, text, hint, clear_text, callback(text) }
function M:showAppTextInput(opts)
    local dialog
    local row = {
        { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
    }
    if opts.clear_text then
        row[#row + 1] = { text = opts.clear_text, callback = function()
            UIManager:close(dialog)
            opts.callback("")
        end }
    end
    row[#row + 1] = { text = opts.ok_text or _("Search"), is_enter_default = true, callback = function()
        local text = dialog:getInputText()
        UIManager:close(dialog)
        opts.callback(text)
    end }
    dialog = require("ui/widget/inputdialog"):new{
        title = opts.title, input = opts.text or "", input_hint = opts.hint, buttons = { row },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

--- 导入 on the bookshelf: the reference import guide (returned so callers can close it).
function M:showAppImportGuide()
    return require("airead.ui.app.import_guide"):new{}:show()
end

-- Open KOReader's main menu at WeRead → <label> (full existing settings UI on top of the App).
function M:showAppMenuEntry(label)
    local menu = self.ui and self.ui.menu
    if not (menu and menu.onShowMenu) then return false end
    menu:onShowMenu()
    local container = menu.menu_container
    local touchmenu = container and container[1]
    if not (touchmenu and touchmenu.tab_item_table and touchmenu.onMenuSelect) then
        if menu.onCloseFileManagerMenu then menu:onCloseFileManagerMenu() end
        return false
    end
    -- Menu tabs hold sorted copies of plugin entries, so match our entry by its label.
    local labels = { [_("aiRead")] = true, [_("aiRead [MOCK]")] = true }
    for tab_index, items in ipairs(touchmenu.tab_item_table) do
        for _i, item in ipairs(items) do
            local ok, text = pcall(function() return item.text_func and item.text_func() or item.text end)
            if ok and labels[text] then
                touchmenu:switchMenuTab(tab_index)
                touchmenu:onMenuSelect(item)
                for _j, sub in ipairs(touchmenu.item_table or {}) do
                    if sub.text == label then
                        touchmenu:onMenuSelect(sub)
                        return true
                    end
                end
                return true
            end
        end
    end
    if menu.onCloseFileManagerMenu then menu:onCloseFileManagerMenu() end
    return false
end

function M:showAppSettings()
    if not self.app_shell then return end
    self.app_shell:push(self:appSettingsPage())
end

--- 我的 → 同步阅读数据 subtitle: "待同步 N 项阅读数据 · 最近同步 11-12 16:52".
--- 同步阅读数据 counts: queued writes, offline reading time and books whose reading progress
--- is waiting to be sent.
function M:appPendingSummary()
    local SyncSummary = require("airead.lib.app.sync_summary")
    local summary = SyncSummary.with_reading_time(
        self.weReadPendingSummary and self:weReadPendingSummary() or { total = 0 },
        self.readingTimeBacklog and self:readingTimeBacklog() or 0)
    return SyncSummary.with_progress(summary, self.progress_sync and self.progress_sync:pending_count() or 0)
end

--- Send reading progress that could not be uploaded earlier, quietly; refresh the App when
--- something changed.
function M:appFlushPendingProgress()
    if not (self.progress_sync and self.progress_sync:pending_count() > 0) then return end
    if not self:isNetworkConnected() then return end
    self.progress_sync:flush_pending(function(result)
        if result.sent + result.dropped > 0 and self.app_shell and not self.app_shell.closed then
            self.app_shell:refresh()
        end
    end)
end

--- Wi-Fi is back: everything that waited goes out quietly (other books' progress, queued
--- notes, offline reading time), and the open book's progress is checked if it could not be
--- before. Whether the network worked before says nothing now (airead.lib.net_probe).
function M:onNetworkConnected()
    Diagnostics.record("network", { result = "connected" })
    -- What goes out now runs while the network settles: a freeze then shows in the log.
    Diagnostics.watch("network")
    require("airead.lib.net_probe").invalidate()
    if self.chromeWifiChanged then self:chromeWifiChanged() end
    UIManager:scheduleIn(3, function()
        self:appFlushPendingProgress()
        if self.syncAllWeReadWrites then self:syncAllWeReadWrites() end
        if self.startReadingTimeBackfill then self:startReadingTimeBackfill() end
        if self.progress_sync and self.progress_sync.recheck_if_unverified then
            self.progress_sync:recheck_if_unverified()
        end
        -- The open book's underlines and thoughts that could not be downloaded offline.
        if self.scheduleAutomaticAnnotations and self.ui and self.ui.document then
            self:scheduleAutomaticAnnotations("network", 0.1)
        end
    end)
end

function M:onNetworkDisconnected()
    Diagnostics.record("network", { result = "disconnected" })
    if self.chromeWifiChanged then self:chromeWifiChanged() end
end

function M:appSyncSubtitle()
    local summary = self:appPendingSummary()
    local head = summary.total > 0 and T(_("%1 items waiting to sync"), summary.total) or _("Nothing waiting to sync")
    if summary.last_sync then
        return head .. " · " .. T(_("Last synced %1"), os.date("%m-%d %H:%M", summary.last_sync))
    end
    return head
end

function M:showAppReadingSync()
    if not self.app_shell then return end
    self.app_shell:push(require("airead.ui.app.sync_page"):new(self))
end

--- 立即同步 on the sync page: send every book's queued writes, refresh as they finish.
function M:appSyncNow(view)
    if not self:isNetworkConnected() then
        require("airead.ui.app.widgets").toast(_("Network is not connected"))
        return
    end
    local backlog = self.readingTimeBacklog and self:readingTimeBacklog() or 0
    local summary = self:appPendingSummary()
    if summary.total == 0 then
        require("airead.ui.app.widgets").toast(_("Nothing waiting to sync"))
        return
    end
    require("airead.ui.app.widgets").toast(_("Syncing…"))
    if summary.progress_books > 0 and self.progress_sync then
        self.progress_sync:flush_pending(function()
            if view.shell then view.shell:refresh() end
        end)
    end
    -- Offline reading time goes out a minute at a time (WeRead credits no faster).
    if backlog > 0 and self.startReadingTimeBackfill then self:startReadingTimeBackfill() end
    self:syncAllWeReadWrites(function()
        if view.shell then view.shell:refresh() end
    end)
end

--- 同步阅读数据 → 阅读时间上报: an App settings page (the KOReader menu outside the App).
function M:showAppReadingTimeSettings()
    if self.app_shell then
        local TogglePage = require("airead.ui.app.toggle_page")
        return self.app_shell:push(TogglePage:new(_("Reading time report"), self:readingTimeRows(self.app_shell)))
    end
    if not self:showAppMenuEntry(_("Reading time report")) then self:showInfo(_("Settings are not available here.")) end
end

--- 微信文章 (我的 → 微信文章): 文章收藏 / 微信浮窗文章 over the e-ink protocol, after the
-- 墨水屏客户端授权.
function M:showAppArticles()
    if not self.app_shell then return self:showMPShelfPage() end
    if not self:einkClient():authorized() then
        return self:showAppEinkAuthorization(function() self:showAppArticles() end,
            _("WeChat articles need the e-ink client authorization."))
    end
    self.app_shell:push(require("airead.ui.app.articles_page"):new(self))
end

local function article_list(eink, kind, state)
    local show_wx = state and state.show_wx
    if show_wx == nil then
        show_wx = ArticlesModel.show_wx(eink:request("GET", "/config", { synckey = 0 }))
        if show_wx == nil then error("no WeChat article setting in /config", 0) end
    end
    local response = eink:request("GET", "/mp/list", ArticlesModel.list_query(kind, state and state.cursor, show_wx))
    local merged, err = ArticlesModel.merge(state, response, kind)
    -- What WeRead answered (counts and field names only), for when a list stays empty.
    local shape = ArticlesModel.shape(response)
    Diagnostics.record("articles_loaded", {
        kind = kind, stage = state and state.cursor and "more" or "first", show_wx = show_wx,
        count = shape.count, fields = shape.fields, more = merged and merged.more, result = merged and "ok" or err,
    })
    if not merged then error("article list: " .. tostring(err), 0) end
    merged.show_wx = show_wx
    return merged
end

--- One part of a 微信文章 list (state nil = from the start): callback(state) or
-- callback(nil, message).
function M:loadAppArticles(kind, state, callback)
    local started = self:runOnlineTask(_("WeChat articles"), function()
        local ok, result = pcall(article_list, self:einkClient(), kind, state)
        if not ok then
            logger.warn("wechat articles failed:", PluginUtil.log_error(result))
            return callback(nil, self:appEinkExpiredAfter(result, function() self:loadAppArticles(kind, state, callback) end)
                or T(_("Load failed: %1"), PluginUtil.display_error(result)))
        end
        callback(result)
    end)
    if started == false then callback(nil, _("Network is not connected")) end
end

-- Cached article files go to one folder per list (MP_WXS_ ids count as 公众号 in 清理缓存).
local ARTICLE_FOLDERS = { [0] = "MP_WXS_EINK_favorites", [1] = "MP_WXS_EINK_floating" }

-- Why an article cannot be opened (airead.lib.app.articles_model reasons).
local function article_refusal(why)
    local refusals = {
        paid = _("Paid articles can only be read in the WeRead app."),
        sold_out = _("This article has been removed."),
        unsupported = _("This kind of article is not supported yet."),
    }
    return refusals[why] or _("Could not get the article's address.")
end

--- Open an article (`article.reviewId`) kept in `book`'s folder: its cached file, or e-ink
-- /review/single for the WeChat page, then the 公众号 article download (the web /web/mp/content
-- first, that page as the fallback).
function M:openAppArticleByReview(book, article)
    local cached = Content.mp_article_cached_path(self.settings, book, article)
    if cached then return self:openFile(cached) end
    self:showBusy(_("Opening the article…"))
    local started = self:runOnlineTask(_("WeChat articles"), function()
        local eink = self:einkClient()
        local ok, response = pcall(eink.request, eink, "GET", "/review/single", { reviewId = article.reviewId })
        self:closeBusy()
        if not ok then
            logger.warn("wechat article lookup failed:", PluginUtil.log_error(response))
            if self:appEinkExpiredAfter(response, function() self:openAppArticleByReview(book, article) end) then return end
            return self:showInfo(T(_("Download failed:\n%1"), PluginUtil.display_error(response)))
        end
        local source, why = ArticlesModel.source(response, article.reviewId)
        if not source then
            logger.warn("wechat article not opened:", tostring(why))
            return self:showInfo(article_refusal(why))
        end
        article.sourceUrl = source.url
        self:downloadMPArticleAndRead(book, article)
    end)
    if started == false then self:closeBusy() end
end

--- Open a 微信文章 article (文章收藏 / 微信浮窗文章).
function M:openAppArticle(row, kind)
    local book = { bookId = ARTICLE_FOLDERS[kind] or ARTICLE_FOLDERS[0],
        title = kind == ArticlesModel.FLOATING and _("WeChat floating articles") or _("Article collection") }
    self:openAppArticleByReview(book, { reviewId = row.review_id, title = row.title ~= "" and row.title or row.review_id })
end

--- A 公众号 from the bookshelf: its articles (e-ink /mp/chapters; the web list needs an
-- anti-abuse ticket), after the 墨水屏客户端授权.
function M:showAppMpAccount(book)
    if not self.app_shell then return self:showMPAccount(book) end
    if not self:einkClient():authorized() then
        return self:showAppEinkAuthorization(function() self:showAppMpAccount(book) end,
            _("Public-account articles need the e-ink client authorization."))
    end
    if self.rememberMPAccount then
        self:rememberMPAccount(book)
        self.app_shelf_snapshot = nil -- the 公众号 folder moves up like a book just opened
    end
    self.app_shell:push(require("airead.ui.app.mp_account_page"):new(self, book))
end

local ACCOUNT_PAGE_SIZE = 20

-- After /mp/chapters asked for a verification (-2041), the followed feed stands in this long:
-- asking again only prolongs the check. The feed is read this many pages deep (20 items each).
local MP_VERIFY_BACKOFF_SECONDS = 3600
local MP_FEED_FALLBACK_PAGES = 5
-- Rows of an account's first page kept for that case.
local MP_KEPT_ROWS = 50

local function mp_rows_key(book_id) return "mp_articles:" .. book_id end

--- The account's articles while /mp/chapters asks for verification: the rows loaded earlier and
-- its recent articles in the followed feed (e-ink /mp/list listType 2). nil and a message when
-- there are none.
function M:appAccountFallback(book_id)
    local eink = self:einkClient()
    local pages, cursor = {}, nil
    for _page = 1, MP_FEED_FALLBACK_PAGES do
        local ok, response = pcall(eink.request, eink, "GET", "/mp/list", ArticlesModel.feed_query(cursor, 1))
        if not ok then
            logger.warn("followed feed failed:", PluginUtil.log_error(response))
            break
        end
        pages[#pages + 1] = response
        local merged = ArticlesModel.merge_feed_accounts(nil, response)
        if not (merged and merged.more) then break end
        cursor = merged.cursor
    end
    local kept = self.library_db and self.library_db:getShelfExtra(mp_rows_key(book_id))
    local rows = ArticlesModel.merge_rows(type(kept) == "table" and kept.rows or {},
        ArticlesModel.account_rows_from_feed(book_id, pages))
    if #rows == 0 then
        return nil, _("WeRead is limiting public-account article lists for now. Please try again later.")
    end
    return { rows = rows, more = false, note = _("Only recent articles can be shown for now") }
end

--- One part of a 公众号's articles (state nil = from the start): callback(state) or
-- callback(nil, message).
function M:loadAppAccountArticles(book, state, callback)
    local book_id = tostring(book.bookId or book.book_id or "")
    local function stand_in()
        if not state then return callback(self:appAccountFallback(book_id)) end
        -- A next part meanwhile: the shown list stays, without more pages.
        local shown = {}
        for key, value in pairs(state) do shown[key] = value end
        shown.more = false
        callback(shown)
    end
    local started = self:runOnlineTask(_("Official account"), function()
        if (self.mp_chapters_blocked_until or 0) > os.time() then return stand_in() end
        local eink = self:einkClient()
        local ok, response = pcall(eink.request, eink, "GET", "/mp/chapters",
            ArticlesModel.account_query(book_id, state and state.offset or 0, ACCOUNT_PAGE_SIZE))
        if not ok then
            logger.warn("public account articles failed:", PluginUtil.log_error(response))
            if require("airead.lib.eink_client").is_verify_error(response) then
                self.mp_chapters_blocked_until = os.time() + MP_VERIFY_BACKOFF_SECONDS
                return stand_in()
            end
            return callback(nil, self:appEinkExpiredAfter(response,
                    function() self:loadAppAccountArticles(book, state, callback) end)
                or T(_("Load failed: %1"), PluginUtil.display_error(response)))
        end
        local merged, err = ArticlesModel.merge_account(state, response, ACCOUNT_PAGE_SIZE)
        if not merged then
            logger.warn("public account articles: unexpected response:", tostring(err))
            return callback(nil, T(_("Load failed: %1"), tostring(err)))
        end
        if not state and self.library_db then
            local rows = {}
            for index = 1, math.min(#merged.rows, MP_KEPT_ROWS) do rows[index] = merged.rows[index] end
            self.library_db:cacheShelfExtra(mp_rows_key(book_id), { fetched_at = os.time(), rows = rows })
        end
        callback(merged)
    end)
    if started == false then callback(nil, _("Network is not connected")) end
end

--- Open an article of a 公众号. Rows of accounts followed in WeChat carry no link (their mpInfo is
-- only title, pic_url and payType): those go through /review/single; rows with a link open directly.
function M:openAppAccountArticle(book, row)
    local article = { reviewId = row.review_id, title = row.title ~= "" and row.title or row.review_id,
        createTime = row.time }
    local cached = Content.mp_article_cached_path(self.settings, book, article)
    if cached then return self:openFile(cached) end
    local source, why = ArticlesModel.row_source(row)
    if source then
        article.sourceUrl = source.url
        return self:downloadMPArticleAndRead(book, article)
    end
    if why == "incomplete" then return self:openAppArticleByReview(book, article) end
    logger.warn("public account article not opened:", tostring(why))
    self:showInfo(article_refusal(why))
end

local SUBSCRIBED_FEED_PAGES = 3

--- 订阅的公众号: the accounts followed in WeChat, from the newest SUBSCRIBED_FEED_PAGES pages of
-- their article feed (e-ink /mp/list listType 2), kept as the shelf extra "mp_subscribed" so the
-- 公众号 folder shows them. Raises on failure (the shelf refresh logs it and goes on).
function M:fetchSubscribedAccounts()
    local eink = self:einkClient()
    local state
    for _page = 1, SUBSCRIBED_FEED_PAGES do
        local response = eink:request("GET", "/mp/list", ArticlesModel.feed_query(state and state.cursor, 1))
        local merged = ArticlesModel.merge_feed_accounts(state, response)
        if not merged then error("subscribed feed: unexpected response", 0) end
        state = merged
        if not state.more then break end
    end
    if self.library_db then
        self.library_db:cacheShelfExtra("mp_subscribed", { fetched_at = os.time(), accounts = state.accounts })
    end
    logger.info("subscribed public accounts:", #state.accounts)
    return state.accounts
end

--- 账户: the account page (书币余额, 会员卡, 本周阅读; read-only) once logged in, otherwise
-- the QR login.
function M:showAppAccount()
    if self.app_shell and self.settings:is_cookie_configured() then
        return self.app_shell:push(require("airead.ui.app.account_page"):new(self))
    end
    if self:isScanLogin() then
        self:showAccountStatus()
    else
        self:startLogin()
    end
end

--- The coin balance and the 会员卡 (both read-only web reads; call inside an online task):
-- { balance, card, failed }, fields nil on failure.
function M:fetchAppAccountData()
    local client = self.client
    local ok_balance, balance = pcall(client.get_pay_balance, client, "android_html")
    local ok_card, summary = pcall(client.get_member_card_summary, client)
    if not ok_balance then logger.warn("account balance failed:", PluginUtil.log_error(balance)) end
    if not ok_card then logger.warn("member card failed:", PluginUtil.log_error(summary)) end
    return {
        balance = ok_balance and AccountModel.balance_text(balance) or nil,
        card = ok_card and AccountModel.member_card(summary, os.time()) or nil,
        failed = not (ok_balance and ok_card) or nil,
        -- Read in a child process: the expired web session is renewed by KOReader's own process.
        renewal_needed = (not ok_balance and NetErrors.renewal_needed(balance))
            or (not ok_card and NetErrors.renewal_needed(summary)) or nil,
    }
end

--- 账户 page data: { balance, card, weekly, failed }; callback always fires. The 墨水屏客户端授权
-- is checked with the service on the way (its row shows when it was refused).
function M:loadAppAccount(callback)
    local started = self:runOnlineTask(_("Account"), function()
        local account = self:fetchAppAccountData()
        if self.settings:is_api_configured() then
            local ok, weekly = pcall(self.client.gateway, self.client, "/readdata/detail",
                { mode = "weekly", baseTime = os.time() })
            account.weekly = ok and AccountModel.weekly(weekly) or nil
        end
        local eink = self:einkClient()
        if eink:authorized() then
            local valid, err = eink:check()
            logger.info("e-ink authorization check:", tostring(valid), err and PluginUtil.log_error(err) or "")
        end
        callback(account)
    end)
    if started == false then callback({ failed = true }) end
end

--- "书币 18.60 | 会员卡还剩 20 天" for the 账户 row of 我的 (nil without data).
function M:appAccountSubtitle(account)
    if type(account) ~= "table" then return nil end
    local parts = {}
    if account.balance then parts[#parts + 1] = T(_("Coins %1"), account.balance) end
    local card = account.card
    if card and card.permanent then
        parts[#parts + 1] = _("Permanent membership")
    elseif card and card.expired then
        parts[#parts + 1] = _("Membership expired")
    elseif card then
        parts[#parts + 1] = T(_("Membership %1 days left"), card.days)
    end
    return #parts > 0 and table.concat(parts, " | ") or nil
end

------------------------------------------------------------------------------
-- 墨水屏客户端授权 and 每周阅读奖励 (e-ink app protocol, airead.lib.eink_client)

function M:einkClient()
    if not self._eink then
        self._eink = require("airead.lib.eink_client"):new{ client = self.client, settings = self.settings }
    end
    return self._eink
end

function M:einkLogin()
    if not self._eink_login then
        self._eink_login = require("airead.ui.eink_login"):new(self, self:einkClient(), self.login_worker)
    end
    return self._eink_login
end

--- "已授权 · BOOX" / "已失效 · 请重新扫码授权" / "未授权 · 用于…" for the account page.
function M:appEinkSubtitle()
    local eink = self:einkClient()
    if eink:authorized() then return T(_("Authorized · %1"), require("airead.lib.eink_client").DEVICE_NAME) end
    if eink:expired() then return _("Expired · scan again to authorize") end
    return _("Not authorized · for rewards, removing books and WeChat articles")
end

--- Whether an e-ink request failed because the service refused the authorization (the client
-- marked it expired).
function M:appEinkRefused(err)
    return require("airead.lib.eink_client").is_auth_error(err) and self:einkClient():expired()
end

--- A failed e-ink request: when the authorization was refused, ask for a new scan with `retry`
-- after it, and return a message for the page; nil for other failures (the caller shows its own).
function M:appEinkExpiredAfter(err, retry)
    if not self:appEinkRefused(err) then return nil end
    self:showAppEinkAuthorization(retry)
    if DerivedLogin.active(self.settings) then
        return _("Your WeRead login has expired. Scan the QR code again to log in.")
    end
    return _("The e-ink client authorization has expired.")
end

--- Whether the account page shows 墨水屏客户端授权: not with 一次扫码登录, where the authorization
--- is the login itself (revoking it would log out).
function M:appShowsEinkAuthorization()
    return not DerivedLogin.active(self.settings)
end

--- Authorize this device as an e-ink client (one scan), or show the authorization with 取消授权.
-- lead: why the authorization is asked for (the feature that needs it); generic by default. An
-- authorization the service refused asks for the new scan instead (which keeps this device).
function M:showAppEinkAuthorization(on_done, lead)
    local eink = self:einkClient()
    -- 一次扫码登录: the authorization is the login. While it works a feature just goes on; once
    -- refused, logging in again (the same scan) renews it.
    if DerivedLogin.active(self.settings) then
        if eink:authorized() then
            if on_done then on_done() end
            return
        end
        UIManager:show(require("ui/widget/confirmbox"):new{
            text = _("Your WeRead login has expired. Scan the QR code again to log in? Your books, notes and settings stay as they are."),
            ok_text = _("Scan again"),
            cancel_text = _("Later"),
            ok_callback = function() self:startLogin(on_done) end,
        })
        return
    end
    local text
    if eink:expired() then
        text = _("The e-ink client authorization has expired. Scan the QR code again to renew it.")
            .. "\n\n" .. _("Please scan with the same WeChat account as the current login.")
    else
        text = (lead or _("Authorize the e-ink client for what the web version can't do: the weekly reading rewards, removing books from the bookshelf, WeChat articles and public-account articles."))
            .. "\n\n" .. _("Scan the QR code with the WeChat account you are logged in with. WeRead then lists this device as an e-ink reader (BOOX) under its login devices; the web login stays as it is.")
    end
    if eink:authorized() then
        local credentials = eink:credentials()
        local since = tonumber(credentials.authorized_at)
        local dialog
        dialog = require("ui/widget/buttondialog"):new{
            title = T(_("E-ink client authorized\nWeRead lists this device as %1."), require("airead.lib.eink_client").DEVICE_NAME)
                .. (since and ("\n" .. T(_("Since %1"), os.date("%Y-%m-%d %H:%M", since))) or ""),
            title_align = "center",
            buttons = {
                { { text = _("Revoke authorization"), callback = function()
                    UIManager:close(dialog)
                    eink:forget()
                    require("airead.ui.app.widgets").toast(_("Authorization revoked"))
                    if self.app_shell then self.app_shell:refresh("ui") end
                end } },
                { { text = _("Close"), callback = function() UIManager:close(dialog) end } },
            },
        }
        UIManager:show(dialog)
        return
    end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = text,
        ok_text = _("Scan to authorize"),
        ok_callback = function()
            self:einkLogin():start(function()
                require("airead.ui.app.widgets").toast(_("E-ink client authorized"))
                if self.app_shell then self.app_shell:refresh("ui") end
                if on_done then on_done() end
            end)
        end,
    })
end

--- 本周阅读 on the account page: the weekly rewards (after the e-ink authorization).
function M:showAppWeeklyReading()
    local function open()
        if self.app_shell then self.app_shell:push(require("airead.ui.app.rewards_page"):new(self)) end
    end
    if self:einkClient():authorized() then return open() end
    self:showAppEinkAuthorization(open, _("The weekly reading rewards need the e-ink client authorization."))
end

--- 移出书架 for the books selected on the shelf: needs the 墨水屏客户端授权 (asked for first),
-- then a confirmation. on_done(removed) after the shelf was read back.
function M:appConfirmRemoveFromShelf(books, on_done)
    if not self:einkClient():authorized() then
        return self:showAppEinkAuthorization(function() self:appConfirmRemoveFromShelf(books, on_done) end,
            _("Removing books from the bookshelf needs the e-ink client authorization."))
    end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = T(_("Remove the %1 selected books from the bookshelf?"), #books),
        ok_text = _("OK"),
        ok_callback = function()
            self:appRemoveBooksFromShelf(books, function(removed, failed)
                local W = require("airead.ui.app.widgets")
                if failed > 0 then
                    W.toast(T(_("%1 removed, %2 could not be removed"), removed, failed))
                else
                    W.toast(T(_("Removed %1 books from the bookshelf"), removed))
                end
                if on_done then on_done(removed) end
            end)
        end,
    })
end

--- E-ink POST /shelf/delete, one book per request (as 觅阅 does), then the shelf is read back:
-- a book counts as removed only when it is gone from the refreshed shelf. done(removed, failed)
function M:appRemoveBooksFromShelf(books, done)
    local ids = {}
    for _i, book in ipairs(books) do
        local id = tostring(book.bookId or book.book_id or "")
        if id ~= "" then ids[#ids + 1] = id end
    end
    self:showBusy(_("Removing from the bookshelf…"))
    local started = self:runOnlineTask(_("Remove from bookshelf"), function()
        local eink = self:einkClient()
        for _i, id in ipairs(ids) do
            local ok, result = pcall(eink.request, eink, "POST", "/shelf/delete", { bookIds = { id } })
            if not (ok and type(result) == "table" and (result.succ == true or tonumber(result.succ) == 1)) then
                logger.warn("remove from shelf not confirmed:", id, PluginUtil.log_error(result))
                -- The authorization was refused: the rest would fail too. The selection stays
                -- for the new scan, which removes them all.
                if not ok and self:appEinkRefused(result) then
                    self:closeBusy()
                    return self:showAppEinkAuthorization(function() self:appRemoveBooksFromShelf(books, done) end)
                end
            end
        end
        local ok_shelf, snapshot = pcall(self.fetchAndCacheShelf, self)
        self:closeBusy()
        local present = {}
        if ok_shelf then
            self.app_shelf_snapshot = nil
            self:applyShelfSnapshot(snapshot.books, snapshot.archives)
            for _i, book in ipairs(snapshot.books or {}) do present[tostring(book.bookId)] = true end
        end
        local removed = 0
        for _i, id in ipairs(ids) do
            if ok_shelf and not present[id] then removed = removed + 1 end
        end
        done(removed, #ids - removed)
    end)
    if started == false then
        self:closeBusy()
        done(0, #ids)
    end
end

local function reward_list(eink)
    local response = eink:request("POST", "/weekly/exchange", RewardsModel.query_body())
    return RewardsModel.parse(response)
end

--- This week's rewards: callback(model) or callback(nil, err).
function M:loadAppRewards(callback)
    local started = self:runOnlineTask(_("Weekly reading rewards"), function()
        local ok, model = pcall(reward_list, self:einkClient())
        if not ok then
            logger.warn("weekly rewards failed:", PluginUtil.log_error(model))
            self:appEinkExpiredAfter(model, function() self:loadAppRewards(callback) end)
            return callback(nil, model)
        end
        callback(model, model == nil and "no rewards" or nil)
    end)
    if started == false then callback(nil, "offline") end
end

--- Claim one choice of a tier, then read the list back: callback(state, model, err) with state
-- "received", "unconfirmed", "changed" (no longer claimable) or "offline".
function M:claimAppReward(tier_id, kind, callback)
    local started = self:runOnlineTask(_("Weekly reading rewards"), function()
        local eink = self:einkClient()
        local ok_before, before = pcall(reward_list, eink)
        local tier = ok_before and RewardsModel.find(before, tier_id) or nil
        local choice_ok = false
        for _i, choice in ipairs(tier and tier.choices or {}) do
            if choice.kind == kind and choice.enabled then choice_ok = true end
        end
        if not (tier and tier.status == 1 and choice_ok) then
            return callback("changed", ok_before and before or nil)
        end
        local ok_claim, claim_err = pcall(eink.request, eink, "POST", "/weekly/exchange",
            RewardsModel.claim_body(tier_id, kind))
        if not ok_claim then logger.warn("weekly reward claim failed:", PluginUtil.log_error(claim_err)) end
        local ok_after, after = pcall(reward_list, eink)
        callback(RewardsModel.claim_state(ok_after and after or nil, tier_id, kind),
            ok_after and after or before, not ok_claim and claim_err or nil)
    end)
    if started == false then callback("offline") end
end

--- 充值 / 购买 on the account page: the plugin never buys; say where to do it.
function M:showAppPhoneOnly(text)
    require("airead.ui.app.widgets").toast(text)
end

--- "扫码登录 · 已登录" style subtitle of the login status row.
function M:appLoginSubtitle()
    local account = self.settings:get("account", {})
    local name = type(account) == "table" and type(account.name) == "string" and account.name ~= "" and account.name
    local method = type(account) == "table" and (account.login_method == "eink" and _("QR login")
        or account.login_method == "qr" and _("Web QR login")) or nil
    if not self.settings:is_cookie_configured() then return _("Not logged in") end
    return table.concat({ name or _("Logged in"), method }, " · ")
end

--- The diagnostics log's picture of this install (codes and true/false only): versions, device and
--- platform, whether background work can use child processes, the kind of login, and the
--- switches that change what runs. Written at start and on top of an export.
function M:diagnosticsEnvironment()
    local env = Diagnostics.environment(self.version)
    local ok_worker, BackgroundWorker = pcall(require, "airead.lib.background_worker")
    if ok_worker and type(BackgroundWorker.can_fork) == "function" then env.fork = BackgroundWorker.can_fork() == true end
    -- What cannot be read is left out: the log must never fail because of it. It only looks
    -- (peek): this runs at start, often the first read of a setting, and what get() reads first
    -- is saved.
    pcall(function()
        local settings = self.settings
        local function peek(key) return settings:peek(key) or {} end
        local account = peek("account")
        local logged_in = settings:is_cookie_configured() or settings:is_api_configured()
        local method = type(account) == "table" and account.login_method or nil
        env.login = not logged_in and "none" or (method ~= nil and method ~= "" and tostring(method) or "unknown")
        local sync = peek("sync")
        env.sync_open, env.sync_close = sync.pull_on_open == true, sync.upload_on_close == true
        local report = peek("read_report")
        env.report = report.enabled and tostring(report.mode or "on") or "off"
        local cache = peek("cache")
        env.prefetch = cache.auto_prefetch_next_chapter and (tonumber(cache.prefetch_chapter_count) or 0) or 0
        env.annotations = cache.show_annotations ~= false
        env.open_on_start = settings:peek("open_app_on_start") == true
        local update = peek("update")
        env.auto_update = update.auto_check == true
        env.channel = type(update.channel) == "string" and update.channel ~= "" and update.channel or "default"
    end)
    return env
end

--- The export's header: the install's picture, what waits to be sent (books with queued notes,
--- books with progress to send, hours of offline reading time) and WeRead's cooldown left.
function M:diagnosticsExportHeader()
    local header = self:diagnosticsEnvironment()
    pcall(function()
        local count = 0
        for _book in pairs(self.settings:get("pending_write_books", {}) or {}) do count = count + 1 end
        header.pending_writes = count
    end)
    pcall(function() header.pending_progress = self.progress_sync and self.progress_sync:pending_count() or 0 end)
    pcall(function()
        local rows = self.library_db and self.library_db:loadOfflineReading()
        header.backlog = type(rows) == "table" and #rows or 0
    end)
    pcall(function()
        local left = (tonumber(RateLimit.until_time()) or 0) - RateLimit.now()
        header.rate_limited_s = left > 0 and math.floor(left) or 0
    end)
    return header
end

--- 问题反馈: where to report, and 导出诊断信息 (airead.lib.diagnostics): the log of what the
-- plugin did and how it went, with the versions and the device, saved in the download folder.
function M:showAppFeedback()
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = T(_("Please report problems on the project page with a short description. Attaching the diagnostics helps: they record what aiRead did and how it went, without book titles, notes or account details.\n\n%1"),
            "https://github.com/MadSkittles/airead.koplugin/issues"),
        ok_text = _("Export diagnostics"),
        cancel_text = _("Close"),
        ok_callback = function()
            local path, err = Diagnostics.export(self.settings.cache_dir, self:diagnosticsExportHeader())
            UIManager:show(require("ui/widget/infomessage"):new{
                text = path and T(_("Diagnostics saved to:\n%1"), path)
                    or T(_("Could not export diagnostics:\n%1"), tostring(err)),
            })
        end,
    })
end

return M
