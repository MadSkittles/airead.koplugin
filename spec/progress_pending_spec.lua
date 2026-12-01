-- Progress that could not be uploaded: only the newest position per book is kept and sent
-- again automatically, unless the cloud was written after it (reading on another device wins,
-- silently). No retry/drop decisions for the reader.
package.path = "./?.lua;" .. package.path
local ProgressSync = require("airead.lib.progress_sync")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local chapters = {
    { chapterUid = 11, chapterIdx = 1, wordCount = 100 },
    { chapterUid = 22, chapterIdx = 2, wordCount = 300 },
    { chapterUid = 33, chapterIdx = 3, wordCount = 600 },
}

local function position(book_id, uid, offset, percent, captured_at)
    return { book_id = book_id, chapter_uid = uid, chapter_idx = uid / 11, chapter_offset = offset,
        percent = percent, summary = "", captured_at = captured_at }
end

local function remote(book_id, uid, offset, percent, update_time)
    return { bookId = book_id, chapterUid = uid, chapterIdx = uid / 11, chapterOffset = offset,
        progress = percent, updateTime = update_time }
end

local function fixture(options)
    options = options or {}
    local values = { sync = { pull_on_open = true, upload_on_close = true },
        books = options.books or {} }
    local remotes = options.remotes or {}
    local uploads, choices = {}, {}
    local results = options.results or {}
    local online = options.online ~= false
    local sync = ProgressSync:new{
        settings = {
            get = function(_self, key, default) return values[key] or default end,
            set = function(_self, key, value) values[key] = value end,
            flush = function() end,
            is_api_configured = function() return false end,
            is_cookie_configured = function() return true end,
        },
        client = {
            get_web_progress = function(_self, book_id)
                local value = remotes[book_id]
                if value == "error" then error("network down") end
                return value
            end,
        },
        scheduler = { scheduleIn = function(_self, _delay, callback) callback() end },
        get_document = function() return options.document end,
        detect_book = function() return options.open_book end,
        get_book = function(book_id) return values.books[tostring(book_id)] end,
        get_chapters = function() return chapters end,
        get_file_context = function() return nil, nil, true end,
        run_online = function(_kind, callback) callback() return true end,
        upload_position = function(book_id, sent, elapsed)
            uploads[#uploads + 1] = { book_id = book_id, position = sent, elapsed = elapsed }
            local result = table.remove(results[book_id] or {}, 1) or "ok"
            if result == "busy" then return false, { error = "busy", error_kind = "busy" } end
            if result == "fail" then return false, { error = "server said no" } end
            return true, { accepted = true }
        end,
        goto_fraction = function() return true end,
        open_chapter = function() return true end,
        on_choice = function(context) choices[#choices + 1] = context end,
        is_online = function() return online end,
        now = function() return options.now or 5000 end,
        capture_anchor = options.capture_anchor,
        pending_store = {},
    }
    return { sync = sync, values = values, uploads = uploads, choices = choices, remotes = remotes,
        set_online = function(value) online = value end }
end

-- Four books whose last upload failed (captured at 1000), one without anything pending.
local function books()
    return {
        a = { book_id = "a", title = "A", pending_upload_position = position("a", 22, 150, 30, 1000) },
        b = { book_id = "b", title = "B", pending_upload_position = position("b", 22, 150, 30, 1000) },
        c = { book_id = "c", title = "C", pending_upload_position = position("c", 33, 40, 60, 1000) },
        d = { book_id = "d", title = "D", pending_upload_position = position("d", 11, 5, 2, 1000) },
        e = { book_id = "e", title = "E" },
    }
end

-- Counting what waits, for 同步阅读数据.
local f = fixture({ books = books() })
expect(f.sync:pending_count() == 4, "four books wait: " .. f.sync:pending_count())

-- Offline: nothing is sent, nothing is lost.
f.set_online(false)
local summary
f.sync:flush_pending(function(result) summary = result end)
expect(#f.uploads == 0 and f.sync:pending_count() == 4 and summary.kept == 4, "offline keeps everything")

-- Online: a = cloud older and elsewhere -> sent; b = cloud written after it (another device)
-- -> dropped quietly; c = cloud already there -> cleared; d = the server refuses -> kept.
f = fixture({
    books = books(),
    remotes = {
        a = remote("a", 11, 10, 5, 900),
        b = remote("b", 33, 500, 90, 2000),
        c = remote("c", 33, 40, 60, 1200),
        d = remote("d", 11, 0, 0, 900),
    },
    results = { d = { "fail", "fail", "fail", "fail", "fail" } },
})
f.sync:flush_pending(function(result) summary = result end)
local sent = {}
for _i, upload in ipairs(f.uploads) do sent[#sent + 1] = upload.book_id end
table.sort(sent)
expect(table.concat(sent, ",") == "a,d", "uploads: " .. table.concat(sent, ","))
expect(f.uploads[1].elapsed == 0, "a resend carries no reading time")
expect(summary.sent == 1 and summary.dropped == 2 and summary.kept == 1,
    ("summary sent=%s dropped=%s kept=%s"):format(summary.sent, summary.dropped, summary.kept))
local stored = f.values.books
expect(stored.a.pending_upload_position == nil and stored.a.last_uploaded_position ~= nil, "a sent and cleared")
expect(stored.b.pending_upload_position == nil and stored.b.last_uploaded_position == nil, "b dropped, not sent")
expect(stored.c.pending_upload_position == nil, "c already in the cloud")
expect(stored.d.pending_upload_position ~= nil and stored.d.pending_upload_failures == 1, "d kept, one failure")
expect(f.sync:pending_count() == 1, "one left")

-- A book the server keeps refusing is given up after five tries (only logged).
for _i = 1, 4 do
    f.remotes.d = remote("d", 11, 0, 0, 900)
    f.sync:flush_pending()
end
expect(stored.d.pending_upload_position == nil and stored.d.pending_upload_failures == nil
    and stored.d.last_uploaded_position == nil, "given up after five failures, never sent")

-- Busy (a report is running): stop and try again later, without counting a failure.
f = fixture({ books = { a = books().a }, remotes = { a = remote("a", 11, 10, 5, 900) },
    results = { a = { "busy" } } })
f.sync:flush_pending(function(result) summary = result end)
expect(f.values.books.a.pending_upload_position ~= nil and f.values.books.a.pending_upload_failures == nil
    and summary.kept == 1, "busy keeps the position")

-- The cloud cannot be read: kept, counted as a failure.
f = fixture({ books = { a = books().a }, remotes = { a = "error" } })
f.sync:flush_pending()
expect(#f.uploads == 0 and f.values.books.a.pending_upload_failures == 1, "unreadable cloud: kept, counted")

-- The open book is left to its reading session.
f = fixture({ books = books(), open_book = "a",
    remotes = { b = remote("b", 11, 0, 0, 900), c = remote("c", 11, 0, 0, 900), d = remote("d", 11, 0, 0, 900) } })
f.sync:flush_pending()
for _i, upload in ipairs(f.uploads) do expect(upload.book_id ~= "a", "the open book is not touched") end
expect(f.values.books.a.pending_upload_position ~= nil, "the open book keeps its pending position")

-- Opening a book whose last upload failed: when the cloud has not been written since, the local
-- position is the newest one, so it is sent without asking.
local document = { file = "/cache/a.epub", page = 30, getCurrentPage = function(self) return self.page end,
    getPageCount = function() return 100 end }
local open_books = { a = { book_id = "a", title = "A", cached_file = document.file,
    cached_chapters = { ["11"] = document.file, ["22"] = document.file, ["33"] = document.file },
    pending_upload_position = position("a", 22, 150, 30, 1000) } }
f = fixture({ books = open_books, open_book = "a", document = document,
    remotes = { a = remote("a", 11, 10, 5, 900) } })
f.sync:on_reader_ready()
expect(#f.choices == 0, "no question about our own unsent progress")
expect(#f.uploads == 1 and f.uploads[1].book_id == "a", "the local position is sent")
expect(f.values.books.a.pending_upload_position == nil, "and no longer waits")

-- The cloud was written after the failed upload (another device): the old pending position is
-- dropped and the usual rules decide (never agreed on: the cloud position, with an undo).
open_books.a.pending_upload_position = position("a", 22, 150, 30, 1000)
f = fixture({ books = open_books, open_book = "a", document = document,
    remotes = { a = remote("a", 33, 500, 90, 2000) } })
f.sync:on_reader_ready()
expect(f.values.books.a.pending_upload_position == nil, "a newer cloud write replaces the pending position")
expect(#f.choices == 0 and #f.uploads == 0, "nothing asked, nothing sent")
expect(f.values.books.a.agreed_position and f.values.books.a.agreed_position.chapter_uid == 33,
    "the cloud position is followed")
-- Positions another account left waiting are never sent with this login (airead.lib.account_data;
-- a login with another account drops them, this guards the time in between).
f = fixture({ books = books(), remotes = { a = remote("a", 11, 10, 5, 900), d = remote("d", 11, 0, 0, 900) } })
f.values.data_owner_vid, f.values.account = "A", { user_vid = "B" }
f.sync:flush_pending(function(result) summary = result end)
expect(#f.uploads == 0 and summary.sent == 0 and f.sync:pending_count() == 4, "another account's positions not sent")
open_books.a.pending_upload_position = position("a", 22, 150, 30, 1000)
f = fixture({ books = open_books, open_book = "a", document = document,
    remotes = { a = remote("a", 11, 10, 5, 900) } })
f.values.data_owner_vid, f.values.account = "A", { user_vid = "B" }
f.sync:on_reader_ready()
expect(#f.uploads == 0, "nor on opening the book")
open_books.a.pending_upload_position = nil

-- Closing a book keeps where it was left, for the progress shown on the shelf.
f = fixture({ books = open_books, open_book = "a", document = document,
    remotes = { a = remote("a", 11, 10, 5, 900) } })
open_books.a.pending_upload_position = nil
f.sync:on_reader_ready()
f.values.books.a.last_local_position = nil
f.sync:on_close_document()
expect(type(f.values.books.a.last_local_position) == "table"
    and f.values.books.a.last_local_position.percent ~= nil, "the position at closing is kept")

print(("progress_pending_spec: %d checks"):format(checks))
