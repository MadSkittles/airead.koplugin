-- Leaving a book uploads its position (ProgressSync:on_close_document). The upload goes to a
-- child process (upload_position_async, airead.lib.read_report) and the close returns at once:
-- run on KOReader's thread it held the way back to the App for its requests. The answer comes
-- later, possibly to the file manager's plugin instance, whose pending flush must not send the
-- same position again while it is on its way.
-- Run from the repo root with:
--   lua spec/progress_upload_async_spec.lua
package.path = "./?.lua;" .. package.path
local ProgressSync = require("airead.lib.progress_sync")

local checks, failures = 0, 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then
        failures = failures + 1
        print("FAIL " .. tostring(message))
    end
end

local function position(book_id, uid, offset, percent)
    return { book_id = book_id, chapter_uid = uid, chapter_idx = uid / 11, chapter_offset = offset,
        percent = percent, summary = "", captured_at = 1000 }
end

-- values: the settings both plugin instances read and write (they share one store).
local function instance(values, options)
    options = options or {}
    local calls = { sent_here = 0, handed_over = {}, scheduled = {} }
    local upload_async = function(book_id, sent, elapsed, on_done, upload_options)
        calls.handed_over[#calls.handed_over + 1] = { book_id = book_id, position = sent,
            elapsed = elapsed, on_done = on_done, options = upload_options }
        if not options.child then return end
        -- The child: the check first (it may answer instead), then the server's answer.
        local check = upload_options and upload_options.check
        local answer = check and check()
        if answer then
            return on_done(false, { accepted = false, skipped = answer.skipped, error = answer.error })
        end
        local result = table.remove((options.results or {})[book_id] or {}, 1) or "ok"
        if result == "busy" then return on_done(false, { error = "read_report_busy", error_kind = "busy" }) end
        if result == "fail" then return on_done(false, { error = "server said no", error_kind = "server" }) end
        return on_done(true, { accepted = true })
    end
    if options.no_async then upload_async = nil end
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
                if options.remotes then return options.remotes[book_id] end
                return options.remote
            end,
        },
        scheduler = {
            scheduleIn = function(_self, delay, callback)
                calls.scheduled[#calls.scheduled + 1] = { delay = delay, callback = callback }
            end,
        },
        get_document = function() return nil end,
        detect_book = function() return options.open_book end,
        get_book = function(book_id) return values.books[tostring(book_id)] end,
        get_chapters = function() return {} end,
        get_file_context = function() return nil, nil, true end,
        run_online = function(_kind, callback) callback() return true end,
        upload_position = function()
            calls.sent_here = calls.sent_here + 1
            return true, { accepted = true }
        end,
        upload_position_async = upload_async,
        goto_fraction = function() return true end,
        open_chapter = function() return true end,
        is_online = function() return true end,
        now = function() return 5000 end,
        pending_store = {},
    }
    return sync, calls
end

local function run_scheduled(calls)
    while #calls.scheduled > 0 do table.remove(calls.scheduled, 1).callback() end
end

local function closing_reader(values)
    local sync, calls = instance(values)
    sync.verified = true
    sync.current_book_id = "book"
    sync.local_position = position("book", 22, 150, 25)
    sync.dirty = true
    return sync, calls
end

-- The close returns at once; the position waits until the answer. The upload is handed over
-- once the screen after the book (the App, the file browser) has been painted: started before,
-- its process took the CPU from getting there (a Kindle has one core). Two ticks: KOReader
-- paints between the tick that shows that screen and the next one.
local values = { sync = { upload_on_close = true }, books = { book = { book_id = "book", title = "Book" } } }
local reader, reader_calls = closing_reader(values)
reader:on_close_document()
expect(#reader_calls.handed_over == 0, "nothing started while the book closes")
expect(values.books.book.pending_upload_position ~= nil, "the position waits for the answer")
expect(#reader_calls.scheduled == 1 and reader_calls.scheduled[1].delay == 0, "the next tick")
table.remove(reader_calls.scheduled, 1).callback()
expect(#reader_calls.handed_over == 0, "not in the tick that shows the next screen")
expect(#reader_calls.scheduled == 1 and reader_calls.scheduled[1].delay == 0, "the tick after its paint")

-- Meanwhile the file manager's instance flushes what waits (1.5 s after the App opens): the
-- position on its way is not sent again, before or after it is handed over.
local manager, manager_calls = instance(values)
local summary
manager:flush_pending(function(result) summary = result end)
expect(manager_calls.sent_here == 0 and #manager_calls.handed_over == 0, "the waiting upload is not sent twice")
expect(summary and summary.kept == 1 and summary.sent == 0, "it is counted as waiting")

table.remove(reader_calls.scheduled, 1).callback()
expect(#reader_calls.handed_over == 1, "the upload went to the child process")
expect(reader_calls.sent_here == 0, "nothing was sent from KOReader's thread")
local upload = reader_calls.handed_over[1]
expect(upload and upload.book_id == "book" and upload.elapsed == 0, "the book's position, no reading time")
manager:flush_pending(function(result) summary = result end)
expect(manager_calls.sent_here == 0 and #manager_calls.handed_over == 0, "the running upload is not sent twice")
expect(summary and summary.kept == 1 and summary.sent == 0, "still counted as waiting")

-- The answer: accepted. The position is in the cloud and no longer waits.
upload.on_done(true, { accepted = true })
local stored = values.books.book
expect(stored.pending_upload_position == nil, "no longer waiting")
expect(stored.last_uploaded_position and stored.last_uploaded_position.percent == 25, "recorded as uploaded")
expect(reader.uploading == false, "the reader's instance can upload again")
manager:flush_pending(function(result) summary = result end)
expect(summary.kept == 0 and manager_calls.sent_here == 0, "nothing left to flush")

-- Refused: the position keeps waiting, and a later flush may send it.
values = { sync = { upload_on_close = true }, books = { book = { book_id = "book", title = "Book" } } }
reader, reader_calls = closing_reader(values)
reader:on_close_document()
run_scheduled(reader_calls)
reader_calls.handed_over[1].on_done(false, { error = "server said no", error_kind = "server" })
expect(values.books.book.pending_upload_position ~= nil, "a refused position keeps waiting")
expect(values.books.book.last_sync_error == "server said no", "the reason is kept")
expect(reader.uploading == false, "not uploading any more")
manager, manager_calls = instance(values, { remote = { bookId = "book", chapterUid = 11, chapterIdx = 1,
    chapterOffset = 0, progress = 1, updateTime = 900 } })
summary = nil
manager:flush_pending(function(result) summary = result end)
expect(#manager_calls.handed_over == 1 and manager_calls.sent_here == 0,
    "the flush hands it over once nothing is on its way")
manager_calls.handed_over[1].on_done(true, { accepted = true })
expect(summary and summary.sent == 1 and values.books.book.pending_upload_position == nil, "and it is sent")

-- Busy (a periodic report is running): handed over again a little later.
values = { sync = { upload_on_close = true }, books = { book = { book_id = "book", title = "Book" } } }
reader, reader_calls = closing_reader(values)
reader:on_close_document()
run_scheduled(reader_calls)
reader_calls.handed_over[1].on_done(false, { error = "read_report_busy", error_kind = "busy" })
expect(#reader_calls.handed_over == 1 and #reader_calls.scheduled == 1, "tried again later")
run_scheduled(reader_calls)
expect(#reader_calls.handed_over == 2, "handed over again")
reader_calls.handed_over[2].on_done(true, { accepted = true })
expect(values.books.book.pending_upload_position == nil, "accepted the second time")

-- The pending flush (1.5 s after the App opens, and when Wi-Fi is back) checks the cloud and
-- sends in the child as well, one book after the other. a: the cloud is older, sent; b: the
-- cloud was written after it (another device), dropped; c: already there, cleared; d: refused,
-- kept with one failure.
local function remote(book_id, uid, offset, percent, update_time)
    return { bookId = book_id, chapterUid = uid, chapterIdx = uid / 11, chapterOffset = offset,
        progress = percent, updateTime = update_time }
end
values = { sync = { upload_on_close = true }, books = {
    a = { book_id = "a", pending_upload_position = position("a", 22, 150, 30) },
    b = { book_id = "b", pending_upload_position = position("b", 22, 150, 30) },
    c = { book_id = "c", pending_upload_position = position("c", 33, 40, 60) },
    d = { book_id = "d", pending_upload_position = position("d", 11, 5, 2) },
} }
local flusher, flusher_calls = instance(values, { child = true, remotes = {
    a = remote("a", 11, 10, 5, 900),
    b = remote("b", 33, 500, 90, 2000),
    c = remote("c", 33, 40, 60, 1200),
    d = remote("d", 11, 0, 0, 900),
}, results = { d = { "fail" } } })
flusher.get_chapters = function()
    return { { chapterUid = 11, chapterIdx = 1, wordCount = 100 }, { chapterUid = 22, chapterIdx = 2, wordCount = 300 },
        { chapterUid = 33, chapterIdx = 3, wordCount = 600 } }
end
summary = nil
flusher:flush_pending(function(result) summary = result end)
expect(flusher_calls.sent_here == 0, "nothing sent from KOReader's thread")
expect(#flusher_calls.handed_over == 4, "each book handed over: " .. #flusher_calls.handed_over)
for _i, call in ipairs(flusher_calls.handed_over) do
    expect(call.options and call.options.check, "with the cloud check, for the child: " .. call.book_id)
end
expect(summary and summary.sent == 1 and summary.dropped == 2 and summary.kept == 1,
    ("sent=%s dropped=%s kept=%s"):format(summary and summary.sent, summary and summary.dropped,
        summary and summary.kept))
stored = values.books
expect(stored.a.pending_upload_position == nil and stored.a.last_uploaded_position ~= nil, "a sent and cleared")
expect(stored.b.pending_upload_position == nil and stored.b.last_uploaded_position == nil, "b dropped, not sent")
expect(stored.c.pending_upload_position == nil, "c already in the cloud")
expect(stored.d.pending_upload_position ~= nil and stored.d.pending_upload_failures == 1, "d kept, one failure")
expect(flusher.flushing == false, "the flush is over")

-- In the child the chapters are read without writing anything (get_chapters stores them in the
-- library database, a write that could make one of KOReader's own fail meanwhile).
values = { sync = { upload_on_close = true }, books = {
    a = { book_id = "a", pending_upload_position = position("a", 22, 150, 30) },
} }
flusher, flusher_calls = instance(values, { child = true, remotes = { a = remote("a", 11, 10, 5, 900) } })
local chapter_reads = { get = 0, read = 0 }
flusher.get_chapters = function() chapter_reads.get = chapter_reads.get + 1 return {} end
flusher.read_chapters = function()
    chapter_reads.read = chapter_reads.read + 1
    return { { chapterUid = 11, chapterIdx = 1, wordCount = 100 }, { chapterUid = 22, chapterIdx = 2, wordCount = 300 } }
end
flusher:flush_pending(function(result) summary = result end)
expect(chapter_reads.read == 1 and chapter_reads.get == 0, "read-only chapters in the child")
expect(summary.sent == 1 and #flusher_calls.handed_over == 1, "and sent")

-- Busy (a report is running): the flush stops; what is left waits for the next one.
values = { sync = { upload_on_close = true }, books = {
    a = { book_id = "a", pending_upload_position = position("a", 22, 150, 30) },
    b = { book_id = "b", pending_upload_position = position("b", 22, 150, 30) },
} }
flusher, flusher_calls = instance(values, { child = true, remotes = { a = remote("a", 11, 10, 5, 900),
    b = remote("b", 11, 10, 5, 900) }, results = { a = { "busy" } } })
flusher:flush_pending(function(result) summary = result end)
expect(#flusher_calls.handed_over == 1 and summary.kept == 2 and summary.sent == 0, "stopped at the busy one")
expect(values.books.a.pending_upload_failures == nil, "busy is no failure")

-- Without the asynchronous upload (no child processes) it is sent from here, as before.
values = { sync = { upload_on_close = true }, books = { book = { book_id = "book", title = "Book" } } }
local plain, plain_calls = instance(values, { no_async = true })
plain.verified, plain.current_book_id = true, "book"
plain.local_position, plain.dirty = position("book", 22, 150, 25), true
plain:on_close_document()
run_scheduled(plain_calls)
expect(plain_calls.sent_here == 1 and values.books.book.pending_upload_position == nil, "sent from here")

print(string.format("progress_upload_async_spec: %d checks, %d failure(s)", checks, failures))
os.exit(failures == 0 and 0 or 1)
