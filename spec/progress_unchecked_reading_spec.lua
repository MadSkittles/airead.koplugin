-- Reading where the cloud could not be checked (the book opened or woken without network): that
-- session sends nothing itself, but where the reader got to waits to be sent, as a position
-- whose upload failed does (one per book, the newest). It replaces a position already waiting,
-- and reading on from the position both sides last agreed on waits too. It goes out when the
-- network is back (the App opens, Wi-Fi reconnects, 立即同步), unless the cloud was written after
-- the last page turn here (another device read on). Before, such a session left an earlier
-- waiting position as it was: that older position went up, and opening the book again jumped
-- back to it.
package.path = "./?.lua;" .. package.path
local ProgressSync = require("airead.lib.progress_sync")
local PositionMapper = require("airead.lib.position_mapper")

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
local FILE = "/cache/a.epub"

-- Where page `page` (of 100) of the whole-book file is, as the sync computes it without an anchor.
local function position_at(page)
    return PositionMapper.local_to_remote(chapters, page / 100,
        { catalog = PositionMapper.catalog(chapters), is_full_book = true, summary = "A" })
end

local function cloud_record(position, update_time)
    return { bookId = "a", chapterUid = position.chapter_uid, chapterIdx = position.chapter_idx,
        chapterOffset = position.chapter_offset, progress = position.percent, updateTime = update_time }
end

-- options.async: uploads and the resend go through a child process, as in the plugin.
local function fixture(options)
    options = options or {}
    local clock = { t = 1000 }
    local values = {
        sync = { pull_on_open = true, upload_on_close = true },
        books = { a = { book_id = "a", title = "A", cached_file = FILE } },
    }
    local document = { file = FILE, page = 30,
        getCurrentPage = function(self) return self.page end, getPageCount = function() return 100 end }
    local state = { open = false, online = true }
    local uploads, jumps, remotes = {}, {}, {}
    local function upload(book_id, sent)
        uploads[#uploads + 1] = sent
        -- The cloud holds it from now on.
        remotes[book_id] = cloud_record(sent, clock.t)
        return true, { accepted = true }
    end
    local sync = ProgressSync:new{
        settings = {
            get = function(_self, key, default)
                local value = values[key]
                if value == nil then return default end
                return value
            end,
            set = function(_self, key, value) values[key] = value end,
            flush = function() end,
            is_api_configured = function() return false end,
            is_cookie_configured = function() return true end,
        },
        client = { get_web_progress = function(_self, book_id) return remotes[book_id] end },
        scheduler = { scheduleIn = function(_self, _delay, callback) callback() end },
        get_document = function() return state.open and document or nil end,
        detect_book = function() return state.open and "a" or nil end,
        get_book = function(book_id) return values.books[tostring(book_id)] end,
        get_chapters = function() return chapters end,
        get_file_context = function() return nil, nil, true end,
        run_online = function(_kind, callback) callback() return true end,
        upload_position = upload,
        -- The child process checks the cloud first when asked to (the resend of a waiting position).
        upload_position_async = options.async and function(book_id, sent, _elapsed, on_done, upload_options)
            local check = upload_options and upload_options.check
            local answer = check and check()
            if answer then
                return on_done(false, { accepted = false, skipped = answer.skipped, error = answer.error })
            end
            return on_done(upload(book_id, sent))
        end or nil,
        goto_fraction = function(fraction)
            jumps[#jumps + 1] = fraction
            document.page = math.floor(fraction * 100 + 0.5)
            return true
        end,
        open_chapter = function() return true end,
        is_online = function() return state.online end,
        now = function() return clock.t end,
        pending_store = {},
    }
    local f = { sync = sync, values = values, uploads = uploads, jumps = jumps }
    function f.at(t) clock.t = t end
    function f.online(on) state.online = on end
    function f.open(t)
        clock.t = t
        state.open = true
        sync:on_reader_ready()
    end
    function f.read_to(page, t)
        clock.t = t
        document.page = page
        sync:on_page_update()
    end
    function f.close(t)
        clock.t = t
        sync:on_close_document()
        state.open = false
    end
    function f.cloud(page, t) remotes.a = cloud_record(position_at(page), t) end
    function f.pending() return values.books.a.pending_upload_position end
    return f
end

local function at_page(position, page)
    return type(position) == "table" and PositionMapper.same_position(position, position_at(page))
end

for _i, async in ipairs({ false, true }) do
    local function check(condition, message)
        expect(condition, (async and "[child process] " or "") .. message)
    end

    -- 1. A position left waiting (the suspend found no network), then the book woken without
    -- network: reading on replaces the waiting position, with the time of the last page turn,
    -- also within a chapter (pages 45 and 50 are both in the last one).
    local f = fixture({ async = async })
    f.cloud(30, 900)
    f.open(1000)
    check(f.sync.verified, "opened online: the cloud was checked")
    f.online(false)
    f.read_to(35, 1100)
    f.at(1150)
    f.sync:on_suspend()
    check(at_page(f.pending(), 35) and f.pending().captured_at == 1150,
        "the suspend without network leaves page 35 waiting")
    f.at(1900)
    f.sync:on_resume()
    check(not f.sync.verified, "woken after a long sleep without network: not checked")
    f.at(1950)
    f.sync:on_suspend()
    check(at_page(f.pending(), 35) and f.pending().captured_at == 1150, "no page turned since: unchanged")
    f.at(1960)
    f.sync:on_resume()
    f.read_to(45, 2000)
    f.at(2050)
    f.sync:on_suspend()
    check(at_page(f.pending(), 45) and f.pending().captured_at == 2000,
        "reading on replaces the waiting position on suspend")
    f.read_to(50, 2100)
    f.close(2200)
    check(at_page(f.pending(), 50) and f.pending().captured_at == 2100, "and on closing")
    check(#f.uploads == 0, "nothing was sent without network")
    -- Back online with the book closed: page 50 goes up, and opening the book again stays there.
    f.online(true)
    f.at(3000)
    f.sync:flush_pending()
    check(#f.uploads == 1 and at_page(f.uploads[1], 50), "the newest position is sent")
    check(f.pending() == nil, "nothing waits any more")
    f.open(3100)
    check(f.sync.verified and #f.jumps == 0, "opening the book again does not jump back")

    -- 2. The last upload went through; the next session opens without network: what is read
    -- there waits to be sent.
    f = fixture({ async = async })
    f.cloud(30, 900)
    f.open(1000)
    f.read_to(40, 1100)
    f.close(1200)
    check(#f.uploads == 1 and f.pending() == nil, "online: sent on closing")
    f.online(false)
    f.open(2000)
    check(not f.sync.verified, "opened without network: not checked")
    f.read_to(60, 2100)
    f.close(2200)
    check(at_page(f.pending(), 60) and f.pending().captured_at == 2100, "the reading without network waits")
    check(f.sync:pending_count() == 1, "同步阅读数据 counts it")
    f.online(true)
    f.at(3000)
    f.sync:flush_pending()
    check(#f.uploads == 2 and at_page(f.uploads[2], 60), "and goes up when the network is back")
    f.open(3100)
    check(f.sync.verified and #f.jumps == 0, "opening the book again stays")

    -- 3. Another device read on after the last page turn here (before this book was closed): its
    -- position stays, quietly.
    f = fixture({ async = async })
    f.cloud(30, 900)
    f.open(1000)
    f.close(1050)
    f.online(false)
    f.open(2000)
    f.read_to(60, 2100)
    f.close(2400)
    check(at_page(f.pending(), 60) and f.pending().captured_at == 2100, "kept with the time of the last page turn")
    f.cloud(80, 2200)
    f.online(true)
    f.at(3000)
    f.sync:flush_pending()
    check(#f.uploads == 0 and f.pending() == nil, "the later reading elsewhere wins: nothing sent, nothing waits")

    -- 4. A book this device and the cloud never agreed on, first opened without network: the
    -- cloud decides when it is checked, as before; nothing waits.
    f = fixture({ async = async })
    f.online(false)
    f.open(1000)
    f.read_to(60, 1100)
    f.close(1200)
    check(f.pending() == nil and f.sync:pending_count() == 0, "never agreed: nothing waits")

    -- 5. Opened without network and closed without turning a page: nothing waits.
    f = fixture({ async = async })
    f.cloud(30, 900)
    f.open(1000)
    f.close(1050)
    f.online(false)
    f.open(2000)
    f.close(2100)
    check(f.pending() == nil, "no page turned: nothing waits")

    -- 5b. Leaving for the cloud's position in another chapter file (the check found it there):
    -- the file left is closed unchecked, but the reader follows the cloud; a page turned while
    -- the chapter opens does not wait to be sent over it.
    f = fixture({ async = async })
    f.cloud(30, 900)
    f.open(1000)
    f.close(1050)
    f.open(2000)
    f.sync.verified, f.sync.state = false, "switching_chapter"
    f.sync.pending_store.jump = { book_id = "a", created_at = 2000 }
    f.read_to(60, 2010)
    f.close(2020)
    check(f.pending() == nil, "on the way to the cloud's chapter: nothing waits")

    -- 6. Automatic sync turned off (upload on closing, or the check on opening): nothing waits.
    for _j, switch in ipairs({ "upload_on_close", "pull_on_open" }) do
        f = fixture({ async = async })
        f.cloud(30, 900)
        f.open(1000)
        f.close(1050)
        f.values.sync[switch] = false
        f.online(false)
        f.open(2000)
        f.read_to(60, 2100)
        f.close(2200)
        check(f.pending() == nil, switch .. " off: nothing waits")
    end
end

print(("progress_unchecked_reading_spec: %d checks"):format(checks))
