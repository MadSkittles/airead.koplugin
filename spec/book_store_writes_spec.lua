-- Saving the books (Settings:set("books") saves every record) costs nothing for a record that did
-- not change: no folder made with a forked shell (os.execute("mkdir -p") forks the 100+ MB
-- KOReader process), no file rewritten. A changed part is written; a deleted file is written back.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Deterministic JSON for the spec (sorted keys).
local function encode(value)
    if type(value) == "table" then
        local keys, out = {}, {}
        for key in pairs(value) do keys[#keys + 1] = key end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _i, key in ipairs(keys) do out[#out + 1] = "[" .. encode(key) .. "]=" .. encode(value[key]) end
        return "{" .. table.concat(out, ",") .. "}"
    elseif type(value) == "string" then return string.format("%q", value)
    else return tostring(value) end
end
package.preload["json"] = function()
    return { encode = encode, decode = function(text) return assert(loadstring("return " .. text))() end }
end

-- KOReader's lfs, backed by the real file system (the spec's own shell calls are not counted).
local real_execute = os.execute
-- KOReader's LuaJIT answers the exit status; one built with Lua 5.2 compatibility (Ubuntu's,
-- used by CI) answers true / nil.
local function succeeded(command)
    local result = real_execute(command)
    return result == 0 or result == true
end
local function is_dir(path) return succeeded("test -d " .. string.format("%q", path)) end
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path, field)
            if is_dir(path) then return field == "mode" and "directory" or { mode = "directory" } end
            local file = io.open(path, "rb")
            if not file then return nil end
            local size = file:seek("end")
            file:close()
            if field == "mode" then return "file" end
            if field == "size" then return size end
            return { mode = "file", size = size }
        end,
        mkdir = function(path) return succeeded("mkdir " .. string.format("%q", path)) end,
    }
end
local forks = 0
os.execute = function(...) forks = forks + 1 return real_execute(...) end -- luacheck: ignore 122
local real_open, writes = io.open, {}
io.open = function(path, mode) -- luacheck: ignore 122
    if mode == "wb" then writes[#writes + 1] = path end
    return real_open(path, mode)
end

local Crypto = require("airead.lib.crypto")
local Fs = require("airead.lib.fs")
local BookStore = require("airead.lib.book_store")

-- FNV-1a fingerprints: the reference values, chained over pieces.
expect(Crypto.fnv1a32("") == -2128831035, "offset basis")
expect(require("bit").tohex(Crypto.fnv1a32("a")) == "e40c292c", "FNV-1a of 'a'")
expect(Crypto.fnv1a32("bc", Crypto.fnv1a32("a")) == Crypto.fnv1a32("abc"), "chained")

local root = os.tmpname() .. "-airead-store"
os.remove(root)
expect(Fs.make_dir(root .. "/a/b") and is_dir(root .. "/a/b") and forks == 0, "folders made without a shell")
expect(Fs.size(root .. "/missing") == nil, "no size for a missing file")

local settings = { cache_dir = root }
local book = { book_id = "42", title = "书", progress = 10, mp_articles = { { title = "文" } } }
local ok, index = BookStore.save(settings, "42", book)
expect(ok and forks == 0, "saved without a forked shell")
expect(#writes == 3, "three files the first time: " .. #writes)

writes = {}
expect(BookStore.save(settings, "42", book) and #writes == 0, "an unchanged record writes nothing")

book.progress = 20
writes = {}
expect(BookStore.save(settings, "42", book) and #writes == 1 and writes[1]:find("reading_state.json", 1, true),
    "only the changed part: " .. table.concat(writes, ", "))
expect(BookStore.load(settings, "42", index).progress == 20, "and it reads back")

-- A file deleted behind our back (cache cleanup) is written again.
os.remove(index.cache_dir .. "/metadata.json")
writes = {}
expect(BookStore.save(settings, "42", book) and #writes == 1 and writes[1]:find("metadata.json", 1, true),
    "a missing file is written back")

-- What was read counts as on disk: saving it back unchanged writes nothing.
local loaded = BookStore.load(settings, "42", index)
writes = {}
expect(BookStore.save(settings, "42", loaded) and #writes == 0, "a loaded record saved back unchanged")

os.execute = real_execute -- luacheck: ignore 122
io.open = real_open -- luacheck: ignore 122
real_execute("rm -rf " .. string.format("%q", root))
print(("book_store_writes_spec: %d checks"):format(checks))
