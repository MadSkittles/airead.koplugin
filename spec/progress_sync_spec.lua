-- Unit tests for airead/lib/progress_sync.lua.
-- Run from the repo root with:
--   lua spec/progress_sync_spec.lua

package.path = "./?.lua;" .. package.path
local ProgressSync = require("airead.lib.progress_sync")
local ReopenNote = require("airead.lib.reopen_note")

local failures, checks = 0, 0
local current_test

local function eq(got, want, label)
    checks = checks + 1
    if got ~= want then
        failures = failures + 1
        print(string.format("FAIL [%s] %s: got %s, want %s",
            current_test, label, tostring(got), tostring(want)))
    end
end

local function test(name, fn)
    current_test = name
    fn()
end

-- Mirrors PULL_RETRY_DELAY_SECONDS in airead/lib/progress_sync.lua.
local PULL_RETRY_DELAY_SECONDS = 15

local chapters = {
    { chapterUid = 11, chapterIdx = 1, wordCount = 100 },
    { chapterUid = 22, chapterIdx = 2, wordCount = 300 },
    { chapterUid = 33, chapterIdx = 3, wordCount = 600 },
}

local function fixture(remote, options)
    options = options or {}
    local document = {
        file = "/cache/book/full.epub",
        page = 25,
        getCurrentPage = function(self) return self.page end,
        getPageCount = function() return 100 end,
    }
    local book = {
        book_id = "book",
        title = "Book",
        summary = "Book",
        cached_file = document.file,
        cached_chapters = {
            ["11"] = document.file,
            ["22"] = document.file,
            ["33"] = document.file,
        },
        annotation_documents = {
            [document.file] = { chapters = {
                { chapterUid = 11 }, { chapterUid = 22 }, { chapterUid = 33 },
            } },
        },
    }
    for key, value in pairs(options.book or {}) do book[key] = value end
    local values = {
        sync = {
            pull_on_open = true,
            upload_on_close = true,
        },
        books = { book = book },
    }
    local settings = {
        get = function(_self, key, default)
            return values[key] or default
        end,
        set = function(_self, key, value)
            values[key] = value
        end,
        flush = function() end,
        is_api_configured = function() return true end,
        is_cookie_configured = function() return true end,
    }
    local queue = {}
    local scheduler = {
        scheduleIn = function(_self, delay, callback)
            queue[#queue + 1] = { delay = delay, callback = callback }
        end,
    }
    local choices = {}
    local uploads = {}
    local jumps = {}
    local opened = {}
    local notifications = {}
    local client = {
        get_progress = function()
            return { book = remote }
        end,
        get_web_progress = function()
            return remote
        end,
    }
    local sync = ProgressSync:new{
        settings = settings,
        client = client,
        scheduler = scheduler,
        get_document = function() return document end,
        detect_book = function() return "book" end,
        get_book = function() return book end,
        get_chapters = options.get_chapters or function() return chapters end,
        refresh_catalog = options.refresh_catalog,
        get_file_context = function()
            return nil, nil, true
        end,
        run_online = options.run_online or function(_kind, callback)
            callback()
            return true
        end,
        upload_position = function(_book_id, position, elapsed)
            uploads[#uploads + 1] = position
            eq(elapsed, 0, "progress upload has zero reading time")
            return true, { accepted = true }
        end,
        goto_fraction = function(fraction)
            jumps[#jumps + 1] = fraction
            document.page = math.floor(fraction * 100 + 0.5)
            return true
        end,
        open_chapter = function() return true end,
        open_file = function(path) opened[#opened + 1] = path end,
        on_choice = function(context)
            choices[#choices + 1] = context
        end,
        notify = function(code, data)
            notifications[#notifications + 1] = { code = code, data = data }
        end,
        is_online = options.is_online,
        now = options.now,
        capture_anchor = options.capture_anchor,
        get_chapter_source = options.sources and function(_book, uid)
            return options.sources[tostring(uid)]
        end,
        goto_position = options.goto_position,
        pending_store = options.pending_store or {},
    }
    local function step()
        local entry = table.remove(queue, 1)
        if not entry then return false end
        entry.callback()
        return true
    end
    local function drain()
        local count = 0
        while #queue > 0 do
            count = count + 1
            assert(count < 20, "scheduler did not quiesce")
            step()
        end
    end
    return {
        sync = sync,
        document = document,
        book = book,
        values = values,
        choices = choices,
        uploads = uploads,
        jumps = jumps,
        opened = opened,
        notifications = notifications,
        queue = queue,
        step = step,
        drain = drain,
    }
end

test("page turns reuse word counts and document changes rebuild them", function()
    local word_reads = 0
    local function chapter(uid, words)
        return setmetatable({ chapterUid = uid }, { __index = function(_, key)
            if key == "wordCount" then
                word_reads = word_reads + 1
                return words
            end
        end })
    end
    local catalog = {}
    for index = 1, 5000 do catalog[index] = chapter(index, 10) end
    local f = fixture(nil, { get_chapters = function() return catalog end })
    f.values.sync.pull_on_open = false
    f.sync:on_reader_ready()
    f.drain()
    eq(word_reads, 5000, "opening builds one word-count catalog")
    for page = 26, 80 do
        f.document.page = page
        f.sync:on_page_update()
    end
    eq(word_reads, 5000, "page turns do not reread chapter word counts")
    eq(f.sync.local_position.chapter_uid, 4001, "page turn chapter")
    eq(f.sync.local_position.chapter_offset, 0, "page turn offset")

    catalog = { chapter(44, 200), chapter(55, 800) }
    f.document.page = 50
    f.sync.detect_book = function() return "other" end
    local position = assert(f.sync:capture_local())
    eq(word_reads, 5002, "changed book rebuilds catalog even at the same path")
    eq(position.book_id, "other", "fresh book detection is preserved")
    eq(position.chapter_uid, 55, "new book chapter")
    eq(position.chapter_offset, 300, "new book offset")

    f.document.file = "/cache/other/chapter.epub"
    f.sync.get_file_context = function() return 1, catalog[1], false end
    position = assert(f.sync:capture_local())
    eq(word_reads, 5004, "changed file rebuilds catalog")
    eq(position.chapter_uid, 44, "single chapter file")
    eq(position.chapter_offset, 100, "single chapter offset")
    eq(position.percent, 10, "single chapter overall progress")
    f.sync:on_close_document()
    eq(f.sync.document_context, nil, "close releases the document catalog")
    f.sync:on_reader_ready()
    f.drain()
    eq(word_reads, 5006, "reopen rebuilds catalog")
end)

test("matching open progress verifies the reporting gate", function()
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    })
    f.sync:on_reader_ready()
    f.drain()
    eq(f.sync:status().verified, true, "session verified")
    eq(#f.choices, 0, "no conflict dialog")
    local position, reason, applies = f.sync:position_for_report("book")
    eq(applies, true, "provider applies")
    eq(reason, nil, "no gate reason")
    eq(position.chapter_uid, 22, "live chapter")
    eq(position.chapter_offset, 150, "live offset")
end)

test("nearby progress within two percent is treated as aligned", function()
    local f = fixture({
        bookId = "book",
        progress = 26.9,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 169,
        updateTime = 10,
    })
    f.sync:on_reader_ready()
    f.drain()
    eq(f.sync:status().verified, true, "nearby position verifies")
    eq(#f.choices, 0, "nearby position does not prompt")
end)

local function last_note(f, code)
    for index = #f.notifications, 1, -1 do
        if f.notifications[index].code == code then return f.notifications[index] end
    end
end

-- Silent sync (觅阅's rules, nothing is asked): each side is compared with the last position
-- both agreed on. Only one moved: that one wins; both moved: the later one; never agreed: the
-- cloud. A jump to the cloud offers an undo, which goes back and uploads the page left.
test("progress never agreed on goes to the cloud, with an undo", function()
    local f = fixture({
        bookId = "book",
        progress = 50,
        chapterUid = 33,
        chapterIdx = 3,
        chapterOffset = 100,
        updateTime = 10,
    })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.choices, 0, "nothing asked")
    eq(#f.jumps, 1, "went to the cloud position")
    eq(f.jumps[1], 0.5, "jump fraction")
    eq(f.sync:status().verified, true, "verified")
    eq(f.book.agreed_position and f.book.agreed_position.chapter_uid, 33, "the cloud position is agreed now")
    eq(#f.uploads, 0, "nothing uploaded")
    local note = last_note(f, "remote_applied_undo")
    eq(note ~= nil and type(note.data.undo) == "function", true, "an undo is offered")
    -- Undo: back to the page left, which then goes up.
    note.data.undo()
    f.drain()
    eq(f.jumps[#f.jumps], 0.25, "back to the page left")
    eq(#f.uploads, 1, "this device's position goes up")
    eq(f.uploads[1].chapter_offset, 150, "the position from before the jump")
    eq(f.book.agreed_position.chapter_offset, 150, "and is the agreed one")
end)

-- The App's 继续阅读 (airead.ui.library openBookForReading) opens a book to go on where this
-- device left it. KOReader opens a file at the page it saved for it, which may no longer be that
-- place: a 章节版 file joined with the chapters before it kept the old page number, and the book
-- opened at the joined file's first chapter (a user's 355 instead of 499, 2026-12-10); the check
-- then took that page for reading here and sent it up. Back there first, then the usual check.
local left_at_33 = { book_id = "book", percent = 50, chapter_uid = 33, chapter_offset = 100 }
local cloud_at_33 = { bookId = "book", progress = 50, chapterUid = 33, chapterIdx = 3, chapterOffset = 100, updateTime = 10 }

test("opened to go on where this device left the book, at another page: back there first", function()
    local f = fixture(cloud_at_33, { book = { agreed_position = left_at_33, last_local_position = left_at_33 } })
    ReopenNote.expect("book", left_at_33)
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.jumps, 1, "went back where this device left the book")
    eq(f.jumps[1], 0.5, "chapter 33's place")
    eq(#f.uploads, 0, "the page the file opened at does not go up")
    eq(f.book.last_local_position.chapter_uid, 33, "where this device left the book stays")
    eq(f.sync:status().verified, true, "the cloud agrees: verified")
    eq(last_note(f, "remote_applied_undo"), nil, "nothing to undo")
end)

test("opened otherwise (a chapter chosen, a file opened): the page shown is where the reader is", function()
    local f = fixture(cloud_at_33, { book = { agreed_position = left_at_33, last_local_position = left_at_33 } })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.jumps, 0, "stays on its page")
    eq(#f.uploads, 1, "only this device moved: its page goes up")
end)

test("the note to go on is for one open of that book", function()
    local f = fixture(cloud_at_33, { book = { agreed_position = left_at_33, last_local_position = left_at_33 } })
    ReopenNote.expect("another book", left_at_33)
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.jumps, 0, "another book's note does nothing here")
    ReopenNote.expect("book", left_at_33)
    local g = fixture(cloud_at_33, { book = { agreed_position = left_at_33, last_local_position = left_at_33 } })
    g.sync:on_reader_ready()
    g.drain()
    eq(#g.jumps, 1, "this book's note: back there")
    local h = fixture(cloud_at_33, { book = { agreed_position = left_at_33, last_local_position = left_at_33 } })
    h.sync:on_reader_ready()
    h.drain()
    eq(#h.jumps, 0, "used once")
end)

test("opened where this device left the book: nothing moves", function()
    local here = { book_id = "book", percent = 25, chapter_uid = 22, chapter_offset = 150 }
    local f = fixture({ bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 10 },
        { book = { agreed_position = here, last_local_position = here } })
    ReopenNote.expect("book", here)
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.jumps, 0, "already there")
    eq(#f.uploads, 0, "nothing goes up")
end)

test("only this device moved since they agreed: its position goes up without a word", function()
    local f = fixture({
        bookId = "book", progress = 50, chapterUid = 33, chapterIdx = 3, chapterOffset = 100, updateTime = 10,
    }, { book = { agreed_position = { percent = 50, chapter_uid = 33, chapter_offset = 100 } } })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.choices, 0, "nothing asked")
    eq(#f.jumps, 0, "stays on its page")
    eq(#f.uploads, 1, "uploaded")
    eq(f.uploads[1].chapter_offset, 150, "this device's position")
    eq(last_note(f, "upload_success"), nil, "silently")
    eq(f.sync:status().verified, true, "verified")
    eq(f.book.agreed_position.chapter_offset, 150, "agreed after the upload")
end)

test("both moved since they agreed: the later one wins", function()
    local book = { agreed_position = { percent = 10, chapter_uid = 11, chapter_offset = 10 }, local_changed_at = 200 }
    local f = fixture({
        bookId = "book", progress = 50, chapterUid = 33, chapterIdx = 3, chapterOffset = 100, updateTime = 100,
    }, { book = book })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.jumps, 0, "read here later: stays")
    eq(#f.uploads, 1, "and goes up")
    local g = fixture({
        bookId = "book", progress = 50, chapterUid = 33, chapterIdx = 3, chapterOffset = 100, updateTime = 300,
    }, { book = { agreed_position = book.agreed_position, local_changed_at = 200 } })
    g.sync:on_reader_ready()
    g.drain()
    eq(#g.jumps, 1, "read on the phone later: goes there")
    eq(#g.uploads, 0, "nothing uploaded")
end)

test("pages turned before the cloud answered: no jump in the middle of reading", function()
    local online = false
    local f = fixture({
        bookId = "book", progress = 50, chapterUid = 33, chapterIdx = 3, chapterOffset = 100, updateTime = 10,
    }, { is_online = function() return online end })
    f.sync:on_reader_ready()
    f.step()
    f.document.page = 30
    f.sync:on_page_update()
    online = true
    f.drain()
    eq(#f.jumps, 0, "the reader stays")
    eq(#f.uploads, 0, "nothing sent yet")
    f.sync:on_close_document()
    f.drain() -- handed over once the screen after the book has been painted
    eq(#f.uploads, 1, "it goes up on close")
end)

-- Woken after a long sleep, the open book is checked again as on opening: pages turned before
-- the sleep are not reading here since the check (their time counts as when this device last
-- moved). Before, they kept the reader from the phone's newer position, and the page left went
-- up over it.
test("woken after a long sleep: the phone's newer position is followed", function()
    local now = 100
    local remote = {
        bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 90,
    }
    local f = fixture(remote, { now = function() return now end })
    f.sync:on_reader_ready()
    f.drain()
    now = 200
    f.document.page = 30
    f.sync:on_page_update()
    f.sync:on_suspend()
    f.drain()
    eq(#f.uploads, 1, "the suspend uploads the page left")
    -- The phone reads on while this device sleeps.
    remote.progress, remote.chapterUid, remote.chapterIdx = 50, 33, 3
    remote.chapterOffset, remote.updateTime = 100, 1000
    now = 3800
    f.sync:on_resume()
    f.drain()
    eq(#f.jumps, 1, "goes to the phone's position")
    eq(f.jumps[1], 0.5, "jump fraction")
    f.sync:on_close_document()
    f.drain()
    eq(#f.uploads, 1, "the page left before the sleep does not go up over it")
end)

test("woken: pages turned after waking, before the cloud answered, keep the reader there", function()
    local now, online = 100, true
    local remote = {
        bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 90,
    }
    local f = fixture(remote, { now = function() return now end, is_online = function() return online end })
    f.sync:on_reader_ready()
    f.drain()
    now = 200
    f.document.page = 30
    f.sync:on_page_update()
    f.sync:on_suspend()
    f.drain()
    remote.progress, remote.chapterUid, remote.chapterIdx = 50, 33, 3
    remote.chapterOffset, remote.updateTime = 100, 1000
    online = false
    now = 3800
    f.sync:on_resume()
    now = 3810
    f.document.page = 35
    f.sync:on_page_update()
    online = true
    f.drain()
    eq(#f.jumps, 0, "reading since waking: the reader stays")
end)

-- 立即同步进度 later in the session: pages turned before the check are not "reading here".
-- Before, any page turned since the book opened kept the reader where it was: the phone's
-- newer position was never followed, and closing the book sent the older page over it.
test("pages turned, then the phone read on: 立即同步进度 follows the phone", function()
    local now = 100
    local remote = {
        bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 90,
    }
    local f = fixture(remote, { now = function() return now end })
    f.sync:on_reader_ready()
    f.drain()
    eq(f.sync:status().verified, true, "the same place on opening")
    now = 200
    f.document.page = 30
    f.sync:on_page_update()
    -- The phone reads on, after the last page turned here.
    remote.progress, remote.chapterUid, remote.chapterIdx = 50, 33, 3
    remote.chapterOffset, remote.updateTime = 100, 300
    now = 400
    f.sync:sync_now()
    f.drain()
    eq(#f.jumps, 1, "goes to the phone's position")
    eq(f.jumps[1], 0.5, "jump fraction")
    eq(last_note(f, "remote_applied_undo") ~= nil, true, "with an undo")
    f.sync:on_close_document()
    f.drain()
    eq(#f.uploads, 0, "the older page does not go up over it")
end)

-- Both moved (here: back to chapter 11, estimated positions are the same place anywhere in their
-- chapter): the later one wins, and this device's time is its last page turn in this session.
test("the phone read, then pages turned here: 立即同步进度 keeps this device and sends it", function()
    local now = 100
    local remote = {
        bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 90,
    }
    local f = fixture(remote, { now = function() return now end })
    f.sync:on_reader_ready()
    f.drain()
    remote.progress, remote.chapterUid, remote.chapterIdx = 50, 33, 3
    remote.chapterOffset, remote.updateTime = 100, 150
    now = 200
    f.document.page = 5
    f.sync:on_page_update()
    now = 400
    f.sync:sync_now()
    f.drain()
    eq(#f.jumps, 0, "read here later: stays")
    eq(#f.uploads, 1, "and goes up now")
    eq(f.uploads[1] and f.uploads[1].percent, 5, "this device's position")
end)

test("pages turned while 立即同步进度 waits for its answer: the reader stays", function()
    local now, answer = 100, nil
    local remote = {
        bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 90,
    }
    local f = fixture(remote, { now = function() return now end, run_online = function(_kind, callback)
        if answer == false then answer = callback else callback() end
        return true
    end })
    f.sync:on_reader_ready()
    f.drain()
    remote.progress, remote.chapterUid, remote.chapterIdx = 50, 33, 3
    remote.chapterOffset, remote.updateTime = 100, 300
    now = 400
    answer = false
    f.sync:sync_now()
    now = 410
    f.document.page = 30
    f.sync:on_page_update()
    answer()
    f.drain()
    eq(#f.jumps, 0, "no jump in the middle of reading")
end)

test("back online: an open book whose check failed offline is checked now", function()
    local online = false
    local f = fixture({
        bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 10,
    }, { is_online = function() return online end })
    f.sync:on_reader_ready()
    f.drain()
    eq(f.sync:status().verified, false, "not checked offline")
    online = true
    eq(f.sync:recheck_if_unverified(), true, "checked when the network is back")
    f.drain()
    eq(f.sync:status().verified, true, "verified")
    eq(f.sync:recheck_if_unverified(), false, "nothing to do once verified")
end)

test("closing records when this device last moved", function()
    local f = fixture({
        bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150, updateTime = 10,
    }, { now = function() return 500 end })
    f.sync:on_reader_ready()
    f.drain()
    eq(f.book.local_changed_at, nil, "not moved yet")
    f.document.page = 50
    f.sync:on_page_update()
    f.sync:on_close_document()
    eq(f.book.local_changed_at, 500, "the time of the last session that moved")
end)

test("page change uploads once on close", function()
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    })
    f.sync:on_reader_ready()
    f.drain()
    f.document.page = 50
    f.sync:on_page_update()
    eq(f.sync:status().dirty, true, "page change marks dirty")
    f.sync:on_close_document()
    f.drain() -- handed over once the screen after the book has been painted
    eq(#f.uploads, 1, "close uploads once")
    eq(f.uploads[1].percent, 50, "close uploads current percent")
    eq(f.uploads[1].chapter_uid, 33, "close uploads current chapter")
    eq(f.values.books.book.pending_upload_position, nil,
        "successful upload clears pending snapshot")
end)

test("only the cloud moved since they agreed: the reader follows it before reporting", function()
    local f = fixture({
        bookId = "book",
        progress = 50,
        chapterUid = 33,
        chapterIdx = 3,
        chapterOffset = 100,
        updateTime = 10,
    }, { book = { agreed_position = { percent = 25, chapter_uid = 22, chapter_offset = 150 } } })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.choices, 0, "nothing asked")
    eq(#f.jumps, 1, "one jump")
    eq(f.jumps[1], 0.5, "jump fraction")
    eq(f.sync:status().verified, true, "remote choice verifies")
    local position = f.sync:position_for_report("book")
    eq(position.percent, 50, "report sees jumped position")
end)

test("busy read report is retried with the immutable snapshot", function()
    -- Only this device moved since they agreed: its position goes up at once.
    local f = fixture({
        bookId = "book",
        progress = 50,
        chapterUid = 33,
        chapterIdx = 3,
        chapterOffset = 100,
        updateTime = 10,
    }, { book = { agreed_position = { percent = 50, chapter_uid = 33, chapter_offset = 100 } } })
    local attempts = 0
    local uploaded
    f.sync.upload_position = function(_book_id, position)
        attempts = attempts + 1
        if attempts == 1 then
            return false, { error = "busy", error_kind = "busy" }
        end
        uploaded = position
        return true, { accepted = true }
    end
    f.sync:on_reader_ready()
    f.step()
    -- Mutating the live page must not change the already captured retry.
    f.document.page = 75
    f.drain()
    eq(attempts, 2, "busy upload retried")
    eq(uploaded.percent, 25, "retry uses immutable position")
    eq(f.values.books.book.pending_upload_position, nil,
        "retry success clears pending snapshot")
end)

test("suspend captures movement even without a page event", function()
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    })
    f.sync:on_reader_ready()
    f.drain()
    f.document.page = 40
    f.sync:on_suspend()
    eq(#f.uploads, 1, "suspend uploads captured movement")
    eq(f.uploads[1].percent, 40, "suspend uses current page")
end)

test("single chapter cloud choice waits for target chapter then jumps", function()
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    })
    local current_chapter = chapters[1]
    local requested_chapter
    f.sync.get_file_context = function()
        return 1, current_chapter, false
    end
    f.sync.open_chapter = function(_book, chapter)
        requested_chapter = chapter
        return true
    end
    f.document.page = 50
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.choices, 0, "nothing asked")
    eq(requested_chapter.chapterUid, 22, "target chapter requested")
    eq(f.sync:status().verified, false, "reporting remains gated")
    eq(f.sync:status().state, "switching_chapter", "waiting for open")

    -- Simulate the downloader opening the requested single-chapter EPUB.
    current_chapter = chapters[2]
    f.document.file = "/cache/book/chapter-22.epub"
    f.sync:on_reader_ready()
    f.drain()
    eq(f.sync:status().verified, true, "target chapter verifies")
    eq(f.jumps[#f.jumps], 0.5, "target chapter offset applied")
    -- The undo offered in the new chapter goes back to the chapter file left (KOReader keeps
    -- its page).
    local note = last_note(f, "remote_applied_undo")
    eq(note ~= nil and type(note.data.undo) == "function", true, "an undo is offered after the switch")
    note.data.undo()
    eq(f.opened[1], "/cache/book/full.epub", "the chapter left is opened again")
end)

test("cancelling target chapter download clears the pending jump", function()
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    })
    f.sync.get_file_context = function()
        return 1, chapters[1], false
    end
    f.sync.open_chapter = function() return true end
    f.document.page = 50
    f.sync:on_reader_ready()
    f.drain()
    eq(f.sync:cancel_pending_jump("cancelled"), true, "pending cancelled")
    eq(f.sync:status().state, "unverified", "returns to safe state")
    eq(f.sync:status().verified, false, "reporting stays gated")
end)

test("automatic hooks stay disabled when flags are absent", function()
    local f = fixture({
        bookId = "book",
        progress = 75,
        chapterUid = 33,
        chapterIdx = 3,
        chapterOffset = 300,
        updateTime = 10,
    })
    f.values.sync = {}
    f.sync:on_reader_ready()
    f.drain()
    eq(f.sync:status().state, "unverified", "open does not pull by default")
    eq(#f.choices, 0, "open does not prompt by default")

    f.sync.verified = true
    f.sync.dirty = true
    f.sync:on_close_document()
    eq(#f.uploads, 0, "close does not upload by default")
end)

test("manual sync refreshes a missing catalog inside the online task", function()
    local available_chapters
    local refresh_count = 0
    local online_count = 0
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    }, {
        get_chapters = function() return available_chapters end,
        refresh_catalog = function(book_id)
            eq(book_id, "book", "refresh receives current book")
            refresh_count = refresh_count + 1
            available_chapters = chapters
            return chapters
        end,
        run_online = function(_kind, callback)
            online_count = online_count + 1
            callback()
            return true
        end,
    })
    eq(f.sync:sync_now(), true, "manual sync starts")
    eq(refresh_count, 1, "catalog refreshed once")
    eq(online_count, 1, "catalog and progress share one online task")
    eq(f.sync:status().verified, true, "refreshed catalog completes sync")
    eq(#f.notifications, 1, "aligned manual sync notifies once")
    eq(f.notifications[1].code, "already_synced", "sync result notified")
end)

test("automatic open never refreshes a missing catalog", function()
    local refresh_count = 0
    local f = fixture({}, {
        get_chapters = function() return nil end,
        refresh_catalog = function()
            refresh_count = refresh_count + 1
            return chapters
        end,
    })
    f.sync:on_reader_ready()
    f.drain()
    eq(refresh_count, 0, "automatic path stays offline")
    eq(f.sync:status().state, "unsafe", "missing catalog degrades safely")
end)

test("offline manual catalog refresh reports offline instead of raw reason", function()
    local refresh_count = 0
    local f = fixture({}, {
        get_chapters = function() return nil end,
        refresh_catalog = function()
            refresh_count = refresh_count + 1
            return chapters
        end,
        is_online = function() return false end,
    })
    eq(f.sync:sync_now(), false, "offline sync does not start")
    eq(refresh_count, 0, "offline path does not refresh")
    eq(#f.notifications, 1, "offline failure notifies once")
    eq(f.notifications[1].code, "offline", "offline message is explicit")
end)

test("offline automatic pull schedules a delayed retry", function()
    local f = fixture({}, {
        is_online = function() return false end,
    })
    f.sync:on_reader_ready()
    -- Wi-Fi is usually still settling when the open delay expires.
    f.step()
    eq(f.sync:status().state, "offline", "automatic pull records offline")
    eq(#f.queue, 1, "offline automatic pull queues one retry")
    eq(f.queue[1].delay, PULL_RETRY_DELAY_SECONDS, "retry waits for the link")
    eq(#f.notifications, 0, "automatic retry stays silent")
end)

test("automatic pull retries stop at the attempt limit", function()
    local f = fixture({}, {
        is_online = function() return false end,
    })
    f.sync:on_reader_ready()
    f.step()
    eq(#f.queue, 1, "first retry queued")
    f.step()
    eq(#f.queue, 1, "second retry queued")
    f.step()
    eq(#f.queue, 1, "third retry queued")
    f.step()
    eq(#f.queue, 0, "retries stop at the limit")
    eq(f.sync:status().verified, false, "exhausted retries stay gated")
end)

test("offline manual sync never schedules a retry", function()
    local f = fixture({}, {
        is_online = function() return false end,
    })
    eq(f.sync:sync_now(), false, "offline manual sync does not start")
    eq(#f.queue, 0, "manual path leaves the queue empty")
    eq(#f.notifications, 1, "manual offline notifies once")
    eq(f.notifications[1].code, "offline", "offline message is explicit")
end)

test("retries queued for a closed book never pull again", function()
    local online_checks = 0
    local f = fixture({}, {
        is_online = function()
            online_checks = online_checks + 1
            return false
        end,
    })
    f.sync:on_reader_ready()
    f.step()
    eq(#f.queue, 1, "retry queued for the open book")
    f.sync:on_close_document()
    f.step()
    eq(online_checks, 1, "stale retry never reaches the offline check")
    eq(#f.queue, 0, "stale retry does not queue another attempt")
end)

test("a queued retry verifies once the link comes back", function()
    local online = false
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    }, {
        is_online = function() return online end,
    })
    f.sync:on_reader_ready()
    f.step()
    eq(f.sync:status().verified, false, "offline open leaves the gate closed")
    online = true
    f.drain()
    eq(f.sync:status().verified, true, "retry verifies the reporting gate")
    eq(#f.choices, 0, "no conflict dialog")
    eq(#f.notifications, 0, "automatic retry stays silent")
    local position, reason = f.sync:position_for_report("book")
    eq(reason, nil, "no gate reason")
    eq(position.chapter_uid, 22, "live chapter")
end)

test("automatic pull retries when the online task cannot start", function()
    local run_options
    local f = fixture({}, {
        is_online = function() return true end,
        run_online = function(_kind, _callback, options)
            run_options = options
            return false
        end,
    })
    f.sync:on_reader_ready()
    f.step()
    eq(f.sync:status().state, "offline", "failed online task records offline")
    eq(#f.queue, 1, "failed automatic online task queues one retry")
    eq(f.queue[1].delay, PULL_RETRY_DELAY_SECONDS, "retry remains delayed")
    eq(run_options.silent_offline, true, "automatic preflight stays silent")
    eq(run_options.background, true, "automatic pull is background work (no name lookup on the UI thread)")
    eq(#f.notifications, 0, "automatic start failure does not notify")
end)

test("a manual sync waits for the network like any action", function()
    local run_options
    local f = fixture({}, {
        is_online = function() return true end,
        run_online = function(_kind, _callback, options)
            run_options = options
            return false
        end,
    })
    eq(f.sync:sync_now(), false, "the manual sync could not start")
    eq(run_options and run_options.background, nil, "manual pull is not background work")
    eq(f.notifications[#f.notifications] and f.notifications[#f.notifications].code, "offline",
        "manual sync says it is offline")
end)

test("uploads nobody waits for are quiet background work", function()
    local by_kind = {}
    local f = fixture({
        bookId = "book",
        progress = 25,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        updateTime = 10,
    }, {
        run_online = function(kind, callback, options)
            by_kind[kind] = options or {}
            callback()
            return true
        end,
    })
    f.sync:on_reader_ready()
    f.drain()
    f.document.page = 40
    f.sync:on_suspend()
    eq(#f.uploads, 1, "suspend uploads")
    local upload = by_kind.progress_upload or {}
    eq(upload.silent_offline, true, "a suspend upload never shows an offline notice")
    eq(upload.background, true, "nor makes KOReader wait on a name lookup")
    -- An upload someone asked for (show_result) still says when it is offline.
    by_kind.progress_upload = nil
    f.sync:_upload_snapshot(f.uploads[1], "manual", true)
    upload = by_kind.progress_upload or {}
    eq(upload.silent_offline, nil, "an asked-for upload reports offline")
    eq(upload.background, nil, "and is not background work")
end)

test("a queued automatic retry does not resolve again after a manual sync", function()
    local online = false
    local f = fixture({
        bookId = "book",
        progress = 80,
        chapterUid = 33,
        chapterIdx = 3,
        chapterOffset = 500,
        updateTime = 10,
    }, {
        is_online = function() return online end,
    })
    f.sync:on_reader_ready()
    f.step()
    online = true
    f.sync:sync_now()
    eq(#f.jumps, 1, "manual sync goes to the cloud once")
    f.step()
    eq(#f.jumps, 1, "stale automatic retry does not jump again")
    eq(#f.choices, 0, "nothing asked")
end)

test("a fresh automatic pull replaces an older retry chain", function()
    local now = 0
    local f = fixture({}, {
        is_online = function() return false end,
        now = function() return now end,
    })
    f.sync:on_reader_ready()
    f.step()
    eq(#f.queue, 1, "open queues the first retry chain")
    f.sync:on_suspend()
    now = 5 * 60
    f.sync:on_resume()
    eq(#f.queue, 2, "resume queues its replacement chain")
    f.step()
    eq(#f.queue, 1, "stale chain does not schedule another retry")
    f.step()
    eq(#f.queue, 1, "replacement chain remains active")
end)

-- Precise positions: chapter 22's source as WeRead serves it (a cover page comes first in the
-- file, so chapter 22 is DocFragment 3 of 4).
local Source = require("airead.lib.annotation_source")
local SP = require("airead.lib.source_position")
local html22 = '<?xml version="1.0"?><html><head><title/></head><body><h1>第二章 归途</h1>'
    .. '<p>窗外的风雨。他说：“走吧。”</p><p>我们出发了，天色还早。</p><p>窗外的风雨。</p></body></html>'
local sources = { ["22"] = Source.index(html22) }
local stream22 = SP.stream(sources["22"])
local function offset_of(needle)
    local byte = assert(html22:find(needle, 1, true))
    local count = 0
    for _char in html22:sub(1, byte - 1):gmatch("[^\128-\191]") do count = count + 1 end
    return count
end
local function anchor_at(values)
    return function()
        local anchor = { fragment = 3, fragment_count = 4 }
        for key, value in pairs(values) do anchor[key] = value end
        return anchor
    end
end
local ON_THE_ROAD = anchor_at{
    forward = "我们出发了，天色还早。\n窗外", backward = "他说：“走吧。”", fragment_fraction = 0.4,
}

test("a located page uploads the source offset, the text there and the Web Reader percent", function()
    local f = fixture(nil, { sources = sources, capture_anchor = ON_THE_ROAD })
    local position = assert(f.sync:capture_local())
    local index = SP.index_at(stream22, offset_of("我们出发了"))
    eq(position.chapter_uid, 22, "chapter from the DocFragment")
    eq(position.chapter_offset, offset_of("我们出发了"), "UTF-16 offset into the chapter source")
    eq(position.summary, "我们出发了，天色还早。窗外的风雨。", "text from the position on")
    eq(position.percent, math.floor(100 * (100 + math.floor(300 * SP.within(stream22, index) + 0.5)) / 1000),
        "Web Reader percent")
    eq(position.precise, true, "precise")
    eq(position.book_id, "book", "book id")
end)

-- The same place is the chapter and its offset, as 觅阅 decides, not the percent: a long book's
-- chapter is far less than a percent, so positions a page apart in one chapter were "the same"
-- and the cloud's position was never followed there.
-- A long book: chapter 22 is far less than a percent of it.
local long_catalog = {
    { chapterUid = 11, chapterIdx = 1, wordCount = 100 },
    { chapterUid = 22, chapterIdx = 2, wordCount = 300 },
    { chapterUid = 33, chapterIdx = 3, wordCount = 100000 },
}
local function long_chapters() return long_catalog end

local function here_position(options)
    options = options or {}
    local f = fixture(nil, { sources = sources, capture_anchor = ON_THE_ROAD, get_chapters = options.get_chapters })
    local position = assert(f.sync:capture_local())
    return { chapter_uid = 22, chapter_offset = position.chapter_offset, percent = position.percent,
        precise = true }
end

test("the cloud elsewhere in the same chapter: followed when only it moved", function()
    local here = here_position({ get_chapters = long_chapters })
    eq(here.percent, 0, "the whole chapter is within the book's first percent")
    local f = fixture({
        bookId = "book", progress = 0, chapterUid = 22, chapterIdx = 2,
        chapterOffset = offset_of("第二章"), updateTime = 10,
    }, { sources = sources, capture_anchor = ON_THE_ROAD, get_chapters = long_chapters,
        book = { agreed_position = here } })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.choices, 0, "nothing asked")
    eq(#f.jumps, 1, "the cloud's place in this chapter, at the same percent")
    eq(f.book.agreed_position.chapter_offset, offset_of("第二章"), "agreed on the cloud's place")
end)

test("the same line in the cloud: aligned, no jump", function()
    local here = here_position()
    local f = fixture({
        bookId = "book", progress = here.percent, chapterUid = 22, chapterIdx = 2,
        chapterOffset = here.chapter_offset + 5, updateTime = 10,
    }, { sources = sources, capture_anchor = ON_THE_ROAD, book = { agreed_position = here } })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.jumps, 0, "no jump")
    eq(f.sync:status().verified, true, "aligned")
end)

test("the cloud's highest percent alone does not move the reader", function()
    -- WeRead keeps the highest percent a book reached: back at an earlier page, the cloud still
    -- says 80 while its position is this one.
    local here = here_position()
    local f = fixture({
        bookId = "book", progress = 80, chapterUid = 22, chapterIdx = 2,
        chapterOffset = here.chapter_offset, updateTime = 10,
    }, { sources = sources, capture_anchor = ON_THE_ROAD, book = { agreed_position = here } })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.jumps, 0, "no jump")
    eq(#f.notifications, 0, "nothing shown")
    eq(f.sync:status().verified, true, "aligned")
end)

test("the first page of a chapter is offset 0", function()
    local f = fixture(nil, { sources = sources, capture_anchor = anchor_at{
        forward = "第二章 归途\n窗外的风雨。", backward = "", at_start = true, fragment_fraction = 0,
    } })
    local position = assert(f.sync:capture_local())
    eq(position.chapter_uid, 22, "chapter")
    eq(position.chapter_offset, 0, "WeRead writes 0 at the chapter start")
    eq(position.summary:sub(1, #"第二章 归途"), "第二章 归途", "summary from the chapter start")
    eq(position.percent, 10, "words before the chapter")
    eq(position.precise, true, "precise")
    -- Without the chapter source the chapter start is still exact.
    f = fixture(nil, { capture_anchor = anchor_at{
        fragment = 4, forward = "第三章 山间", backward = "", at_start = true, fragment_fraction = 0,
    } })
    position = assert(f.sync:capture_local())
    eq(position.chapter_uid, 33, "chapter without source")
    eq(position.chapter_offset, 0, "offset 0 without source")
    eq(position.summary, "第三章 山间", "summary from the page")
    eq(position.precise, true, "chapter start is precise")
end)

test("text that is not in the source gives an estimate inside the chapter", function()
    local f = fixture(nil, { sources = sources, capture_anchor = anchor_at{
        forward = "完全不同的内容出现在这里", backward = "源文件里也没有这一段文字", fragment_fraction = 0.5,
    } })
    local position = assert(f.sync:capture_local())
    eq(position.chapter_uid, 22, "chapter still known")
    eq(position.chapter_offset, stream22.units[math.floor(0.5 * stream22.n) + 1], "offset of the estimated character")
    eq(position.precise, false, "estimate")
    eq(position.percent, 25, "percent from the chapter fraction")
    f = fixture(nil, { capture_anchor = anchor_at{
        fragment = 4, forward = "第三章", backward = "前文", fragment_fraction = 0.5,
    } })
    position = assert(f.sync:capture_local())
    eq(position.chapter_uid, 33, "no source: chapter")
    eq(position.chapter_offset, 300, "no source: offset in words, as before")
    eq(position.precise, false, "no source: estimate")
end)

local REMOTE_ON_THE_ROAD = {
    bookId = "book", progress = 23, chapterUid = 22, chapterIdx = 2,
    chapterOffset = offset_of("我们出发了"), summary = "我们出发了，天色还早。窗外的风雨。", updateTime = 10,
}
local AT_CHAPTER_ONE = anchor_at{ fragment = 2, forward = "第一章", backward = "", at_start = true }

test("restoring a cloud position searches the text at its offset", function()
    local targets = {}
    local f = fixture(REMOTE_ON_THE_ROAD, {
        sources = sources,
        capture_anchor = AT_CHAPTER_ONE,
        goto_position = function(target)
            targets[#targets + 1] = target
            return true, "text"
        end,
    })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.choices, 0, "nothing asked")
    f.drain()
    eq(#targets, 1, "one precise jump")
    eq(#f.jumps, 0, "no percent jump")
    local target = targets[1]
    eq(target.chapter_uid, "22", "target chapter")
    eq(target.text, "我们出发了，天色还早。", "search text stops at the paragraph end")
    eq(target.at_start, false, "not the chapter start")
    local index = SP.index_at(stream22, offset_of("我们出发了"))
    eq(math.abs(target.within - SP.within(stream22, index)) < 1e-9, true, "chapter fraction from the source")
    eq(target.before, "归途窗外的风雨。他说：“走吧。”", "16 characters before the position")
    eq(table.concat(target.document_chapters, ","), "11,22,33", "spine chapters")
    eq(f.sync:status().verified, true, "verified")
end)

test("offset 0 jumps to the chapter start; a failed jump falls back to the percent", function()
    local remote = {}
    for key, value in pairs(REMOTE_ON_THE_ROAD) do remote[key] = value end
    remote.chapterOffset, remote.progress, remote.summary = 0, 10, ""
    local targets = {}
    local f = fixture(remote, {
        sources = sources,
        capture_anchor = AT_CHAPTER_ONE,
        goto_position = function(target)
            targets[#targets + 1] = target
            return false, "chapter_not_in_document"
        end,
    })
    f.sync:on_reader_ready()
    f.drain()
    f.drain()
    eq(targets[1].at_start, true, "chapter start")
    eq(#f.jumps, 1, "percent fallback")
    eq(f.jumps[1], 0.1, "book fraction of the chapter start")
end)

test("without the chapter source the stored summary is searched", function()
    local targets = {}
    local f = fixture({
        bookId = "book", progress = 70, chapterUid = 33, chapterIdx = 3, chapterOffset = 999,
        summary = "第三章的正文在这里", updateTime = 10,
    }, {
        sources = sources,
        capture_anchor = AT_CHAPTER_ONE,
        goto_position = function(target)
            targets[#targets + 1] = target
            return true, "text"
        end,
    })
    f.sync:on_reader_ready()
    f.drain()
    f.drain()
    eq(targets[1].text, "第三章的正文在这里", "summary searched")
    eq(math.abs(targets[1].within - 0.5) < 1e-9, true, "fraction estimated from the cloud percent")
    -- A summary that is only the book title (older versions wrote that) is not searched.
    targets = {}
    f = fixture({
        bookId = "book", progress = 70, chapterUid = 33, chapterIdx = 3, chapterOffset = 999,
        summary = "Book", updateTime = 10,
    }, {
        capture_anchor = AT_CHAPTER_ONE,
        goto_position = function(target)
            targets[#targets + 1] = target
            return true, "fraction"
        end,
    })
    f.sync:on_reader_ready()
    f.drain()
    f.drain()
    eq(targets[1].text, nil, "book title not searched")
end)

test("reports repeat the cloud position until the reader moves", function()
    local anchor = AT_CHAPTER_ONE
    local f = fixture(REMOTE_ON_THE_ROAD, {
        sources = sources,
        capture_anchor = function() return anchor() end,
        goto_position = function()
            anchor = ON_THE_ROAD
            return true, "text"
        end,
    })
    f.sync:on_reader_ready()
    f.drain()
    f.drain()
    local position = f.sync:position_for_report("book")
    eq(position.chapter_offset, REMOTE_ON_THE_ROAD.chapterOffset, "cloud offset kept after the jump")
    eq(position.summary, REMOTE_ON_THE_ROAD.summary, "cloud summary kept")
    eq(position.percent, 23, "cloud percent kept")
    anchor = anchor_at{
        forward = "窗外的风雨。", backward = "我们出发了，天色还早。", fragment_fraction = 0.9,
    }
    f.sync:on_page_update()
    position = f.sync:position_for_report("book")
    eq(position.chapter_offset, offset_of("窗外的风雨。</p></body>"), "the reader's own position once it moved")
    eq(position.precise, true, "precise")
end)

-- 觅阅's passive exact position: a jump to a cloud position shows the page holding it; the text
-- at the page's top is not that place. While the reader stays on that page, its position is the
-- cloud's: closing or reopening there uploads nothing over the other device's exact place and
-- counts as no move. Turning the page ends it.
local REMOTE_FURTHER_DOWN = {
    bookId = "book", progress = 23, chapterUid = 22, chapterIdx = 2,
    chapterOffset = offset_of("窗外的风雨。</p></body>"), summary = "窗外的风雨。", updateTime = 10,
}

local function page_fixture(book, xpointer)
    local anchor, page = AT_CHAPTER_ONE, xpointer
    local f = fixture(REMOTE_FURTHER_DOWN, {
        sources = sources,
        book = book,
        capture_anchor = function() return anchor() end,
        goto_position = function()
            anchor, page = ON_THE_ROAD, "/page/2"
            return true, "text"
        end,
    })
    f.document.getXPointer = function() return page end
    if page == "/page/2" then anchor = ON_THE_ROAD end
    return f, function(new_anchor, new_page) anchor, page = new_anchor, new_page end
end

test("the page a jump to the cloud left the reader on keeps the cloud's exact place", function()
    local f = page_fixture(nil, "/page/1")
    f.sync:on_reader_ready()
    f.drain()
    f.drain()
    eq(#f.jumps + #f.notifications > 0, true, "followed the cloud")
    local position = assert(f.sync:capture_local())
    eq(position.chapter_offset, REMOTE_FURTHER_DOWN.chapterOffset, "the cloud's place, not the page top")
    eq(position.summary, "窗外的风雨。", "and its text")
    eq(f.book.exact_page and f.book.exact_page.xpointer, "/page/2", "kept with the book")
    f.sync:on_close_document()
    eq(#f.uploads, 0, "closing there uploads nothing")

    -- Reopened on that page (KOReader restores it), the cloud unchanged: aligned, nothing moves.
    local again = page_fixture({ exact_page = f.book.exact_page, agreed_position = f.book.agreed_position },
        "/page/2")
    again.sync:on_reader_ready()
    again.drain()
    eq(#again.jumps, 0, "no jump")
    eq(#again.uploads, 0, "no upload over the other device's place")
    eq(again.sync:status().verified, true, "aligned")
end)

test("turning the page after the jump: the reader's own position again", function()
    local f, move = page_fixture(nil, "/page/1")
    f.sync:on_reader_ready()
    f.drain()
    f.drain()
    -- Back a page, to the chapter's start.
    move(anchor_at{ fragment = 3, forward = "第二章 归途", backward = "", at_start = true }, "/page/1b")
    local position = assert(f.sync:capture_local())
    eq(position.chapter_uid, 22, "chapter 22")
    eq(position.chapter_offset, 0, "the page's own place: the chapter start")
    move(ON_THE_ROAD, "/page/2")
    position = assert(f.sync:capture_local())
    eq(position.chapter_offset, REMOTE_FURTHER_DOWN.chapterOffset, "back on that page: the cloud's place")
end)

test("a jump into another chapter file survives the new reader and uses its fresh source", function()
    -- KOReader opens the target chapter in a new reader (new plugin instance); the chapter's
    -- source only exists once it is downloaded.
    local store, sources_now, targets = {}, {}, {}
    local first = fixture(REMOTE_ON_THE_ROAD, {
        pending_store = store, sources = sources_now,
        capture_anchor = anchor_at{ fragment = 1, fragment_count = 1, forward = "第一章", backward = "", at_start = true },
    })
    first.sync.get_file_context = function() return 1, chapters[1], false end
    first.sync:on_reader_ready()
    first.drain()
    eq(first.sync:status().state, "switching_chapter", "waiting for the chapter")
    sources_now["22"] = sources["22"] -- downloaded with the chapter
    local second = fixture(REMOTE_ON_THE_ROAD, {
        pending_store = store, sources = sources_now,
        capture_anchor = anchor_at{ fragment = 1, fragment_count = 1, forward = "第二章 归途", backward = "",
            at_start = true },
        goto_position = function(target)
            targets[#targets + 1] = target
            return true, "text"
        end,
    })
    second.sync.get_file_context = function() return 2, chapters[2], false end
    second.sync:on_reader_ready()
    second.drain()
    eq(#targets, 1, "the new reader jumps")
    eq(targets[1] and targets[1].text, "我们出发了，天色还早。", "text from the source downloaded with the chapter")
    eq(second.sync:status().verified, true, "verified")
    eq(store.jump, nil, "pending jump consumed")
end)

test("the cloud percent is a high-water mark: positions are compared by chapter and offset", function()
    local remote = {}
    for key, value in pairs(REMOTE_ON_THE_ROAD) do remote[key] = value end
    remote.progress = 90 -- the furthest point ever read, not this position
    local f = fixture(remote, { sources = sources, capture_anchor = ON_THE_ROAD })
    f.sync:on_reader_ready()
    f.drain()
    eq(#f.choices, 0, "same place: no question")
    eq(f.sync:status().verified, true, "verified")
    eq(f.sync:status().remote_position.percent, f.sync:status().local_position.percent, "percent of the position")
    eq(f.sync:status().remote_position.cloud_percent, 90, "stored percent kept aside")
end)

test("closing the book releases the chapter text indexes", function()
    local f = fixture(nil, { sources = sources, capture_anchor = ON_THE_ROAD })
    assert(f.sync:capture_local())
    eq(f.sync.streams ~= nil, true, "index built for the open book")
    f.sync:on_close_document()
    eq(f.sync.streams, nil, "released on close")
end)

test("page turns compare the page position instead of reading the page text", function()
    local captures = 0
    local anchor = ON_THE_ROAD
    local f = fixture(nil, {
        sources = sources,
        capture_anchor = function()
            captures = captures + 1
            local value = anchor()
            value.xpointer = "/body/DocFragment[3]/body/p[3]/text().0"
            return value
        end,
    })
    f.values.sync.pull_on_open = false
    f.document.xpointer = "/body/DocFragment[3]/body/p[3]/text().0"
    f.document.getXPointer = function(self) return self.xpointer end
    f.sync:on_reader_ready()
    f.drain()
    eq(captures, 1, "open captures the page")
    f.sync:on_page_update()
    eq(captures, 1, "same page: nothing read")
    eq(f.sync:status().dirty, false, "same page is not a move")
    f.document.xpointer = "/body/DocFragment[3]/body/p[4]/text().0"
    f.sync:on_page_update()
    eq(captures, 1, "page turn: nothing read")
    eq(f.sync:status().dirty, true, "page turn is a move")
end)

-- The diagnostics log keeps which side won and why (codes only, no book or position), so a
-- "my progress jumped" report can be explained.
test("the diagnostics log keeps each sync decision", function()
    local Diagnostics = require("airead.lib.diagnostics")
    local dir = os.tmpname()
    os.remove(dir)
    assert(os.execute("mkdir -p '" .. dir .. "'"))
    Diagnostics.configure(dir)
    local f = fixture({
        bookId = "book", progress = 50, chapterUid = 33, chapterIdx = 3, chapterOffset = 100, updateTime = 10,
    }, { book = { agreed_position = { percent = 50, chapter_uid = 33, chapter_offset = 100 } } })
    f.sync:on_reader_ready()
    f.drain()
    local file = io.open(dir .. "/diagnostics.log", "rb")
    local text = file and file:read("*a") or ""
    if file then file:close() end
    eq(text:match("progress_sync [^\n]*") or text,
        "progress_sync local_percent=25 outcome=local reason=only_local_moved remote_percent=50 trigger=open",
        "the decision, as codes")
    Diagnostics.configure(nil)
    os.execute("rm -rf '" .. dir .. "'")
end)

-- Every way a progress check ends leaves one line (codes and percents, never a title or an id),
-- so an exported log tells why a book did not go to its cloud position.
test("the diagnostics log tells where each progress check stopped", function()
    local Diagnostics = require("airead.lib.diagnostics")
    local dir = os.tmpname()
    os.remove(dir)
    assert(os.execute("mkdir -p '" .. dir .. "'"))
    Diagnostics.configure(dir)
    local function last_pull()
        local file = io.open(dir .. "/diagnostics.log", "rb")
        local text = file and file:read("*a") or ""
        if file then file:close() end
        local line
        for found in text:gmatch("progress_pull[^\n]*") do line = found end
        return line
    end
    local remote = { bookId = "book", progress = 25, chapterUid = 22, chapterIdx = 2, chapterOffset = 150,
        updateTime = 10 }

    local f = fixture(remote)
    f.sync.detect_book = function() return nil end
    f.sync:on_reader_ready()
    eq(last_pull(), "progress_pull outcome=scheduled trigger=open", "the open was seen")
    f.drain()
    eq(last_pull(), "progress_pull outcome=skipped reason=not_weread trigger=open", "not a WeRead book")

    f = fixture(remote, { is_online = function() return false end })
    f.sync:on_reader_ready()
    f.step()
    eq(last_pull(), "progress_pull outcome=offline reason=link trigger=open", "no Wi-Fi link")
    f.step()
    eq(last_pull(), "progress_pull attempt=1 outcome=offline reason=link trigger=retry", "a retry, counted")
    f.step()
    f.step()
    eq(last_pull(), "progress_pull attempt=3 outcome=gave_up trigger=retry", "retries used up")

    f = fixture(remote, { run_online = function() return false end })
    f.sync:on_reader_ready()
    f.step()
    eq(last_pull(), "progress_pull outcome=offline reason=online_check trigger=open", "the online check failed")

    f = fixture(remote)
    f.sync.client = {
        get_progress = function() error("WeRead API HTTP 502 for /book/getprogress") end,
        get_web_progress = function() error("WeRead API HTTP 502 for /web/book/getProgress") end,
    }
    f.sync:on_reader_ready()
    f.drain()
    eq(last_pull(), "progress_pull outcome=failed reason=server trigger=open", "the cloud could not be read")

    f = fixture(remote)
    f.sync:on_reader_ready()
    f.drain()
    eq(last_pull(), "progress_pull local_percent=25 outcome=same remote_percent=25 trigger=open", "already in step")
    f.sync.pulling = true
    f.sync:sync_now()
    eq(last_pull(), "progress_pull outcome=skipped reason=busy trigger=manual", "a check still running")

    f = fixture(remote, { book = { pending_upload_position = { percent = 40, chapter_uid = 33, chapter_offset = 10,
        captured_at = 20 } } })
    f.sync:on_reader_ready()
    f.drain()
    eq(last_pull(), "progress_pull local_percent=25 outcome=resent_pending remote_percent=25 trigger=open",
        "a position left waiting went up instead")
    Diagnostics.configure(nil)
    os.execute("rm -rf '" .. dir .. "'")
end)

print(string.format(
    "progress_sync_spec: %d checks, %d failure(s)", checks, failures))
os.exit(failures == 0 and 0 or 1)
