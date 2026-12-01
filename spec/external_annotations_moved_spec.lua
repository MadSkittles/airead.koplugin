-- A local book that is moved or renamed keeps its WeRead match and downloaded thoughts
-- (airead.lib.external_annotations_db). Its data lives in a database named after the file's
-- path; bound books are also remembered by content (size and the first and last 8 KB, as 觅阅
-- does), so when one turns up under a new path without data, its database moves over, or is
-- copied when the old file is still there. A different book later put at the old path does not
-- inherit the moved book's match.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Real files for the books (their content is the fingerprint); databases in memory, keyed by
-- the database file path, moved and copied through the injected file operations.
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "/books/sub' '" .. dir .. "/data/external-annotations'"))
local function write(path, content)
    local file = assert(io.open(path, "wb"))
    file:write(content)
    file:close()
end
local function exists(path)
    local file = io.open(path, "rb")
    if file then file:close() return true end
    return false
end

local databases = {}
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path, what)
            if databases[path] then return what == "mode" and "file" or { mode = "file" } end
            if path:sub(-6) == "/books" or path:sub(-4) == "/sub" or path:sub(-5) == "/data"
                or path:sub(-21) == "/external-annotations" then
                return what == "mode" and "directory" or { mode = "directory" }
            end
            if exists(path) then return what == "mode" and "file" or { mode = "file" } end
            return nil
        end,
        mkdir = function() return true end,
    }
end
package.preload["json"] = function()
    -- A deterministic codec: Lua table constructors.
    local function encode(value)
        if type(value) == "table" then
            local keys, out = {}, {}
            for key in pairs(value) do keys[#keys + 1] = key end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            for _i, key in ipairs(keys) do out[#out + 1] = "[" .. encode(key) .. "]=" .. encode(value[key]) end
            return "{" .. table.concat(out, ",") .. "}"
        elseif type(value) == "string" then
            return string.format("%q", value)
        end
        return tostring(value)
    end
    return { encode = encode, decode = function(text) return assert(loadstring("return " .. text))() end }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["lua-ljsqlite3/init"] = function()
    return { open = function(path)
        databases[path] = databases[path] or { documents = {} }
        local data = databases[path]
        local db = { exec = function() end, close = function() end, set_busy_timeout = function() end }
        function db.prepare(_db, sql)
            local stmt = { args = {} }
            function stmt.reset(current) current.args = {} return current end
            function stmt.bind(current, ...) current.args = { ... } return current end
            function stmt.step(current)
                local a = current.args
                if sql:find("SELECT payload FROM documents", 1, true) then
                    local row = data.documents[a[1]]
                    return row and { row } or nil
                elseif sql:find("INSERT INTO documents", 1, true) then
                    data.documents[a[1]] = a[2]
                elseif sql:find("UPDATE documents SET document_path", 1, true) then
                    data.documents[a[1]], data.documents[a[2]] = data.documents[a[2]], nil
                end
            end
            function stmt.close() end
            return stmt
        end
        return db
    end }
end

local DB = require("airead.lib.external_annotations_db")
local store = DB:new({ data_dir = dir .. "/data" }, {
    remove_file = function(path) databases[path] = nil return true end,
    move_file = function(from, to) databases[to], databases[from] = databases[from], nil return true end,
    copy_file = function(from, to)
        local copy = { documents = {} }
        for key, value in pairs(databases[from].documents) do copy.documents[key] = value end
        databases[to] = copy
        return true
    end,
})

local content = string.rep("第一章 风起。", 3000) -- larger than both fingerprint chunks together
local original = dir .. "/books/山谷来信.epub"
write(original, content)
local binding = { book_id = "900001", title = "山谷来信", automatic = false }
expect(store:saveDocument(original, { binding = binding, thoughts = { "t1" } }), "saved")
expect(store:getDocument(original).binding.book_id == "900001", "found at its own path")

-- Moved (renamed into a folder): found again, its data moved over, nothing left at the old name.
local moved = dir .. "/books/sub/山谷来信（精校）.epub"
assert(os.rename(original, moved))
local fresh = DB:new({ data_dir = dir .. "/data" }, { remove_file = store.remove_file,
    move_file = store.move_file, copy_file = store.copy_file })
local entry = fresh:getDocument(moved)
expect(entry and entry.binding.book_id == "900001" and entry.thoughts[1] == "t1", "the match came along")
expect(databases[fresh:databasePath(original)] == nil, "no data left under the old name")
expect(fresh:getDocument(original) == nil, "the old path has nothing")

-- A different book put where the moved one was: no match is made up for it.
write(original, string.rep("另一本书。", 4000))
expect(fresh:getDocument(original) == nil, "another book at the old path has no match")

-- Copied (the original still there): both have the match.
local copy = dir .. "/books/copy.epub"
write(copy, content)
local again = DB:new({ data_dir = dir .. "/data" }, { remove_file = store.remove_file,
    move_file = store.move_file, copy_file = store.copy_file })
expect(again:getDocument(copy).binding.book_id == "900001", "a copy gets the match")
expect(again:getDocument(moved).binding.book_id == "900001", "and the original keeps it")

-- A book never bound: nothing found, nothing created.
local stranger = dir .. "/books/stranger.epub"
write(stranger, "陌生的书")
local before = 0
for _key in pairs(databases) do before = before + 1 end
expect(again:getDocument(stranger) == nil, "no match for an unbound book")
local after = 0
for _key in pairs(databases) do after = after + 1 end
expect(after == before, "no database made for it")

-- Its data cleared (cache cleanup, unbinding): a later copy has nothing to follow.
expect(again:clearDocument(moved) and again:clearDocument(copy), "cleared")
local later = dir .. "/books/later.epub"
write(later, content)
expect(again:getDocument(later) == nil, "nothing follows a cleared book")

-- Fingerprints: the same content gives the same one; other content another.
expect(DB.fingerprint(moved) == DB.fingerprint(copy), "same content, same fingerprint")
expect(DB.fingerprint(moved) ~= DB.fingerprint(original), "other content, other fingerprint")
expect(DB.fingerprint(dir .. "/books/none.epub") == nil, "no file, no fingerprint")

os.execute("rm -rf '" .. dir .. "'")
print(("external_annotations_moved_spec: %d checks"):format(checks))
