-- The cloud progress is fetched in a child process (fetch_remote_async): the requests of the
-- check on opening, on waking (after 5 minutes asleep) and when the network comes back never hold
-- KOReader's own thread. A Kindle woken in a network after a time offline froze for seconds:
-- the check's requests (and a renewal of the expired session) ran one after another on the UI
-- loop. The answer is compared and acted on back in KOReader's process; without a child process
-- the check runs in the process as before.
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

local function position_at(page)
    return PositionMapper.local_to_remote(chapters, page / 100,
        { catalog = PositionMapper.catalog(chapters), is_full_book = true, summary = "A" })
end
local function cloud_record(position, update_time)
    return { bookId = "a", chapterUid = position.chapter_uid, chapterIdx = position.chapter_idx,
        chapterOffset = position.chapter_offset, progress = position.percent, updateTime = update_time }
end

local function fixture(async)
    local clock = { t = 1000 }
    local values = {
        sync = { pull_on_open = true, upload_on_close = true },
        books = { a = { book_id = "a", title = "A", cached_file = FILE } },
    }
    local document = { file = FILE, page = 30,
        getCurrentPage = function(self) return self.page end, getPageCount = function() return 100 end }
    local state = { open = false, in_process_reads = 0, pending = {} }
    local remotes = {}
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
        client = { get_web_progress = function(_self, book_id)
            state.in_process_reads = state.in_process_reads + 1
            return remotes[book_id]
        end },
        scheduler = { scheduleIn = function(_self, _delay, callback) callback() end },
        get_document = function() return state.open and document or nil end,
        detect_book = function() return state.open and "a" or nil end,
        get_book = function(book_id) return values.books[tostring(book_id)] end,
        get_chapters = function() return chapters end,
        get_file_context = function() return nil, nil, true end,
        run_online = function(_kind, callback) callback() return true end,
        upload_position = function() return true, { accepted = true } end,
        -- A child process: the request is answered later (state.pending), as the worker does.
        fetch_remote_async = async and function(book_id, _chapters, on_done)
            state.pending[#state.pending + 1] = function()
                local remote, err = PositionMapper.normalize_remote(remotes[book_id], book_id, "web")
                on_done(remote, err)
            end
            return true
        end or nil,
        goto_fraction = function(fraction)
            document.page = math.floor(fraction * 100 + 0.5)
            return true
        end,
        open_chapter = function() return true end,
        is_online = function() return true end,
        now = function() return clock.t end,
        pending_store = {},
    }
    local f = { sync = sync, state = state, document = document }
    function f.open(t)
        clock.t = t
        state.open = true
        sync:on_reader_ready()
    end
    function f.close() state.open = false end
    function f.at(t) clock.t = t end
    function f.cloud(page, t) remotes.a = cloud_record(position_at(page), t) end
    function f.answer()
        local pending = table.remove(state.pending, 1)
        if pending then pending() end
        return pending ~= nil
    end
    return f
end

-- Opening: the check goes to the child process; nothing is read in KOReader's process.
local f = fixture(true)
f.cloud(30, 900)
f.open(1000)
expect(f.state.in_process_reads == 0 and #f.state.pending == 1, "the check's request runs in the child process")
expect(f.sync.pulling and not f.sync.verified, "checking until the answer comes")
f.answer()
expect(f.sync.verified and not f.sync.pulling, "the answer is compared in KOReader's process: verified")

-- Woken after 5 minutes asleep, another device read on: the answer moves the reader there.
f.at(1100)
f.sync:on_suspend()
f.cloud(60, 1200)
f.at(1500)
f.sync:on_resume()
expect(f.state.in_process_reads == 0 and #f.state.pending == 1 and not f.sync.verified,
    "the check on waking runs in the child process too")
f.answer()
expect(f.sync.verified and f.document.page == 60, "the cloud position, followed after the answer")

-- The book closed while the child process asked: the late answer changes nothing.
f = fixture(true)
f.cloud(30, 900)
f.open(1000)
f.close()
f.answer()
expect(not f.sync.verified and not f.sync.pulling, "a late answer for a closed book is dropped")

-- Without a child process the check runs in KOReader's process as before.
f = fixture(false)
f.cloud(30, 900)
f.open(1000)
expect(f.state.in_process_reads == 1 and f.sync.verified, "in the process without a child process")

print(("progress_pull_async_spec: %d checks"):format(checks))
