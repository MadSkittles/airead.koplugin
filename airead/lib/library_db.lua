-- SQLite-backed offline index for shelf entries, book details, and catalogs.
-- Downloaded EPUB/HTML files remain in the ordinary cache directory; this
-- database only stores small, queryable metadata needed to browse offline.

local logger = require("airead.lib.logger")
local Crypto = require("airead.lib.crypto")

local ok_json, json = pcall(require, "json")
if not ok_json then
    ok_json, json = pcall(require, "rapidjson")
end

local LibraryDB = {}
LibraryDB.__index = LibraryDB

local function getSQ3()
    local ok, SQ3 = pcall(require, "lua-ljsqlite3/init")
    return ok and SQ3 or nil
end

local function encode(value)
    if not ok_json then return nil, "JSON module is not available" end
    local ok, result = pcall(function()
        return json.encode and json.encode(value) or json:encode(value)
    end)
    return ok and result or nil, ok and nil or result
end

local function decode(value)
    if type(value) ~= "string" or value == "" or not ok_json then return nil end
    local ok, result = pcall(function()
        return json.decode and json.decode(value) or json:decode(value)
    end)
    return ok and type(result) == "table" and result or nil
end

local function close_statement(stmt)
    if stmt then pcall(function() stmt:close() end) end
end

-- Catalogs already in the database this session (database path + book id -> signature).
-- ensureChaptersLoaded heals the database at book open, on every toolbar refresh and on every
-- reading-time tick; an unchanged catalog then costs one encode pass instead of a rewrite.
local written_catalogs = {}

-- FNV-1a over the chapter payloads, one separator between them.
local function catalog_signature(payloads)
    local h
    for _i, payload in ipairs(payloads) do
        h = Crypto.fnv1a32(payload .. "\n", h)
    end
    return #payloads .. ":" .. tostring(h)
end

function LibraryDB:new(settings)
    local data_dir = settings.data_dir or settings.cache_dir or "."
    return setmetatable({
        settings = settings,
        data_dir = data_dir,
    }, self)
end

-- The hash keeps the user VID out of filenames while giving each login a
-- stable database that can be reused when the user switches back.
function LibraryDB:accountKey()
    local account = self.settings:get("account", {})
    local user_vid = type(account) == "table" and account.user_vid or nil
    if user_vid == nil or tostring(user_vid) == "" then return nil end
    return string.sub(Crypto.sha256_hex("weread-library:" .. tostring(user_vid)), 1, 20)
end

function LibraryDB:databasePath()
    local account_key = self:accountKey()
    if not account_key then return nil end
    return self.data_dir .. "/library-" .. account_key .. ".db"
end

function LibraryDB:open()
    local path = self:databasePath()
    if not path then
        logger.info("library_db skipped without an identified account")
        return nil
    end
    local SQ3 = getSQ3()
    if not SQ3 then
        logger.warn("library_db lua-ljsqlite3 unavailable")
        return nil
    end
    local ok, db = pcall(SQ3.open, path)
    if not ok or not db then
        logger.warn("library_db open failed:", path, db)
        return nil
    end
    local schema_ok, schema_err = pcall(function()
        db:exec("PRAGMA journal_mode=WAL")
        db:exec("PRAGMA synchronous=NORMAL")
        db:exec([[
            CREATE TABLE IF NOT EXISTS books (
                book_id           TEXT PRIMARY KEY,
                kind              TEXT NOT NULL DEFAULT 'book',
                payload           TEXT NOT NULL,
                on_shelf          INTEGER NOT NULL DEFAULT 0,
                shelf_position    INTEGER,
                shelf_updated_at  INTEGER,
                detail_updated_at INTEGER,
                detail_payload    TEXT
            ) WITHOUT ROWID
        ]])
        db:exec([[
            CREATE TABLE IF NOT EXISTS chapters (
                book_id      TEXT NOT NULL,
                chapter_uid  TEXT NOT NULL,
                position     INTEGER NOT NULL,
                payload      TEXT NOT NULL,
                updated_at   INTEGER NOT NULL,
                PRIMARY KEY (book_id, chapter_uid)
            ) WITHOUT ROWID
        ]])
        db:exec([[
            CREATE TABLE IF NOT EXISTS shelf_state (
                name TEXT PRIMARY KEY,
                payload TEXT NOT NULL
            ) WITHOUT ROWID
        ]])
        -- Reading time recorded offline, waiting to be reported (airead.lib.reading_time_ledger):
        -- one row per book and hour. offline_reading (one row per book and day) is the earlier
        -- layout; loadOfflineReading() moves its rows over.
        db:exec([[
            CREATE TABLE IF NOT EXISTS offline_reading_hours (
                book_id    TEXT NOT NULL,
                hour       INTEGER NOT NULL,
                zone       TEXT NOT NULL,
                seconds    INTEGER NOT NULL,
                updated_at INTEGER,
                PRIMARY KEY (book_id, hour, zone)
            ) WITHOUT ROWID
        ]])
        db:exec([[
            CREATE TABLE IF NOT EXISTS offline_reading (
                book_id    TEXT NOT NULL,
                day        TEXT NOT NULL,
                seconds    INTEGER NOT NULL,
                updated_at INTEGER,
                PRIMARY KEY (book_id, day)
            ) WITHOUT ROWID
        ]])
        -- Adds the richer detail snapshot for databases created by an early
        -- development build. Duplicate-column errors are intentionally ignored.
        pcall(function() db:exec("ALTER TABLE books ADD COLUMN detail_payload TEXT") end)
        db:exec("CREATE INDEX IF NOT EXISTS chapters_position ON chapters(book_id, position)")
    end)
    if not schema_ok then
        logger.warn("library_db schema init failed:", schema_err)
        pcall(function() db:close() end)
        return nil
    end
    return db
end

function LibraryDB:cacheShelf(books, archives)
    local db = self:open()
    if not db or type(books) ~= "table" then return false end
    local transaction_open = false
    local stmt
    local ok, err = pcall(function()
        db:exec("BEGIN")
        transaction_open = true
        db:exec("UPDATE books SET on_shelf=0, shelf_position=NULL")
        stmt = db:prepare([[
            INSERT INTO books
                (book_id, kind, payload, on_shelf, shelf_position, shelf_updated_at)
            VALUES (?, ?, ?, 1, ?, ?)
            ON CONFLICT(book_id) DO UPDATE SET
                kind=excluded.kind,
                payload=excluded.payload,
                on_shelf=1,
                shelf_position=excluded.shelf_position,
                shelf_updated_at=excluded.shelf_updated_at
        ]])
        local now = os.time()
        for position, book in ipairs(books) do
            local book_id = book.book_id or book.bookId
            local payload, encode_err = encode(book)
            if book_id and payload then
                local kind = tostring(book_id):match("^MP_WXS_") and "mp" or "book"
                stmt:reset():bind(tostring(book_id), kind, payload, position, now):step()
            elseif encode_err then
                error(encode_err)
            end
        end
        close_statement(stmt)
        stmt = nil
        -- Keep groups and their membership in the same snapshot as the books.
        if archives ~= nil then
            local payload, encode_err = encode(archives)
            if not payload then error(encode_err) end
            stmt = db:prepare([[
                INSERT INTO shelf_state (name, payload) VALUES ('archives', ?)
                ON CONFLICT(name) DO UPDATE SET payload=excluded.payload
            ]])
            stmt:reset():bind(payload):step()
            close_statement(stmt)
            stmt = nil
        end
        db:exec("COMMIT")
        transaction_open = false
    end)
    close_statement(stmt)
    if not ok and transaction_open then pcall(function() db:exec("ROLLBACK") end) end
    pcall(function() db:close() end)
    if not ok then logger.warn("library_db shelf write failed:", err) end
    return ok
end

--- Cache an auxiliary /shelf/sync field (e.g. "mp", "albums") with the shelf.
-- Stored as "extra:<name>" so it can never clobber core shelf_state rows.
function LibraryDB:cacheShelfExtra(name, value)
    if type(name) ~= "string" or name == "" then return false end
    local payload = encode(value)
    if not payload then return false end
    local db = self:open()
    if not db then return false end
    local stmt
    local ok, err = pcall(function()
        stmt = db:prepare([[
            INSERT INTO shelf_state (name, payload) VALUES (?, ?)
            ON CONFLICT(name) DO UPDATE SET payload=excluded.payload
        ]])
        stmt:reset():bind("extra:" .. name, payload):step()
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    if not ok then logger.warn("library_db shelf extra write failed:", err) end
    return ok
end

function LibraryDB:getShelfExtra(name)
    if type(name) ~= "string" or name == "" then return nil end
    local db = self:open()
    if not db then return nil end
    local stmt, value
    local ok = pcall(function()
        stmt = db:prepare("SELECT payload FROM shelf_state WHERE name=?")
        local row = stmt:reset():bind("extra:" .. name):step()
        value = row and decode(row[1]) or nil
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    return ok and value or nil
end

function LibraryDB:getShelfArchives()
    local db = self:open()
    if not db then return nil end
    local stmt, archives
    local ok = pcall(function()
        stmt = db:prepare("SELECT payload FROM shelf_state WHERE name='archives'")
        local row = stmt:reset():step()
        archives = row and decode(row[1]) or nil
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    return ok and archives or nil
end

function LibraryDB:getShelf()
    local db = self:open()
    if not db then return nil end
    local books = {}
    local ok, stmt = pcall(function()
        return db:prepare([[
            SELECT payload FROM books
            WHERE on_shelf=1
            ORDER BY shelf_position, book_id
        ]])
    end)
    if ok and stmt then
        local row = stmt:reset():step()
        while row do
            local book = decode(row[1])
            if book then books[#books + 1] = book end
            row = stmt:step()
        end
    end
    close_statement(stmt)
    pcall(function() db:close() end)
    return ok and books or nil
end

-- Plugin-named fields that hold what WeRead says: the book's id, when its page was loaded, and
-- the reading context (the chapter it was read in: a book opened again from the App opens there).
local WEREAD_FIELDS = { book_id = true, detail_updated_at = true,
    chapter_uid = true, chapter_idx = true, chapter_offset = true }
-- Fields without an underscore that hold this device's state: the catalog (in its own table),
-- Web Reader session values and this device's figures on the App's shelf.
local DEVICE_FIELDS = { chapters = true, psvts = true, pclts = true, token = true,
    localPercent = true, localReadTime = true }

--- What the library keeps of a book record: what WeRead says about the book (its fields are
--- camelCase: the shelf's and the book page's) and the reading context, to browse it offline.
--- Never this device's state of the book (the plugin's snake_case fields and DEVICE_FIELDS: its
--- downloaded files, where it was left here, what waits to be synced, sessions), which the record
--- holds. Whole records kept here filled a record opened from the App again with what it had
--- dropped since: a book whose downloads were cleared got its deleted files and old positions back.
function LibraryDB.book_details(book)
    local details = {}
    if type(book) ~= "table" then return details end
    for key, value in pairs(book) do
        if type(key) == "string" and (WEREAD_FIELDS[key]
                or (not key:find("_", 1, true) and not DEVICE_FIELDS[key])) then
            details[key] = value
        end
    end
    return details
end

function LibraryDB:putBook(book)
    if type(book) ~= "table" then return false end
    local book_id = book.book_id or book.bookId
    local payload = encode(LibraryDB.book_details(book))
    if not book_id or not payload then return false end
    local db = self:open()
    if not db then return false end
    local stmt
    local ok, err = pcall(function()
        stmt = db:prepare([[
            INSERT INTO books
                (book_id, kind, payload, detail_payload, detail_updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(book_id) DO UPDATE SET
                kind=excluded.kind,
                detail_payload=excluded.detail_payload,
                detail_updated_at=excluded.detail_updated_at
        ]])
        local kind = tostring(book_id):match("^MP_WXS_") and "mp" or "book"
        stmt:reset():bind(tostring(book_id), kind, payload, payload, os.time()):step()
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    if not ok then logger.warn("library_db book write failed:", err) end
    return ok
end

function LibraryDB:getBook(book_id)
    if not book_id then return nil end
    local db = self:open()
    if not db then return nil end
    local stmt
    local result
    local ok = pcall(function()
        stmt = db:prepare("SELECT COALESCE(detail_payload, payload) FROM books WHERE book_id=?")
        local row = stmt:reset():bind(tostring(book_id)):step()
        result = row and decode(row[1]) or nil
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    -- Rows written by older versions hold whole records: what WeRead says only.
    return ok and result and LibraryDB.book_details(result) or nil
end

function LibraryDB:putChapters(book_id, chapters)
    if not book_id or type(chapters) ~= "table" then return false end
    local payloads = {}
    for position, chapter in ipairs(chapters) do
        local payload, encode_err = encode(chapter)
        if not payload then
            logger.warn("library_db catalog write failed:", encode_err)
            return false
        end
        payloads[position] = payload
    end
    local key = self:databasePath() .. "\0" .. tostring(book_id)
    local signature = catalog_signature(payloads)
    if written_catalogs[key] == signature then return true end
    local db = self:open()
    if not db then return false end
    local transaction_open = false
    local stmt
    local ok, err = pcall(function()
        db:exec("BEGIN")
        transaction_open = true
        local delete_stmt = db:prepare("DELETE FROM chapters WHERE book_id=?")
        delete_stmt:reset():bind(tostring(book_id)):step()
        delete_stmt:close()
        stmt = db:prepare([[
            INSERT INTO chapters (book_id, chapter_uid, position, payload, updated_at)
            VALUES (?, ?, ?, ?, ?)
        ]])
        local now = os.time()
        for position, chapter in ipairs(chapters) do
            local uid = chapter.chapterUid or chapter.chapterId or position
            stmt:reset():bind(tostring(book_id), tostring(uid), position, payloads[position], now):step()
        end
        close_statement(stmt)
        stmt = nil
        db:exec("COMMIT")
        transaction_open = false
    end)
    close_statement(stmt)
    if not ok and transaction_open then pcall(function() db:exec("ROLLBACK") end) end
    pcall(function() db:close() end)
    if not ok then logger.warn("library_db catalog write failed:", err) end
    if ok then written_catalogs[key] = signature end
    return ok
end

function LibraryDB:getChapters(book_id)
    if not book_id then return nil end
    local db = self:open()
    if not db then return nil end
    local chapters = {}
    local stmt
    local ok = pcall(function()
        stmt = db:prepare([[
            SELECT payload FROM chapters WHERE book_id=? ORDER BY position
        ]])
        local row = stmt:reset():bind(tostring(book_id)):step()
        while row do
            local chapter = decode(row[1])
            if chapter then chapters[#chapters + 1] = chapter end
            row = stmt:step()
        end
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    return ok and #chapters > 0 and chapters or nil
end

--- Offline reading time rows ({ book_id, day, seconds, updated_at }) for this account.
local function select_rows(db, sql, convert)
    local rows, stmt = {}, nil
    pcall(function()
        stmt = db:prepare(sql)
        local row = stmt:reset():step()
        while row do
            rows[#rows + 1] = convert(row)
            row = stmt:step()
        end
    end)
    close_statement(stmt)
    return rows
end

--- Offline reading time rows ({ book_id, hour, zone, seconds, updated_at }). Rows of the earlier
-- per-day layout are moved over (airead.lib.reading_time_ledger.from_days) on the first load.
function LibraryDB:loadOfflineReading()
    local db = self:open()
    if not db then return {} end
    local rows = select_rows(db,
        "SELECT book_id, hour, zone, seconds, updated_at FROM offline_reading_hours ORDER BY hour, book_id",
        function(row)
            return { book_id = tostring(row[1]), hour = tonumber(row[2]) or 0, zone = tostring(row[3]),
                seconds = tonumber(row[4]) or 0, updated_at = tonumber(row[5]) }
        end)
    local legacy = select_rows(db, "SELECT book_id, day, seconds, updated_at FROM offline_reading",
        function(row)
            return { book_id = tostring(row[1]), day = tostring(row[2]), seconds = tonumber(row[3]) or 0,
                updated_at = tonumber(row[4]) }
        end)
    pcall(function() db:close() end)
    if #legacy > 0 then
        local Ledger = require("airead.lib.reading_time_ledger")
        for _i, moved in ipairs(Ledger.from_days(legacy, Ledger.time_zone)) do
            local merged = false
            for _j, row in ipairs(rows) do
                if row.book_id == moved.book_id and row.hour == moved.hour and row.zone == moved.zone then
                    row.seconds = math.min(3600, row.seconds + moved.seconds)
                    merged = true
                    break
                end
            end
            if not merged then rows[#rows + 1] = moved end
        end
        if self:saveOfflineReading(rows, { clear_legacy = true }) then
            logger.info("library_db: moved", #legacy, "offline reading days to hour rows")
        end
    end
    return rows
end

--- Replace the offline reading time rows (a handful: one per book and hour).
-- opts.clear_legacy: also empty the earlier per-day table (same transaction).
function LibraryDB:saveOfflineReading(rows, opts)
    local db = self:open()
    if not db then return false end
    local stmt
    local transaction_open = false
    local ok, err = pcall(function()
        db:exec("BEGIN")
        transaction_open = true
        db:exec("DELETE FROM offline_reading_hours")
        if opts and opts.clear_legacy then db:exec("DELETE FROM offline_reading") end
        stmt = db:prepare("INSERT INTO offline_reading_hours (book_id, hour, zone, seconds, updated_at) VALUES (?, ?, ?, ?, ?)")
        for _i, row in ipairs(rows or {}) do
            if (tonumber(row.seconds) or 0) > 0 and tonumber(row.hour) then
                stmt:reset():bind(tostring(row.book_id), math.floor(tonumber(row.hour)), tostring(row.zone or "+08:00"),
                    math.floor(tonumber(row.seconds)), tonumber(row.updated_at) or 0):step()
            end
        end
        db:exec("COMMIT")
        transaction_open = false
    end)
    close_statement(stmt)
    if not ok and transaction_open then pcall(function() db:exec("ROLLBACK") end) end
    pcall(function() db:close() end)
    if not ok then logger.warn("library_db offline reading save failed:", err) end
    return ok
end

return LibraryDB
