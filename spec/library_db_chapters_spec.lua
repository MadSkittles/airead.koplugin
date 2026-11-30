-- The chapter catalog in SQLite is rewritten only when it changed. ensureChaptersLoaded keeps the
-- database healed from memory or catalog.json and runs at book open, on every toolbar refresh and
-- on every reading-time tick: rewriting a 1000-chapter catalog each time (a delete, 1000 JSON
-- encodes and inserts, a commit) was pure waste on an e-reader.
package.path = "./?.lua;./?/init.lua;" .. package.path
local helper = require("spec.helpers.annotation_test_store")
local rewrites = 0
package.preload["lua-ljsqlite3/init"] = function()
    return {
        open = function(path)
            local db = helper.connect(path)
            local prepare = db.prepare
            db.prepare = function(connection, query)
                if query:find("DELETE FROM chapters", 1, true) then rewrites = rewrites + 1 end
                return prepare(connection, query)
            end
            return db
        end,
    }
end
local LibraryDB = require("airead.lib.library_db")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local user = os.tmpname()
os.remove(user)
local settings = { data_dir = "/tmp", get = function() return { user_vid = user } end }
local db = LibraryDB:new(settings)
local path = db:databasePath()

local chapters = {}
for n = 1, 50 do chapters[n] = { chapterUid = n, title = "第" .. n .. "章" } end

expect(db:putChapters("900001", chapters) and rewrites == 1, "written the first time")
expect(#db:getChapters("900001") == 50, "readable")
expect(db:putChapters("900001", chapters) and rewrites == 1, "the same catalog is not written again")

-- Another plugin instance in the same session knows it too (one per FileManager and ReaderUI).
local again = LibraryDB:new(settings)
expect(again:putChapters("900001", chapters) and rewrites == 1, "known across instances")

-- A changed catalog is written: a new chapter, or a renamed one.
chapters[51] = { chapterUid = 51, title = "第51章" }
expect(db:putChapters("900001", chapters) and rewrites == 2 and #db:getChapters("900001") == 51, "a new chapter")
chapters[3] = { chapterUid = 3, title = "改过的标题" }
expect(db:putChapters("900001", chapters) and rewrites == 3 and db:getChapters("900001")[3].title == "改过的标题",
    "a renamed chapter")
expect(db:putChapters("900002", chapters) and rewrites == 4, "another book is its own catalog")

for _i, file in ipairs({ path }) do
    os.remove(file); os.remove(file .. "-wal"); os.remove(file .. "-shm")
end
helper.cleanup()
print(("library_db_chapters_spec: %d checks"):format(checks))
