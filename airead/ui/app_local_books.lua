--[[--
本机书籍 (local books) on the App bookshelf: the books under one folder the user picked
(书架 → 导入 → 本机书籍), shown as a folder next to the WeRead shelf and opened in KOReader.
Nothing about them is sent to WeRead. Titles, authors and covers come from KOReader's cover
browser cache (BookInfoManager); for the books on screen that it has not seen yet they are
extracted in the background and the shelf refreshes when they are ready.

Settings: local_books = { root = folder } (small and bounded); the book list itself is only
kept in memory and rescanned when a folder changed.
]]

local LocalLibrary = require("airead.lib.app.local_library")
local PluginUtil = require("airead.lib.plugin_util")
local logger = require("airead.lib.logger")
local T = PluginUtil.T

local _ = PluginUtil.tr
local M = {}

-- Image files open in KOReader too, but they are not books.
local IMAGE_EXTENSIONS = { png = true, jpg = true, jpeg = true, gif = true, webp = true, bmp = true, svg = true,
    tif = true, tiff = true }
local COVER_W, COVER_H = 300, 450

local function lfs() return require("libs/libkoreader-lfs") end
local function device() return require("device") end
local function ui_manager() return require("ui/uimanager") end

local function file_system()
    return {
        list = function(dir)
            local ok, iter, state = pcall(lfs().dir, dir)
            if not ok or not iter then return nil end
            local names = {}
            for name in iter, state do
                if name ~= "." and name ~= ".." then names[#names + 1] = name end
            end
            return names
        end,
        attributes = function(path)
            local link = lfs().symlinkattributes(path)
            if link and link.mode == "link" then return { mode = "link" } end
            return lfs().attributes(path)
        end,
    }
end

local function book_info_manager()
    local ok, manager = pcall(require, "bookinfomanager")
    return ok and type(manager) == "table" and manager or nil
end

--- Folders that can't be the library folder (KOReader itself, the device system).
function M:localForbiddenFolders()
    local DataStorage = require("datastorage")
    local list = { DataStorage:getDataDir(), lfs().currentdir() }
    local Device = device()
    if Device:isKindle() then
        for _i, path in ipairs({ "/mnt/us/system", "/mnt/us/extensions", "/mnt/us/koreader", "/mnt/us/fonts",
            "/mnt/us/linkfonts" }) do list[#list + 1] = path end
    elseif Device:isKobo() then
        list[#list + 1] = "/mnt/onboard/.kobo"
        list[#list + 1] = "/mnt/onboard/.adds"
    end
    return list
end

function M:appLocalRoot()
    local value = self.settings:get("local_books")
    return type(value) == "table" and type(value.root) == "string" and value.root ~= "" and value.root or nil
end

local function is_supported(path)
    local ext = (path:match("%.([^./]+)$") or ""):lower()
    if ext == "" or IMAGE_EXTENSIONS[ext] or ext == "sdr" then return false end
    local ok, provider = pcall(function() return require("document/documentregistry"):hasProvider(path) end)
    return ok and provider and true or false
end

--- Scan the library folder now (skipping the plugin's own WeRead downloads).
function M:scanLocalLibrary()
    local root = self:appLocalRoot()
    if not root then
        self._local_index = nil
        return nil
    end
    local own = self.settings.cache_dir
    local started = os.clock()
    self._local_index = LocalLibrary.scan(root, file_system(), {
        is_supported = is_supported,
        skip = function(dir) return own ~= nil and (dir == own or dir:sub(1, #own + 1) == own .. "/") end,
    })
    self._local_books = nil
    logger.info("local library scanned:", #self._local_index.books, "books in",
        string.format("%.2fs", os.clock() - started), self._local_index.truncated and "(truncated)" or "")
    return self._local_index
end

-- KOReader reading history: path -> last opened time.
local function history_times()
    local times = {}
    local ok, history = pcall(require, "readhistory")
    if ok and type(history) == "table" and type(history.hist) == "table" then
        for _i, item in ipairs(history.hist) do
            if type(item) == "table" and item.file then times[item.file] = tonumber(item.time) or 0 end
        end
    end
    return times
end

--- Local book records for the shelf: { local_path, title, author, readUpdateTime } (the same
-- table until the library changes, so the shelf keeps its tiles).
function M:getAppLocalBooks()
    if not self:appLocalRoot() then return {} end
    if not self._local_index or self._local_index.root ~= self:appLocalRoot()
        or LocalLibrary.changed(self._local_index, file_system()) then
        self:scanLocalLibrary()
    end
    if self._local_books then return self._local_books end
    local times = history_times()
    local info = self._local_info or {}
    local books = {}
    for index, entry in ipairs(self._local_index and self._local_index.books or {}) do
        local known = info[entry.path]
        books[index] = {
            local_path = entry.path, title = known and known.title or entry.title, author = known and known.author,
            readUpdateTime = times[entry.path] or 0, size = entry.size, mtime = entry.mtime,
        }
    end
    self._local_books = books
    return books
end

function M:appLocalBookCount()
    return #self:getAppLocalBooks()
end

--- Finished in KOReader (book status 读完 / "complete" in its sidecar), cached per file.
function M:appLocalBookFinished(book)
    self._local_finished = self._local_finished or {}
    local path = book.local_path
    if self._local_finished[path] == nil then
        local ok, finished = pcall(function()
            local DocSettings = require("docsettings")
            if not DocSettings:hasSidecarFile(path) then return false end
            local summary = DocSettings:open(path):readSetting("summary")
            return type(summary) == "table" and summary.status == "complete"
        end)
        self._local_finished[path] = ok and finished or false
    end
    return self._local_finished[path]
end

------------------------------------------------------------------------------
-- Covers: PNG thumbnails under <data dir>/local-covers, made from BookInfoManager's cover.

local function cover_dir(self)
    return (self.settings.data_dir or self.settings.cache_dir or ".") .. "/local-covers"
end

local function cover_file(self, book)
    local key = require("airead.lib.crypto").md5_hex(table.concat({ book.local_path, tostring(book.size or ""),
        tostring(book.mtime or "") }, "|"))
    return cover_dir(self) .. "/" .. key .. ".png"
end

--- Bytes used by the 本机书籍 cover thumbnails (counted with the shelf images in 清理缓存).
function M:appLocalCoversSize()
    local total, dir = 0, cover_dir(self)
    local ok, iter, state = pcall(lfs().dir, dir)
    if not ok or not iter then return 0 end
    for name in iter, state do
        if name:match("%.png$") then total = total + (lfs().attributes(dir .. "/" .. name, "size") or 0) end
    end
    return total
end

--- Delete the thumbnails; they are made again from KOReader's cover cache when shown.
function M:clearAppLocalCovers()
    local dir = cover_dir(self)
    local ok, iter, state = pcall(lfs().dir, dir)
    if ok and iter then
        for name in iter, state do
            if name:match("%.png$") then os.remove(dir .. "/" .. name) end
        end
    end
    self._local_tried = nil
end

function M:appLocalCoverPath(book)
    local path = cover_file(self, book)
    return lfs().attributes(path, "mode") == "file" and path or nil
end

-- Save the cached cover of `book` as a thumbnail; remember title / author. Returns true when
-- BookInfoManager knows the book (with or without a cover), false when it must be extracted.
local function take_info(self, manager, book)
    local ok, info = pcall(manager.getBookInfo, manager, book.local_path, true)
    if not ok or type(info) ~= "table" or info.cover_fetched ~= "Y" or info.in_progress == 1 then return false end
    self._local_info = self._local_info or {}
    local title = type(info.title) == "string" and info.title ~= "" and info.title or nil
    local author = type(info.authors) == "string" and info.authors:gsub("\n", ", ") or nil
    self._local_info[book.local_path] = { title = title, author = author }
    if title then book.title = title end
    if author then book.author = author end
    if info.has_cover and info.cover_bb then
        pcall(function()
            local RenderImage = require("ui/renderimage")
            local bb = info.cover_bb
            local scale = math.min(COVER_W / bb:getWidth(), COVER_H / bb:getHeight(), 1)
            local thumb = scale < 1 and RenderImage:scaleBlitBuffer(bb, math.max(1, math.floor(bb:getWidth() * scale)),
                math.max(1, math.floor(bb:getHeight() * scale)), false) or bb
            require("util").makePath(cover_dir(self))
            thumb:writePNG(cover_file(self, book))
            if thumb ~= bb then thumb:free() end
        end)
    end
    if info.cover_bb then info.cover_bb:free() end
    return true
end

--- Covers and titles of `books` (local ones only): taken from BookInfoManager when it has
-- them, otherwise extracted in a background process; on_update() when something changed.
function M:loadAppLocalCovers(books, on_update)
    local manager = book_info_manager()
    if not manager then return end
    self._local_tried = self._local_tried or {}
    local missing, pending, changed = {}, {}, false
    for _i, book in ipairs(books) do
        local path = book.local_path
        if path and not self._local_tried[path] and not self:appLocalCoverPath(book) then
            if take_info(self, manager, book) then
                self._local_tried[path], changed = true, true
            else
                missing[#missing + 1] = { filepath = path, cover_specs = { max_cover_w = COVER_W, max_cover_h = COVER_H } }
                pending[#pending + 1] = book
            end
        end
    end
    if changed then self._local_books = nil end
    if #missing > 0 and not self._local_extracting then
        self._local_extracting = true
        if manager:extractInBackground(missing) == false then
            self._local_extracting = false
            for _i, item in ipairs(missing) do self._local_tried[item.filepath] = true end
        else
            local polls = 0
            local function poll()
                polls = polls + 1
                if manager:isExtractingInBackground() and polls < 120 then
                    ui_manager():scheduleIn(1, poll)
                    return
                end
                self._local_extracting = false
                for _i, book in ipairs(pending) do
                    take_info(self, manager, book)
                    self._local_tried[book.local_path] = true
                end
                self._local_books = nil
                if on_update then on_update() end
            end
            ui_manager():scheduleIn(1, poll)
        end
    end
    if changed and on_update then ui_manager():nextTick(on_update) end
end

------------------------------------------------------------------------------
-- Actions

-- Books opened from 本机书籍 read with the App's interface. KOReader opens them in a new
-- reader (a new plugin instance), so the mark lives in this module for this session, and
-- the reader saves it with the book (KOReader's book settings) so the book keeps the
-- interface when KOReader reopens it, e.g. at start-up.
local opened_from_app = {}
local APP_READER_MARK = "airead_app_reader"

function M:appOpenLocalBook(book)
    local path = book and book.local_path
    if not path or lfs().attributes(path, "mode") ~= "file" then
        require("airead.ui.app.widgets").toast(_("This file is no longer on the device"))
        self._local_index = nil
        return
    end
    opened_from_app[path] = true
    self:openFile(path)
end

--- Whether the file reads with the App's interface: opened from 本机书籍 now, or before
-- (doc_settings: the open book's KOReader settings, which keep the mark).
function M:localBookUsesAppChrome(path, doc_settings)
    if path == nil then return false end
    if opened_from_app[path] then
        if doc_settings then doc_settings:saveSetting(APP_READER_MARK, true) end
        return true
    end
    return doc_settings ~= nil and doc_settings:readSetting(APP_READER_MARK) == true
end

--- Choose the library folder (KOReader's folder picker), then scan it.
function M:appChooseLocalFolder(on_done)
    local Device = device()
    local start = self:appLocalRoot() or G_reader_settings:readSetting("home_dir")
        or (Device:isKindle() and "/mnt/us/documents") or Device.home_dir or lfs().currentdir()
    local PathChooser = require("ui/widget/pathchooser")
    local chooser = PathChooser:new{
        select_directory = true,
        select_file = false,
        path = start,
        onConfirm = function(path)
            local ok, reason = LocalLibrary.validate_root(path, self:localForbiddenFolders())
            if not ok then
                self:showInfo(reason == "system" and _("This folder holds system files. Choose the folder with your books, e.g. documents.")
                    or _("Choose the folder with your books, e.g. documents."))
                return
            end
            path = path:gsub("/+$", "")
            self.settings:set("local_books", { root = path })
            self.settings:flush()
            self._local_index, self._local_books, self._local_tried = nil, nil, nil
            local count = #self:getAppLocalBooks()
            require("airead.ui.app.widgets").toast(T(_("%1 local books imported"), count))
            if on_done then on_done(count) end
        end,
    }
    ui_manager():show(chooser)
end

--- Rescan the library folder (刷新 in the 本机书籍 folder).
function M:appRefreshLocalBooks()
    self._local_finished, self._local_tried = nil, nil
    self:scanLocalLibrary()
    return #self:getAppLocalBooks()
end

--- 导入 on the bookshelf: 本机书籍 (choose a folder) or 手机或电脑 (the import guide).
function M:showAppImportSheet(on_local_done)
    local root, count = self:appLocalRoot(), nil
    if root then count = #self:getAppLocalBooks() end
    local folder = root and (root:match("([^/]+)$") or root) or nil
    return require("airead.ui.app.import_sheet"):new{
        title = _("Import books"),
        rows = {
            {
                label = _("Books on this device"),
                sub = folder and T(_("%1 · %2 books"), folder, count) or _("Choose the folder that holds your ebooks"),
                button = folder and _("Change folder") or _("Choose folder"),
                callback = function() self:appChooseLocalFolder(on_local_done) end,
            },
            {
                label = _("From phone or computer"),
                sub = _("Import into WeRead, then refresh the shelf"),
                button = _("How to"),
                callback = function() self:showAppImportGuide() end,
            },
        },
    }:show()
end

return M
