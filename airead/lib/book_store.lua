local ok_json, json = pcall(require, "json")
if not ok_json then
    ok_json, json = pcall(require, "rapidjson")
end
local Crypto = require("airead.lib.crypto")
local Fs = require("airead.lib.fs")

local BookStore = {}

local reading_fields = {
    agreed_position = true,
    local_changed_at = true,
    app_id = true,
    chapter_idx = true,
    chapter_offset = true,
    chapter_uid = true,
    exact_page = true,
    last_local_position = true,
    last_pull_at = true,
    last_remote_position = true,
    last_sync_error = true,
    last_upload_at = true,
    last_uploaded_position = true,
    pclts = true,
    pending_upload_position = true,
    pending_upload_reason = true,
    progress = true,
    psvts = true,
    read_context_updated_at = true,
    read_session_entered_at = true,
    read_session_id = true,
    reader_url = true,
    summary = true,
    token = true,
    verified_at = true,
    verified_source = true,
}

local article_fields = {
    mp_articles = true,
    mp_articles_time = true,
}

local function basename_safe(value)
    value = tostring(value or ""):gsub("[^%w%._-]", "_")
    return value ~= "" and value or "airead"
end

local function dirname(path)
    if type(path) == "string" then
        return path:match("^(.*)/[^/]+$")
    end
end

local function resolved_dir(settings, book_id, book)
    if type(book) == "table" and type(book.cache_dir) == "string" and book.cache_dir ~= "" then
        return book.cache_dir
    end
    local dir = type(book) == "table"
        and dirname(book.cached_full_book or book.cached_file) or nil
    if not dir and type(book) == "table" and type(book.cached_chapters) == "table" then
        for _uid, path in pairs(book.cached_chapters) do
            dir = dirname(path)
            if dir then break end
        end
    end
    return dir or (settings.cache_dir .. "/" .. basename_safe(book_id))
end

local function encode(value)
    if not ok_json then
        error("JSON module is not available")
    end
    if json.encode then
        return json.encode(value)
    end
    return json:encode(value)
end

local function decode(value)
    if not ok_json then
        error("JSON module is not available")
    end
    if json.decode then
        return json.decode(value)
    end
    return json:decode(value)
end

-- What this process knows is in each record file (path -> length and FNV-1a of the content).
-- Settings:set("books") saves every record, so without it each save rewrote every book's files.
local on_disk = {}

local function fingerprint(content)
    return #content .. ":" .. Crypto.fnv1a32(content)
end

local function read_json(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local content = file:read("*a")
    file:close()
    on_disk[path] = fingerprint(content)
    local ok, value = pcall(decode, content)
    return ok and type(value) == "table" and value or nil
end

local function write_json(path, value, dir)
    local ok, content = pcall(encode, value)
    if not ok then return false, content end
    -- Unchanged and still there (cache cleanup may have removed it): nothing to write.
    local known = fingerprint(content)
    if on_disk[path] == known and Fs.size(path) == #content then return true end
    if dir and not Fs.make_dir(dir) then return false, "cannot create " .. dir end
    local tmp_path = path .. ".tmp"
    local file, err = io.open(tmp_path, "wb")
    if not file then return false, err end
    local write_ok, write_err = file:write(content)
    file:close()
    if not write_ok then
        os.remove(tmp_path)
        return false, write_err
    end
    local rename_ok, rename_err = os.rename(tmp_path, path)
    if not rename_ok then
        os.remove(tmp_path)
        on_disk[path] = nil
        return false, rename_err
    end
    on_disk[path] = known
    return true
end

local function remove_file(path)
    os.remove(path)
    on_disk[path] = nil
end

local function merge(target, source)
    for key, value in pairs(source or {}) do
        target[key] = value
    end
end

local function has_values(value)
    return next(value) ~= nil
end

--- The folder a book's downloaded files are kept in.
function BookStore.cache_dir(settings, book_id, book)
    return resolved_dir(settings, book_id, book)
end

function BookStore.load(settings, book_id, index)
    local book = {}
    merge(book, index)
    local dir = resolved_dir(settings, book_id, index)
    merge(book, read_json(dir .. "/metadata.json"))
    merge(book, read_json(dir .. "/reading_state.json"))
    merge(book, read_json(dir .. "/articles.json"))
    book.book_id = book.book_id or book.bookId or tostring(book_id)
    book.cache_dir = dir
    return book
end

function BookStore.save(settings, book_id, book)
    book = type(book) == "table" and book or {}
    local dir = resolved_dir(settings, book_id, book)

    local metadata = { book_id = book.book_id or book.bookId or tostring(book_id) }
    local reading_state = {}
    local articles = {}
    for key, value in pairs(book) do
        if article_fields[key] then
            articles[key] = value
        elseif reading_fields[key] then
            reading_state[key] = value
        elseif key ~= "chapters" and key ~= "cache_dir" and key ~= "bookId" then
            metadata[key] = value
        end
    end

    -- Each part is written only when it changed (the folder is made then, without a shell).
    local ok, err = write_json(dir .. "/metadata.json", metadata, dir)
    if not ok then return false, err end
    if has_values(reading_state) then
        ok, err = write_json(dir .. "/reading_state.json", reading_state, dir)
        if not ok then return false, err end
    else
        remove_file(dir .. "/reading_state.json")
    end
    if has_values(articles) then
        ok, err = write_json(dir .. "/articles.json", articles, dir)
        if not ok then return false, err end
    else
        remove_file(dir .. "/articles.json")
    end
    return true, { cache_dir = dir }
end

--- Whether every field of `patch` is kept in a book's reading_state.json.
function BookStore.reading_only(patch)
    for key in pairs(patch) do
        if not reading_fields[key] then return false end
    end
    return true
end

--- Change reading-state fields of one book, reading and writing its reading_state.json only: the
--- rest of a record can be large (a long book's chapter lists). patch: field → value, false
--- removes the field; every field must be a reading field (BookStore.reading_only).
function BookStore.patch_reading_state(settings, book_id, index, patch)
    local dir = resolved_dir(settings, book_id, index)
    local path = dir .. "/reading_state.json"
    local state = read_json(path) or {}
    for key, value in pairs(patch) do
        if not reading_fields[key] then return false, "not a reading field: " .. tostring(key) end
        if value == false then state[key] = nil else state[key] = value end
    end
    if has_values(state) then return write_json(path, state, dir) end
    remove_file(path)
    return true
end

function BookStore.is_minimal_index(books)
    for _book_id, record in pairs(books or {}) do
        if type(record) ~= "table" then return false end
        for key in pairs(record) do
            if key ~= "cache_dir" then return false end
        end
    end
    return true
end

return BookStore
