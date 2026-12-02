-- Settings:patch_book changes some fields of one book's record. Settings:get/set("books") decode
-- and encode every record (a long book's chapter lists make one 100 KB), and progress sync saved
-- that way twice when a book closed, on KOReader's thread. Reading-state fields (where the book
-- was left, what waits to be uploaded) touch only that book's reading_state.json; other fields
-- that book's files; a book without a record is added through the collection.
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

local real_execute = os.execute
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
package.preload["datastorage"] = function()
    return { getFullDataDir = function() return "/data" end, getSettingsDir = function() return "/settings" end }
end
package.preload["luasettings"] = function() return {} end

local real_open = io.open
local reads, writes = {}, {}
io.open = function(path, mode) -- luacheck: ignore 122
    if mode == "rb" then reads[#reads + 1] = path end
    if mode == "wb" then writes[#writes + 1] = path end
    return real_open(path, mode)
end
local function names(paths)
    local list = {}
    for _i, path in ipairs(paths) do list[#list + 1] = path:match("[^/]+/[^/]+$") end
    return table.concat(list, ", ")
end

local Settings = require("airead.lib.settings")

local root = os.tmpname() .. "-airead-patch"
os.remove(root)
local values, flushes = {}, 0
local store = {
    readSetting = function(_self, key, default)
        if values[key] == nil then return default end
        return values[key]
    end,
    saveSetting = function(_self, key, value) values[key] = value end,
    flush = function() flushes = flushes + 1 end,
}
local settings = setmetatable({ store = store, cache_dir = root }, Settings)

-- Two books, one with a large record (a long book's chapter lists).
local chapters = {}
for index = 1, 200 do chapters[index] = { chapterUid = index, title = "第" .. index .. "章" } end
settings:set("books", {
    long = { book_id = "long", title = "长篇", annotation_documents = { ["/long/range.epub"] = { chapters = chapters } },
        progress = 10 },
    short = { book_id = "short", title = "短篇", progress = 50 },
})
settings:flush()
flushes, reads, writes = 0, {}, {}

-- Where the book was left and what waits: only its reading state is read and written.
local position = { book_id = "long", chapter_uid = 7, percent = 12 }
settings:patch_book("long", { last_local_position = position, pending_upload_position = position,
    pending_upload_reason = "document_close" })
expect(#writes == 1 and writes[1]:find("long/reading_state.json", 1, true), "one file written: " .. names(writes))
expect(#reads == 1 and reads[1]:find("long/reading_state.json", 1, true), "one file read: " .. names(reads))
expect(flushes == 0, "the settings file is left alone (nothing in it changed)")
local long = settings:get_book("long")
expect(long.pending_upload_position.percent == 12 and long.pending_upload_reason == "document_close", "patched")
expect(long.progress == 10 and #long.annotation_documents["/long/range.epub"].chapters == 200, "the rest kept")
expect(settings:get_book("short").progress == 50, "the other book untouched")

-- false removes a field.
settings:patch_book("long", { pending_upload_position = false, pending_upload_reason = false })
long = settings:get_book("long")
expect(long.pending_upload_position == nil and long.pending_upload_reason == nil, "removed")
expect(long.last_local_position.percent == 12, "the other reading fields stay")

-- A field kept with the book's details: that book's files, no other book's.
reads, writes = {}, {}
settings:patch_book("long", { pending_upload_failures = 2 })
for _i, path in ipairs(reads) do expect(not path:find("/short/", 1, true), "the other book is not read: " .. path) end
for _i, path in ipairs(writes) do expect(not path:find("/short/", 1, true), "nor written: " .. path) end
expect(settings:get_book("long").pending_upload_failures == 2, "patched")
expect(flushes == 0, "same folder: the settings file is left alone")

-- A book without a record is added (to the collection, which the settings file lists).
settings:patch_book("new", { last_local_position = { book_id = "new", percent = 1 } })
expect(settings:get_book("new").last_local_position.percent == 1, "added")
expect(settings:get("books").long.progress == 10, "the others stay")
expect(flushes == 1, "listed in the settings file")

io.open = real_open -- luacheck: ignore 122
real_execute("rm -rf " .. string.format("%q", root))
print(("settings_patch_book_spec: %d checks"):format(checks))
