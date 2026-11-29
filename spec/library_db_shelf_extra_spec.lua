package.path = "./?.lua;./?/init.lua;" .. package.path
local helper = require("spec.helpers.annotation_test_store")
package.preload["lua-ljsqlite3/init"] = function() return { open = helper.connect } end
local LibraryDB = require("airead.lib.library_db")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local user = os.tmpname()
os.remove(user)
local account = { user_vid = user }
local settings = { data_dir = "/tmp", get = function() return account end }
local db = LibraryDB:new(settings)
local path = db:databasePath()

expect(db:getShelfExtra("mp") == nil, "unknown extra must be nil")
expect(db:cacheShelfExtra("mp", { book = { bookId = "x" } }), "caching mp failed")
expect(db:cacheShelfExtra("albums", { { albumInfoExtra = { secret = 1 } } }), "caching albums failed")
expect(db:cacheShelf({ { bookId = "1" } }, { { archiveId = 5, name = "G", bookIds = { "1" } } }))

db = LibraryDB:new(settings)
expect(db:getShelfExtra("mp").book.bookId == "x", "mp did not survive reopening")
expect(db:getShelfExtra("albums")[1].albumInfoExtra.secret == 1, "albums did not survive reopening")
expect(db:cacheShelfExtra("mp", {}), "overwriting mp failed")
expect(next(db:getShelfExtra("mp")) == nil, "overwrite did not replace the payload")

expect(db:cacheShelfExtra("archives", { "not groups" }), "extra named like a core key failed")
expect(db:getShelfArchives()[1].archiveId == 5, "extra clobbered the shelf groups")
expect(db:getShelfExtra("archives")[1] == "not groups", "extra namespace mixed with core keys")
expect(not db:cacheShelfExtra("", {}) and not db:cacheShelfExtra(nil, {}), "invalid names accepted")

account = { user_vid = user .. "-other" }
local other_path = db:databasePath()
expect(db:getShelfExtra("mp") == nil, "extras leaked into another account")

for _, file in ipairs({ path, other_path }) do
    os.remove(file); os.remove(file .. "-wal"); os.remove(file .. "-shm")
end
helper.cleanup()
print(("library_db_shelf_extra_spec: %d checks"):format(checks))
