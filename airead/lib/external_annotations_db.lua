-- SQLite persistence for annotations projected onto arbitrary local books.
--
-- This data is intentionally kept out of settings/airead.lua: bindings,
-- XPointer ranges, quotations, and thoughts can grow with every synced book.

local logger = require("airead.lib.logger")
local Crypto = require("airead.lib.crypto")

local ok_json, json = pcall(require, "json")
if not ok_json then
    ok_json, json = pcall(require, "rapidjson")
end

local ExternalAnnotationsDB = {}
ExternalAnnotationsDB.__index = ExternalAnnotationsDB
ExternalAnnotationsDB.LEGACY_SETTINGS_KEY = "external_annotations"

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

--- Copy a file in chunks (a database can be several MB).
local function copy_file(from, to)
    local source = io.open(from, "rb")
    if not source then return false end
    local target = io.open(to, "wb")
    if not target then source:close() return false end
    while true do
        local chunk = source:read(65536)
        if not chunk then break end
        target:write(chunk)
    end
    source:close()
    target:close()
    return true
end

--- options (for tests): remove_file(path), move_file(from, to), copy_file(from, to).
function ExternalAnnotationsDB:new(settings, options)
    options = options or {}
    local data_dir = settings.data_dir or settings.cache_dir or "."
    return setmetatable({
        settings = settings,
        data_dir = data_dir .. "/external-annotations",
        remove_file = options.remove_file or os.remove,
        move_file = options.move_file or os.rename,
        copy_file = options.copy_file or copy_file,
        relink_checked = {},
        identity_known = {},
    }, self)
end

------------------------------------------------------------------------------
-- A moved or renamed local book keeps its WeRead match and downloaded thoughts. Its data is
-- in a database named after the file's path; bound books are also remembered by content (as
-- 觅阅 does: the size and the first and last 8 KB), so when one turns up under a new path
-- without data, its database moves over, or is copied when the old file is still there.

local FINGERPRINT_BYTES = 8192

--- "<size>-<hash of the first and last 8 KB>" of a file, nil when it cannot be read.
function ExternalAnnotationsDB.fingerprint(path)
    local lfs = require("libs/libkoreader-lfs")
    if lfs.attributes(path, "mode") ~= "file" then return nil end
    local file = io.open(path, "rb")
    if not file then return nil end
    local size = file:seek("end") or 0
    file:seek("set", 0)
    local head = file:read(FINGERPRINT_BYTES) or ""
    local tail = ""
    if size > FINGERPRINT_BYTES then
        file:seek("set", math.max(FINGERPRINT_BYTES, size - FINGERPRINT_BYTES))
        tail = file:read(FINGERPRINT_BYTES) or ""
    end
    file:close()
    return string.format("%d-%08x", size, Crypto.fnv1a32(tail, Crypto.fnv1a32(head)) % 4294967296)
end

function ExternalAnnotationsDB:identityPath()
    return self.data_dir .. "/moved-books.json"
end

-- fingerprint -> path of the bound book's data (loaded once).
function ExternalAnnotationsDB:_identities()
    if not self.identities then
        local file = io.open(self:identityPath(), "rb")
        local text = file and file:read("*a") or nil
        if file then file:close() end
        self.identities = decode(text) or {}
    end
    return self.identities
end

function ExternalAnnotationsDB:_saveIdentities()
    local lfs = require("libs/libkoreader-lfs")
    if not lfs.attributes(self.data_dir, "mode") then lfs.mkdir(self.data_dir) end
    local text = encode(self.identities or {})
    local file = text and io.open(self:identityPath(), "wb")
    if not file then
        logger.warn("moved-book index not saved:", self:identityPath())
        return false
    end
    file:write(text)
    file:close()
    return true
end

--- Remember a bound book by content (once per path and session unless forced).
function ExternalAnnotationsDB:rememberIdentity(path, force)
    if self.identity_known[path] and not force then return end
    self.identity_known[path] = true
    local fingerprint = ExternalAnnotationsDB.fingerprint(path)
    if not fingerprint then return end
    local index = self:_identities()
    if index[fingerprint] ~= path then
        index[fingerprint] = path
        self:_saveIdentities()
    end
end

--- A bound book under a new path without data of its own: its data follows it (moved, or
--- copied when the old file still has the same content). True when it was relinked.
function ExternalAnnotationsDB:relink(path)
    if self.relink_checked[path] then return false end
    self.relink_checked[path] = true
    local fingerprint = ExternalAnnotationsDB.fingerprint(path)
    local old = fingerprint and self:_identities()[fingerprint]
    if not old or old == path then return false end
    local lfs = require("libs/libkoreader-lfs")
    local from, to = self:databasePath(old), self:databasePath(path)
    if not lfs.attributes(from, "mode") or lfs.attributes(to, "mode") then return false end
    local keep_old = ExternalAnnotationsDB.fingerprint(old) == fingerprint
    for _i, suffix in ipairs({ "", "-wal", "-shm" }) do
        if lfs.attributes(from .. suffix, "mode") then
            local done = keep_old and self.copy_file(from .. suffix, to .. suffix)
                or (not keep_old and self.move_file(from .. suffix, to .. suffix))
            if not done then
                logger.warn("moved book: its data could not follow it")
                return false
            end
        end
    end
    local db = self:open(path, false)
    if db then
        local stmt
        local ok, err = pcall(function()
            stmt = db:prepare("UPDATE documents SET document_path=? WHERE document_path=?")
            stmt:reset():bind(path, old):step()
        end)
        close_statement(stmt)
        pcall(function() db:close() end)
        if not ok then logger.warn("moved book: document path not updated:", tostring(err)) end
    end
    if not keep_old then
        self:_identities()[fingerprint] = path
        self:_saveIdentities()
    end
    logger.info("local book found again by content; its WeRead match follows it:",
        keep_old and "copied" or "moved")
    return true
end

local function safe_basename(path)
    local name = tostring(path or ""):match("([^/]+)$") or "local-book"
    name = name:gsub("%.[^%.]+$", "")
        :gsub("[%z\1-\31/\\:*?\"<>|]", "_")
        :gsub("^%s+", ""):gsub("%s+$", "")
    if #name > 96 then
        local cut = 96
        while cut > 1 do
            local byte = name:byte(cut + 1)
            if not byte or byte < 0x80 or byte >= 0xC0 then break end
            cut = cut - 1
        end
        name = name:sub(1, cut)
    end
    if name == "" then name = "local-book" end
    return name
end

function ExternalAnnotationsDB:databasePath(document_path)
    document_path = tostring(document_path or "")
    if document_path == "" then return nil end
    local suffix = Crypto.sha256_hex(document_path):sub(1, 16)
    return self.data_dir .. "/" .. safe_basename(document_path)
        .. "-" .. suffix .. ".db"
end

function ExternalAnnotationsDB:open(document_path, create)
    local lfs = require("libs/libkoreader-lfs")
    local path = self:databasePath(document_path)
    if not path then return nil, "document path is required" end
    if not create and not lfs.attributes(path, "mode") then return nil end
    if not lfs.attributes(self.data_dir, "mode") then
        local created, mkdir_err = lfs.mkdir(self.data_dir)
        if not created and not lfs.attributes(self.data_dir, "mode") then
            return nil, tostring(mkdir_err or "database directory creation failed")
        end
    end
    local SQ3 = getSQ3()
    if not SQ3 then
        return nil, "lua-ljsqlite3 is unavailable"
    end
    local ok, db = pcall(SQ3.open, path)
    if not ok or not db then
        return nil, tostring(db or "database open failed")
    end
    local schema_ok, schema_err = pcall(function()
        if self.busy_timeout_ms then db:set_busy_timeout(self.busy_timeout_ms) end
        db:exec("PRAGMA journal_mode=WAL")
        db:exec("PRAGMA synchronous=NORMAL")
        db:exec([[
            CREATE TABLE IF NOT EXISTS documents (
                document_path TEXT PRIMARY KEY,
                payload       TEXT NOT NULL,
                updated_at    INTEGER NOT NULL
            ) WITHOUT ROWID
        ]])
        db:exec([[
            CREATE TABLE IF NOT EXISTS sync_state (
                id      INTEGER PRIMARY KEY CHECK (id=1),
                payload TEXT NOT NULL
            )
        ]])
        db:exec([[
            CREATE TABLE IF NOT EXISTS sync_chapters (
                position    INTEGER PRIMARY KEY,
                chapter_uid TEXT NOT NULL UNIQUE,
                payload     TEXT NOT NULL
            )
        ]])
        db:exec([[
            CREATE TABLE IF NOT EXISTS sync_review_batches (
                chapter_uid TEXT NOT NULL,
                batch_index INTEGER NOT NULL,
                payload     TEXT NOT NULL,
                PRIMARY KEY (chapter_uid, batch_index)
            ) WITHOUT ROWID
        ]])
    end)
    if not schema_ok then
        pcall(function() db:close() end)
        return nil, tostring(schema_err)
    end
    return db
end

function ExternalAnnotationsDB:getDocument(path)
    path = tostring(path or "")
    if path == "" then return nil end
    local value = self:_readDocument(path)
    if value == nil and self:relink(path) then value = self:_readDocument(path) end
    if type(value) == "table" and value.binding then self:rememberIdentity(path) end
    return value
end

function ExternalAnnotationsDB:_readDocument(path)
    local db, open_err = self:open(path, false)
    if not db then
        if open_err then
            logger.warn("external annotation database read skipped:", open_err)
        end
        return nil
    end
    local stmt
    local value
    local ok, err = pcall(function()
        stmt = db:prepare("SELECT payload FROM documents WHERE document_path=?")
        local row = stmt:reset():bind(path):step()
        value = row and decode(row[1]) or nil
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    if not ok then
        logger.warn("external annotation database read failed:", err)
        return nil
    end
    return value
end

function ExternalAnnotationsDB:saveDocument(path, value)
    path = tostring(path or "")
    if path == "" or type(value) ~= "table" then
        return false, "document path and value are required"
    end
    local payload, encode_err = encode(value)
    if not payload then return false, tostring(encode_err) end
    local db, open_err = self:open(path, true)
    if not db then return false, open_err end
    local stmt
    local ok, err = pcall(function()
        stmt = db:prepare([[
            INSERT INTO documents (document_path, payload, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(document_path) DO UPDATE SET
                payload=excluded.payload,
                updated_at=excluded.updated_at
        ]])
        stmt:reset():bind(path, payload, os.time()):step()
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    if not ok then
        logger.warn("external annotation database write failed:", err)
        return false, tostring(err)
    end
    if value.binding then self:rememberIdentity(path, true) end
    return true
end

function ExternalAnnotationsDB:clearDocument(path)
    local lfs = require("libs/libkoreader-lfs")
    path = tostring(path or "")
    if path == "" then return false, "document path is required" end
    local db_path = self:databasePath(path)
    for _, target in ipairs({ db_path, db_path .. "-wal", db_path .. "-shm" }) do
        local removed, remove_err = self.remove_file(target)
        if not removed and lfs.attributes(target, "mode") then
            logger.warn("external annotation database delete failed:", remove_err)
            return false, tostring(remove_err)
        end
    end
    -- Its data is gone: a copy or a move of the file has nothing to follow any more.
    local index, changed = self:_identities(), false
    for fingerprint, bound in pairs(index) do
        if bound == path then index[fingerprint], changed = nil, true end
    end
    if changed then self:_saveIdentities() end
    self.identity_known[path] = nil
    return true
end

function ExternalAnnotationsDB:getSyncCheckpoint(path)
    path = tostring(path or "")
    if path == "" then return nil end
    local db, open_err = self:open(path, false)
    if not db then
        if open_err then logger.warn("annotation checkpoint read skipped:", open_err) end
        return nil
    end
    local state_stmt, chapter_stmt, batch_stmt
    local state
    local ok, err = pcall(function()
        state_stmt = db:prepare("SELECT payload FROM sync_state WHERE id=1")
        local row = state_stmt:reset():step()
        state = row and decode(row[1]) or nil
        if type(state) ~= "table" then return end
        state.chapters = {}
        local chapters_by_uid = {}
        chapter_stmt = db:prepare([[
            SELECT position, chapter_uid, payload
            FROM sync_chapters ORDER BY position
        ]])
        row = chapter_stmt:reset():step()
        while row do
            local chapter = decode(row[3])
            if type(chapter) == "table" then
                chapter.position = tonumber(row[1]) or chapter.position
                chapter.chapter_uid = tostring(row[2])
                chapter.review_batches = {}
                state.chapters[#state.chapters + 1] = chapter
                chapters_by_uid[chapter.chapter_uid] = chapter
            end
            row = chapter_stmt:step()
        end
        batch_stmt = db:prepare([[
            SELECT chapter_uid, batch_index, payload
            FROM sync_review_batches ORDER BY chapter_uid, batch_index
        ]])
        row = batch_stmt:reset():step()
        while row do
            local chapter = chapters_by_uid[tostring(row[1])]
            local batch = decode(row[3])
            if chapter and type(batch) == "table" then
                chapter.review_batches[#chapter.review_batches + 1] = {
                    batch_index = tonumber(row[2]),
                    reviews = type(batch.reviews) == "table" and batch.reviews or {},
                }
            end
            row = batch_stmt:step()
        end
    end)
    close_statement(state_stmt)
    close_statement(chapter_stmt)
    close_statement(batch_stmt)
    pcall(function() db:close() end)
    if not ok then
        logger.warn("annotation checkpoint read failed:", err)
        return nil
    end
    return state
end

function ExternalAnnotationsDB:replaceSyncCheckpoint(path, state)
    path = tostring(path or "")
    if path == "" or type(state) ~= "table" then
        return false, "document path and checkpoint state are required"
    end
    local checkpoint = {}
    for key, value in pairs(state) do
        if key ~= "chapters" then checkpoint[key] = value end
    end
    local payload, encode_err = encode(checkpoint)
    if not payload then return false, tostring(encode_err) end
    local db, open_err = self:open(path, true)
    if not db then return false, open_err end
    local transaction_open = false
    local stmt
    local ok, err = pcall(function()
        db:exec("BEGIN")
        transaction_open = true
        db:exec("DELETE FROM sync_review_batches")
        db:exec("DELETE FROM sync_chapters")
        db:exec("DELETE FROM sync_state")
        stmt = db:prepare("INSERT INTO sync_state (id, payload) VALUES (1, ?)")
        stmt:reset():bind(payload):step()
        close_statement(stmt)
        stmt = nil
        db:exec("COMMIT")
        transaction_open = false
    end)
    close_statement(stmt)
    if not ok and transaction_open then pcall(function() db:exec("ROLLBACK") end) end
    pcall(function() db:close() end)
    return ok, ok and nil or tostring(err)
end

function ExternalAnnotationsDB:saveSyncChapter(path, position, chapter_uid, value)
    path = tostring(path or "")
    chapter_uid = tostring(chapter_uid or "")
    position = tonumber(position)
    if path == "" or not position or chapter_uid == "" or type(value) ~= "table" then
        return false, "valid checkpoint chapter fields are required"
    end
    local payload, encode_err = encode(value)
    if not payload then return false, tostring(encode_err) end
    local db, open_err = self:open(path, true)
    if not db then return false, open_err end
    local stmt
    local ok, err = pcall(function()
        stmt = db:prepare([[
            INSERT INTO sync_chapters (position, chapter_uid, payload)
            VALUES (?, ?, ?)
            ON CONFLICT(position) DO UPDATE SET
                chapter_uid=excluded.chapter_uid,
                payload=excluded.payload
        ]])
        stmt:reset():bind(position, chapter_uid, payload):step()
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    return ok, ok and nil or tostring(err)
end

function ExternalAnnotationsDB:saveSyncReviewBatch(path, chapter_uid, batch_index, reviews)
    path = tostring(path or "")
    chapter_uid = tostring(chapter_uid or "")
    batch_index = tonumber(batch_index)
    if path == "" or chapter_uid == "" or not batch_index
        or type(reviews) ~= "table" then
        return false, "valid checkpoint review batch fields are required"
    end
    local payload, encode_err = encode({ reviews = reviews })
    if not payload then return false, tostring(encode_err) end
    local db, open_err = self:open(path, true)
    if not db then return false, open_err end
    local stmt
    local ok, err = pcall(function()
        stmt = db:prepare([[
            INSERT INTO sync_review_batches (chapter_uid, batch_index, payload)
            VALUES (?, ?, ?)
            ON CONFLICT(chapter_uid, batch_index) DO UPDATE SET
                payload=excluded.payload
        ]])
        stmt:reset():bind(chapter_uid, batch_index, payload):step()
    end)
    close_statement(stmt)
    pcall(function() db:close() end)
    return ok, ok and nil or tostring(err)
end

function ExternalAnnotationsDB:finishSyncChapter(path, position, chapter_uid, value)
    path = tostring(path or "")
    chapter_uid = tostring(chapter_uid or "")
    position = tonumber(position)
    if path == "" or not position or chapter_uid == "" or type(value) ~= "table" then
        return false, "valid completed checkpoint chapter fields are required"
    end
    local payload, encode_err = encode(value)
    if not payload then return false, tostring(encode_err) end
    local db, open_err = self:open(path, true)
    if not db then return false, open_err end
    local transaction_open = false
    local chapter_stmt, batch_stmt
    local ok, err = pcall(function()
        db:exec("BEGIN")
        transaction_open = true
        chapter_stmt = db:prepare([[
            INSERT INTO sync_chapters (position, chapter_uid, payload)
            VALUES (?, ?, ?)
            ON CONFLICT(position) DO UPDATE SET
                chapter_uid=excluded.chapter_uid,
                payload=excluded.payload
        ]])
        chapter_stmt:reset():bind(position, chapter_uid, payload):step()
        close_statement(chapter_stmt)
        chapter_stmt = nil
        batch_stmt = db:prepare(
            "DELETE FROM sync_review_batches WHERE chapter_uid=?")
        batch_stmt:reset():bind(chapter_uid):step()
        close_statement(batch_stmt)
        batch_stmt = nil
        db:exec("COMMIT")
        transaction_open = false
    end)
    close_statement(chapter_stmt)
    close_statement(batch_stmt)
    if not ok and transaction_open then pcall(function() db:exec("ROLLBACK") end) end
    pcall(function() db:close() end)
    return ok, ok and nil or tostring(err)
end

function ExternalAnnotationsDB:clearSyncCheckpoint(path)
    path = tostring(path or "")
    if path == "" then return false, "document path is required" end
    local db, open_err = self:open(path, false)
    if not db then return open_err == nil, open_err end
    local transaction_open = false
    local ok, err = pcall(function()
        db:exec("BEGIN")
        transaction_open = true
        db:exec("DELETE FROM sync_review_batches")
        db:exec("DELETE FROM sync_chapters")
        db:exec("DELETE FROM sync_state")
        db:exec("COMMIT")
        transaction_open = false
    end)
    if not ok and transaction_open then pcall(function() db:exec("ROLLBACK") end) end
    pcall(function() db:close() end)
    return ok, ok and nil or tostring(err)
end

local function delete_legacy_setting(settings)
    if type(settings.delete) == "function" then
        settings:delete(ExternalAnnotationsDB.LEGACY_SETTINGS_KEY)
    elseif settings.store and type(settings.store.delSetting) == "function" then
        settings.store:delSetting(ExternalAnnotationsDB.LEGACY_SETTINGS_KEY)
    else
        settings:set(ExternalAnnotationsDB.LEGACY_SETTINGS_KEY, nil)
    end
    settings:flush()
end

-- Copy the development prototype's settings payload into SQLite. The settings
-- key is deleted only after every document has been written successfully, so a
-- failed migration remains safely retryable on the next plugin start.
function ExternalAnnotationsDB:migrateLegacySettings()
    local legacy = self.settings:get(self.LEGACY_SETTINGS_KEY, nil)
    if legacy == nil then return true, false, 0 end
    local documents = type(legacy) == "table" and legacy.documents or nil
    local migrated = 0
    for path, value in pairs(type(documents) == "table" and documents or {}) do
        local ok, err = self:saveDocument(path, value)
        if not ok then
            logger.err("external annotation settings migration failed:", err)
            return false, err, migrated
        end
        if type(self:getDocument(path)) ~= "table" then
            local verify_err = "migrated document could not be read back"
            logger.err("external annotation settings migration failed:", verify_err)
            return false, verify_err, migrated
        end
        migrated = migrated + 1
    end
    local ok, err = pcall(delete_legacy_setting, self.settings)
    if not ok then
        logger.err("external annotation legacy setting cleanup failed:", err)
        return false, tostring(err), migrated
    end
    logger.info("external annotation settings migrated:",
        "documents=", tostring(migrated), "directory=", self.data_dir)
    return true, true, migrated
end

return ExternalAnnotationsDB
