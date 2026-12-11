-- The library database keeps what WeRead says about a book, to browse it offline: the shelf's and
-- the book page's fields and WeRead's reading context (the chapter it was read in). It never keeps
-- this device's state of the book — its downloaded files, where it was left here, what waits to be
-- synced, Web Reader sessions — which the book's record holds. Whole records were kept here, and
-- opening a book from the App filled what its record lacked from that copy: a book whose downloads
-- were cleared got its deleted 章节版 files and its old positions back, and a field the record had
-- dropped since (a pending upload that went up) came back too (found testing 1.2.1-beta.1).
package.path = "./?.lua;./?/init.lua;" .. package.path
local helper = require("spec.helpers.annotation_test_store")
package.preload["lua-ljsqlite3/init"] = function()
    return { open = function(path) return helper.connect(path) end }
end

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local LibraryDB = require("airead.lib.library_db")
local json = require("json")

local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
local account = { user_vid = "10001" }
local books = {}
local settings = {
    data_dir = dir,
    get = function(_self, key, default)
        if key == "books" then return books end
        if key == "account" then return account end
        return default
    end,
    set = function(_self, key, value) if key == "books" then books = value end end,
    flush = function() end,
}
local db = LibraryDB:new(settings)

-- What WeRead says about the book and its reading context.
local INFO = { "book_id", "bookId", "title", "author", "intro", "cover", "format", "type", "totalChapter",
    "finishReading", "categoryName", "detail_updated_at", "chapter_uid", "chapter_idx", "chapter_offset",
    "progress", "summary" }
-- This device's state of the book.
local LOCAL = { "cache_dir", "cached_file", "cached_full_book", "cached_chapters", "cached_ranges",
    "annotation_documents", "last_local_position", "local_changed_at", "pending_upload_position",
    "pending_upload_reason", "agreed_position", "last_uploaded_position", "exact_page", "chapters", "psvts",
    "psvts_at", "pclts", "token", "read_session_id", "read_context_updated_at", "localPercent", "localReadTime",
    "updated_at", "_library_account_key", "finish_reading", "finish_changed_at" }

local R2 = dir .. "/长篇【章节版】(2).epub"
local function full_record()
    return {
        book_id = "900201", bookId = "900201", title = "长篇", author = "作者", intro = "简介", cover = "c.jpg",
        format = "epub", type = 0, totalChapter = 120, finishReading = 0, categoryName = "小说",
        detail_updated_at = 123, chapter_uid = 1045, chapter_idx = 45, chapter_offset = 1269, progress = 37,
        summary = "第45章的第14段",
        cache_dir = dir, cached_file = dir .. "/1.epub", cached_full_book = dir .. "/full.epub",
        cached_chapters = { ["1045"] = R2 },
        cached_ranges = { { name = "range-2", path = R2, uids = { "1045" } } },
        annotation_documents = { [R2] = { chapters = { "1045" }, clean = true } },
        last_local_position = { chapter_uid = 1045, chapter_offset = 1269 }, local_changed_at = 8,
        pending_upload_position = { chapter_uid = 1045, chapter_offset = 1269 }, pending_upload_reason = "close",
        agreed_position = { chapter_uid = 1045 }, last_uploaded_position = { chapter_uid = 1045 },
        exact_page = { path = R2, xpointer = "/body/DocFragment[16]/body/p[14]/text().22" },
        chapters = { { chapterUid = 1045, title = "旧目录" } },
        psvts = "p", psvts_at = 5, pclts = "q", token = "t", read_session_id = "s", read_context_updated_at = 9,
        localPercent = 37, localReadTime = 100, updated_at = 7, _library_account_key = "a",
        finish_reading = true, finish_changed_at = 6,
    }
end

local function only_info(kept, what)
    expect(type(kept) == "table", what .. ": a copy is kept")
    for _i, key in ipairs(INFO) do expect(kept[key] ~= nil, what .. " keeps " .. key) end
    for _i, key in ipairs(LOCAL) do expect(kept[key] == nil, what .. " does not keep " .. key) end
end

-- Written from a whole record: WeRead's information about the book and its reading context only.
expect(db:putBook(full_record()), "written")
only_info(db:getBook("900201"), "a book written now")

-- A row an older version wrote holds the whole record: read back, the same information only.
local raw = helper.connect(db:databasePath())
local stmt = raw:prepare("UPDATE books SET detail_payload=? WHERE book_id=?")
stmt:reset():bind(json.encode(full_record()), "900201"):step()
stmt:close()
raw:close()
only_info(db:getBook("900201"), "a row written by an older version")

-- Opened again from the App after its downloads were cleared (the record deleted): the book's
-- information and WeRead's reading context come back, its deleted files and old positions don't.
package.preload["airead.lib.book_reviews"] = function() return { format_date = function() return "" end } end
for _i, name in ipairs({ "airead.ui.book_reviews_view", "ui/widget/buttondialog", "ui/widget/confirmbox",
    "ui/widget/infomessage", "ui/widget/inputdialog", "ui/widget/progressbardialog", "ui/widget/textviewer" }) do
    package.preload[name] = function() return {} end
end
package.preload["ui/uimanager"] = function() return { scheduleIn = function(_self, _delay, fn) fn() end } end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring, file_exists = function() return false end }
end
package.preload["airead.lib.content"] = function() return {} end
local Library = require("airead.ui.library")
local host = setmetatable({ settings = settings, library_db = db }, { __index = Library })

local catalog = { { chapterUid = 1045, title = "第45章" }, { chapterUid = 1046, title = "第46章（新）" } }
expect(db:putChapters("900201", catalog), "the catalog")
books = {}
local shelf_book = { bookId = "900201", title = "长篇", cover = "c.jpg", localReadTime = 100 }
local record = host:prepareBookRecord(shelf_book)
expect(record.intro == "简介" and record.categoryName == "小说", "the book page's information comes back")
expect(record.chapter_uid == 1045 and record.chapter_idx == 45 and record.progress == 37,
    "WeRead's reading context comes back (the chapter to open)")
for _i, key in ipairs({ "cached_chapters", "cached_ranges", "annotation_documents", "cached_file",
    "cached_full_book", "last_local_position", "pending_upload_position", "agreed_position", "exact_page",
    "psvts", "pclts", "token", "read_context_updated_at" }) do
    expect(record[key] == nil, "a cleared book does not get back " .. key)
end
expect(#record.chapters == 2 and record.chapters[2].title == "第46章（新）",
    "the catalog comes from the catalog table, not from an old copy")
only_info(db:getBook("900201"), "the copy written by the open")

-- A record that moved on keeps what it has; what it dropped stays dropped (the position waiting
-- to be uploaded went up), however the copy here was written.
local first_account = db:accountKey()
books = { ["900201"] = full_record() }
books["900201"]._library_account_key = first_account
books["900201"].pending_upload_position, books["900201"].pending_upload_reason = nil, nil
raw = helper.connect(db:databasePath())
stmt = raw:prepare("UPDATE books SET detail_payload=? WHERE book_id=?")
stmt:reset():bind(json.encode(full_record()), "900201"):step()
stmt:close()
raw:close()
record = host:prepareBookRecord({ bookId = "900201", title = "长篇" })
expect(record.pending_upload_position == nil and record.pending_upload_reason == nil,
    "an upload that went up does not wait again")
expect(record.last_local_position and record.last_local_position.chapter_offset == 1269
    and record.cached_ranges and record.cached_ranges[1].path == R2, "the record keeps its own state")

-- Another account logs in: the record keeps this device's downloads — its 章节版 files and what
-- they hold — and drops what belonged to the other account.
books = { ["900201"] = full_record() }
books["900201"]._library_account_key = first_account
account = { user_vid = "20002" }
record = host:prepareBookRecord({ bookId = "900201", title = "长篇" })
expect(record.cached_chapters and record.cached_chapters["1045"] == R2, "downloaded chapters kept")
expect(record.cached_ranges and record.cached_ranges[1].path == R2, "the 章节版 files kept")
expect(record.annotation_documents and record.annotation_documents[R2], "what each file holds kept")
expect(record.agreed_position == nil and record.pending_upload_position == nil and record.last_local_position == nil,
    "the other account's progress state dropped")

os.execute("rm -rf '" .. dir .. "'")
print(("library_db_book_details_spec: %d checks"):format(checks))
