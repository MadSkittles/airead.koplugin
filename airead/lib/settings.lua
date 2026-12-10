local DataStorage = require("datastorage")
local BookStore = require("airead.lib.book_store")
local Cookie = require("airead.lib.cookie")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")

local Settings = {}
Settings.__index = Settings
Settings.AUTH_SCHEMA_VERSION = 1

local defaults = {
    auth_schema_version = Settings.AUTH_SCHEMA_VERSION,
    device_fingerprint = "",
    api_key = "",
    cookies = {},
    wr_ticket = "",
    wr_wrpa = "",
    account = {
        name = "",
        user_vid = "",
        login_method = "",
        login_time = 0,
    },
    books = {},
    downloads = {},
    -- 启动时打开 aiRead (我的 → 设置): open the App when KOReader starts into its file manager.
    open_app_on_start = false,
    -- On like the WeRead app: reading-time reports carry the position, so they wait until the
    -- cloud progress has been checked on open.
    sync = {
        pull_on_open = true,
        upload_on_close = true,
        upload_interval_minutes = 0,
    },
    cache = {
        download_book_images = true,
        download_mp_images = false,
        download_underlines_and_thoughts = false,
        -- 相邻章节预加载: the chapters after the one being read come into the same 章节版 file in
        -- the background (airead.ui.range_reader), at least ten at a time.
        auto_prefetch_next_chapter = true,
        prefetch_chapter_count = 10,
        show_prefetch_notifications = true,
        show_annotations = true,
        -- When true, taps in the left/right edge zones never open thought popups
        -- (and native #wrthought link follow is suppressed there too).
        ignore_edge_thought_taps = true,
        -- Fraction of screen width on each side treated as the page-turn edge zone.
        edge_tap_ratio = 0.20,
        max_size_mb = 1024,
    },
    read_report = {
        enabled = false,
        mode = "manual",
        book_id = "",
        book_title = "",
        interval_seconds = 30,
        report_on_open = true,
    },
    thought_popup = {
        -- Thought popup height as a fraction of the screen height.
        height_ratio = 0.70,
        -- Popup font size relative to the document font size; used while
        -- font_size is unset. Zero follows the document font size exactly.
        font_size_relative = 0,
        -- Fixed absolute popup font size (unscaled px); when set it takes
        -- precedence over font_size_relative.
        font_size = nil,
        -- Popup position: "center" (TextViewer-style centered window with
        -- page buttons, default) or "bottom" (solid-line bottom bar).
        position = "center",
        -- Centered popup width as a fraction of the screen width (only used
        -- when position is "center").
        width_ratio = 0.8,
        -- Text contrast delta for the popup blocks: +9 (the default) renders
        -- every text block in pure black; lower values progressively lighten it.
        contrast = 9,
        -- Tap the left/right half of the popup to turn pages (bottom and
        -- centered positions; off by default).
        tap_to_page = false,
    },
    advanced = {
        developer_logs = false,
    },
    update = {
        auto_check = false,
        channel = "", -- "release" or "pre-release"; empty: the kind of version that runs
        prefer_proxy = true,
        last_check = 0,
        skipped_version = "",
        snoozed_version = "",
        snooze_until = 0,
        available_version = "",
        archive_url = "",
        checksum_url = "",
        archive_size = 0,
        release_notes = "",
        release_url = "",
    },
    shelf = {
        sort_order = "time_desc",
        paginated = true,
        view_mode = "list",
    },
    download_dir = "",
}

local function deepcopy(value)
    if type(value) ~= "table" then
        return value
    end
    local out = {}
    for key, item in pairs(value) do
        out[key] = deepcopy(item)
    end
    return out
end

local function ensure_dir(path)
    if not lfs.attributes(path, "mode") then
        lfs.mkdir(path)
    end
end

local function clear_auth_store(store)
    store:saveSetting("api_key", "")
    store:saveSetting("cookies", {})
    store:saveSetting("wr_ticket", "")
    store:saveSetting("wr_wrpa", "")
    store:saveSetting("account", deepcopy(defaults.account))
    -- 墨水屏客户端授权 belongs to the account: forget it with the login.
    store:saveSetting("eink", nil)
end

function Settings:new()
    local Environment = require("airead.lib.mock_environment")
    local environment = Environment.active()
    local mock_endpoint
    if environment.enabled then
        -- Invalid saved configuration must never silently select production.
        mock_endpoint = assert(Environment.endpoint(environment))
    end
    local name = mock_endpoint and "airead-mock" or "airead"
    local data_dir = DataStorage:getFullDataDir() .. "/" .. name
    ensure_dir(data_dir)
    local obj = {
        data_dir = data_dir,
        default_cache_dir = data_dir .. "/cache",
        settings_file = DataStorage:getSettingsDir() .. "/" .. name .. ".lua",
        mock_endpoint = mock_endpoint,
        collection_name = name,
    }
    obj.store = LuaSettings:open(obj.settings_file)
    if mock_endpoint then
        obj.store:saveSetting("auth_schema_version", Settings.AUTH_SCHEMA_VERSION)
        obj.store:saveSetting("api_key", "mock-api-key")
        obj.store:saveSetting("cookies", { wr_skey = "mock-only", wr_vid = "900000" })
        obj.store:saveSetting("account", { name = "Mock", user_vid = "900000", login_method = "mock" })
        obj.store:saveSetting("wr_ticket", "")
        obj.store:saveSetting("wr_wrpa", "")
        -- A test must not move downloaded files into a production cache.
        obj.store:saveSetting("download_dir", "")
        obj.store:flush()
    end
    -- cache_dir is the download root; defaults to <data_dir>/cache unless overridden.
    local download_dir = obj.store:readSetting("download_dir", "")
    obj.cache_dir = (type(download_dir) == "string" and download_dir ~= "") and download_dir or obj.default_cache_dir
    ensure_dir(obj.cache_dir)
    local cache = obj.store:readSetting("cache", deepcopy(defaults.cache))
    local cache_changed = false
    if cache.download_book_images == nil then
        cache.download_book_images = cache.download_images ~= false
        cache_changed = true
    end
    if cache.download_mp_images == nil then
        cache.download_mp_images = false
        cache_changed = true
    end
    if cache.book_footnotes_in_popup ~= nil then
        cache.book_footnotes_in_popup = nil
        cache_changed = true
    end
    if cache.download_underlines_and_thoughts == nil then
        cache.download_underlines_and_thoughts = false
        cache_changed = true
    end
    if cache.auto_prefetch_next_chapter == nil then
        cache.auto_prefetch_next_chapter = true
        cache_changed = true
    end
    -- 章节版: reading on inside one file needs 相邻章节预加载, which was off by default before;
    -- it is turned on once for every install, ten chapters at a time at least.
    if not obj.store:readSetting("read_ahead_on", nil) then
        cache.auto_prefetch_next_chapter = true
        if (tonumber(cache.prefetch_chapter_count) or 1) < 10 then cache.prefetch_chapter_count = 10 end
        obj.store:saveSetting("read_ahead_on", true)
        cache_changed = true
    end
    if cache.show_prefetch_notifications == nil then
        cache.show_prefetch_notifications = true
        cache_changed = true
    end
    if cache.show_annotations == nil then
        cache.show_annotations = true
        cache_changed = true
    end
    if cache.ignore_edge_thought_taps == nil then
        cache.ignore_edge_thought_taps = true
        cache_changed = true
    end
    if cache.edge_tap_ratio == nil then
        cache.edge_tap_ratio = 0.20
        cache_changed = true
    end
    if cache.download_images ~= nil then
        cache.download_images = nil
        cache_changed = true
    end
    if cache_changed then
        obj.store:saveSetting("cache", cache)
        obj.store:flush()
    end
    local legacy_changed = false
    -- 1.0.0 had both progress switches off by default, and KOReader saves a default the first
    -- time it is read: on a device upgraded from it, books never went to their cloud position.
    -- Once, both off becomes both on (the 1.1.0 defaults); one off was a choice and stays.
    if not obj.store:readSetting("progress_switches_fixed", nil) then
        local sync = obj.store:readSetting("sync", nil)
        if type(sync) == "table" and sync.pull_on_open == false and sync.upload_on_close == false then
            sync.pull_on_open, sync.upload_on_close = true, true
            obj.store:saveSetting("sync", sync)
        end
        obj.store:saveSetting("progress_switches_fixed", true)
        legacy_changed = true
    end
    -- Until 1.2.0-beta.7 the progress sync, and in 1.2.0-beta.14 the diagnostics at start, read the
    -- switches with an empty table as the default: a new install kept {} and synced nothing, though
    -- both are on by default. Neither switch ever set: both on. One set was a choice and stays; an
    -- empty table never is one, so this holds at every start.
    local sync = obj.store:readSetting("sync", nil)
    if type(sync) == "table" and sync.pull_on_open == nil and sync.upload_on_close == nil then
        sync.pull_on_open, sync.upload_on_close = true, true
        obj.store:saveSetting("sync", sync)
        legacy_changed = true
    end
    for _, key in ipairs({
        "config_auth_fingerprint",
        "config_preferences_fingerprint",
        "config_loaded",
        "curl_payload",
    }) do
        if obj.store:readSetting(key, nil) ~= nil then
            if type(obj.store.delSetting) == "function" then
                obj.store:delSetting(key)
            else
                obj.store:saveSetting(key, nil)
            end
            legacy_changed = true
        end
    end
    local stored_auth_version = tonumber(obj.store:readSetting("auth_schema_version", 0)) or 0
    if stored_auth_version < Settings.AUTH_SCHEMA_VERSION then
        -- Authentication before schema v1 may have come from legacy manual
        -- flows and has no reliable QR account provenance.
        -- Invalidate only credentials; books, downloads and user preferences
        -- remain intact and the UI will guide the user through a fresh QR login.
        clear_auth_store(obj.store)
        obj.store:saveSetting("auth_schema_version", Settings.AUTH_SCHEMA_VERSION)
        legacy_changed = true
    end
    if legacy_changed then
        obj.store:flush()
    end
    return setmetatable(obj, self)
end

function Settings:get(key, default)
    if default == nil then
        default = defaults[key]
    end
    if key ~= "books" then
        return self.store:readSetting(key, deepcopy(default))
    end
    local indexes = self.store:readSetting("books", {})
    local books = {}
    for book_id, index in pairs(indexes or {}) do
        books[book_id] = BookStore.load(self, book_id, index)
    end
    return books
end

--- A setting as get() reads it (a key never saved reads as its default), without saving anything:
--- for code that only looks, like the diagnostics log. KOReader saves a default given to the first
--- read of a key, so a look with get() and a default of its own decides what the plugin reads later.
function Settings:peek(key)
    local value = self.store:readSetting(key)
    if value == nil then return deepcopy(defaults[key]) end
    return value
end

--- One book's record (nil when there is none), without reading the others' record files.
function Settings:get_book(book_id)
    local indexes = self.store:readSetting("books", {}) or {}
    local key = tostring(book_id or "")
    if indexes[key] ~= nil then return BookStore.load(self, key, indexes[key]) end
    local number = tonumber(key)
    if number and indexes[number] ~= nil then return BookStore.load(self, number, indexes[number]) end
    return nil
end

--- Change some fields of one book's record (field → value; false removes the field), reading and
--- writing that book's files only: get/set("books") decode and encode every record, and a long
--- book's chapter lists make one 100 KB. Fields of the reading state (where the book was left,
--- what waits to be uploaded) touch its reading_state.json alone. A book without a record is
--- added through the collection.
function Settings:patch_book(book_id, patch)
    local key = tostring(book_id or "")
    local indexes = self.store:readSetting("books", {}) or {}
    local index_key = key
    if indexes[index_key] == nil and tonumber(key) and indexes[tonumber(key)] ~= nil then
        index_key = tonumber(key)
    end
    local index = indexes[index_key]
    local function apply(book)
        for field, value in pairs(patch) do
            if value == false then book[field] = nil else book[field] = deepcopy(value) end
        end
        return book
    end
    if index == nil then
        local books = self:get("books")
        books[key] = apply(books[key] or { book_id = key })
        self:set("books", books)
        self:flush()
        return true
    end
    if BookStore.reading_only(patch) then
        local ok, err = BookStore.patch_reading_state(self, key, index, patch)
        if not ok then error("Could not save book data: " .. tostring(err)) end
        return true
    end
    -- Answers worked out from the records (detectWeReadBook) are asked again.
    self.books_generation = (self.books_generation or 0) + 1
    local ok, saved_index = BookStore.save(self, key, apply(BookStore.load(self, key, index)))
    if not ok then error("Could not save book data: " .. tostring(saved_index)) end
    if type(index) ~= "table" or saved_index.cache_dir ~= index.cache_dir then
        indexes[index_key] = saved_index
        self.store:saveSetting("books", indexes)
        self:flush()
    end
    return true
end

--- Each book's folder from the index alone, without reading the record files: { [book_id] = dir }.
function Settings:book_dirs()
    local dirs = {}
    for book_id, index in pairs(self.store:readSetting("books", {}) or {}) do
        dirs[tostring(book_id)] = BookStore.cache_dir(self, book_id, index)
    end
    return dirs
end

function Settings:set(key, value)
    if key == "books" and type(value) == "table" then
        -- Answers worked out from the records (detectWeReadBook) are asked again.
        self.books_generation = (self.books_generation or 0) + 1
        local indexes = {}
        for book_id, book in pairs(value) do
            local ok, index_or_err = BookStore.save(self, book_id, book)
            if not ok then
                error("Could not save book data: " .. tostring(index_or_err))
            end
            indexes[book_id] = index_or_err
        end
        value = indexes
    end
    self.store:saveSetting(key, value)
end

function Settings:delete(key)
    if type(self.store.delSetting) == "function" then
        self.store:delSetting(key)
    else
        self.store:saveSetting(key, nil)
    end
end

function Settings:has_legacy_book_records()
    local books = self.store:readSetting("books", {})
    return not BookStore.is_minimal_index(books)
end

function Settings:flush()
    self.store:flush()
end

function Settings:get_device_fingerprint()
    local fingerprint = self:get("device_fingerprint", "")
    if type(fingerprint) == "string" and #fingerprint <= 10
        and fingerprint:match("^%d+$") and tonumber(fingerprint) <= 4294967295 then
        return fingerprint
    end

    -- Match the website's unsigned 32-bit decimal wr_fp format. This identifies
    -- an installation, not an account, and must survive logout and QR retries.
    local source = io.open("/dev/urandom", "rb")
    if not source then error("Could not generate WeRead device fingerprint") end
    local bytes = source:read(4)
    source:close()
    if not bytes or #bytes ~= 4 then
        error("Could not generate WeRead device fingerprint")
    end
    local a, b, c, d = bytes:byte(1, 4)
    fingerprint = string.format("%.0f", ((a * 256 + b) * 256 + c) * 256 + d)
    self:set("device_fingerprint", fingerprint)
    self:flush()
    return fingerprint
end

function Settings:update_auth(credentials, options)
    credentials = credentials or {}
    options = options or {}
    local changed = false

    if type(credentials.cookies) == "table" then
        local cookies = credentials.cookies
        if options.replace_cookies ~= true then
            cookies = Cookie.merge(self:get("cookies", {}), cookies)
        else
            cookies = deepcopy(cookies)
        end
        self:set("cookies", cookies)
        changed = true
    end

    for _, key in ipairs({ "api_key", "wr_ticket", "wr_wrpa" }) do
        local value = credentials[key]
        if type(value) == "string" then
            self:set(key, value)
            changed = true
        end
    end
    if type(credentials.account) == "table" then
        self:set("account", deepcopy(credentials.account))
        changed = true
    end
    -- The e-ink record renewed in a background worker, sent back with the cookies made from it.
    if type(credentials.eink) == "table" then
        self:set("eink", deepcopy(credentials.eink))
        changed = true
    end

    if changed and options.flush ~= false then
        self:flush()
    end
    return changed
end

function Settings:merge_set_cookie(set_cookie, options)
    if not set_cookie or set_cookie == "" then
        return false
    end
    local cookies = Cookie.merge_set_cookie(self:get("cookies", {}), set_cookie)
    return self:update_auth({ cookies = cookies }, {
        replace_cookies = true,
        flush = not options or options.flush ~= false,
    })
end

function Settings:get_all()
    local all = {}
    for key in pairs(defaults) do
        all[key] = self:get(key)
    end
    return all
end

function Settings:get_download_dir()
    return self.cache_dir
end

-- Pass nil or "" to reset to the default download directory.
function Settings:set_download_dir(path)
    if self.mock_endpoint then return self.cache_dir end
    if type(path) ~= "string" or path == "" then
        self:set("download_dir", "")
        self.cache_dir = self.default_cache_dir
    else
        self:set("download_dir", path)
        self.cache_dir = path
    end
    self:flush()
    ensure_dir(self.cache_dir)
    return self.cache_dir
end

function Settings:reset_account()
    clear_auth_store(self.store)
    self:flush()
end

function Settings:is_cookie_configured()
    return Cookie.has_login_cookie(self:get("cookies", {})) == true
end

function Settings:is_api_configured()
    return self:get("api_key", "") ~= ""
end

return Settings
