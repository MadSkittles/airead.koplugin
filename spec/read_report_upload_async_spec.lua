-- A position sent for progress sync (ReadReport:upload_position_async) runs in a child process
-- like the periodic reports: leaving a book sent it on KOReader's own thread, two or more HTTPS
-- requests, and the App appeared only after them. These tests cover the parent side; a real
-- fork runs the child function in a copy of the process, so the fake runner never calls it.
-- Run from the repo root with:
--   lua spec/read_report_upload_async_spec.lua

package.path = "./?.lua;" .. package.path

package.preload["airead.lib.content"] = function()
    return {
        load_catalog_cache = function() return nil end,
        save_catalog_cache = function() return true end,
        -- The reader page and the catalog (network in the plugin).
        ensure_reader_state = function(_client, book)
            book.psvts = "ps"
            book.chapter_uid = book.chapter_uid or 22
        end,
        fetch_catalog = function(_client, book)
            book.chapters = { { chapterUid = 22, chapterIdx = 2 } }
            return book.chapters
        end,
    }
end
package.preload["airead.lib.protocol"] = function()
    return {
        e = function(value) return "e:" .. tostring(value) end,
        web_app_id = function() return "app" end,
        reader_url = function(book_id) return "https://reader/" .. tostring(book_id) end,
        make_enter_read_payload = function() return { kind = "enter" } end,
        make_read_payload = function(options) return { kind = "report", elapsed = options.elapsed_seconds } end,
        is_success_response = function(value) return type(value) == "table" and value.succ == 1 end,
    }
end

local ReadReport = require("airead.lib.read_report")

local failures, checks = 0, 0
local current_test
local function eq(got, want, label)
    checks = checks + 1
    if got ~= want then
        failures = failures + 1
        print(string.format("FAIL [%s] %s: got %s, want %s", current_test, label, tostring(got), tostring(want)))
    end
end
local function test(name, fn)
    current_test = name
    fn()
end

local function fixture(options)
    options = options or {}
    local queue = {}
    local scheduler = {
        scheduleIn = function(_self, delay, callback) queue[#queue + 1] = { delay = delay, callback = callback } end,
        unschedule = function(_self, callback)
            for index = #queue, 1, -1 do
                if queue[index].callback == callback then table.remove(queue, index) end
            end
        end,
    }
    local runner = { started = 0, outputs = {}, done = {}, terminated = {} }
    runner.run = function(_child)
        runner.started = runner.started + 1
        return runner.started, "fd" .. runner.started
    end
    runner.write_all = function() end
    runner.is_done = function(pid) return runner.done[pid] == true end
    runner.terminate = function(pid) runner.terminated[pid] = true runner.done[pid] = true end
    runner.read_size = function(fd) return runner.outputs[fd] and #runner.outputs[fd] or 0 end
    runner.read_all = function(fd)
        local output = runner.outputs[fd]
        runner.outputs[fd] = nil
        return output
    end
    -- What the child wrote before it exited (a key into the decoder below).
    local outcomes = {}
    runner.finish = function(pid, outcome)
        local key = "outcome-" .. pid
        outcomes[key] = outcome
        runner.outputs["fd" .. pid] = key
        runner.done[pid] = true
    end
    local records = { book = { book_id = "book", title = "Book", token = "old-token" } }
    local saved = 0
    local sent = {}
    local settings = {
        get = function(_self, key, default)
            if key == "read_report" then return { enabled = true, mode = "auto", interval_seconds = 30 } end
            if key == "books" then return records end
            if key == "cookies" then return { wr_skey = "skey" } end
            return default
        end,
        set = function(_self, key, value) if key == "books" then records = value saved = saved + 1 end end,
        flush = function() end,
        is_cookie_configured = function() return true end,
    }
    local subprocess = runner
    if options.inline then subprocess = false end
    local report = ReadReport:new{
        settings = settings,
        client = {
            report_read = function(_self, payload) sent[#sent + 1] = payload return { succ = 1 } end,
            json_decode = function(_self, text) return outcomes[text] end,
        },
        scheduler = scheduler,
        get_document = function() return nil end,
        detect_book = function() return nil end,
        subprocess = subprocess,
        now = function() return 100 end,
    }
    local function drain()
        local count = 0
        while #queue > 0 do
            count = count + 1
            assert(count < 50, "scheduler did not quiesce")
            table.remove(queue, 1).callback()
        end
    end
    return {
        report = report, runner = runner, queue = queue, drain = drain, sent = sent,
        records = function() return records end, saved = function() return saved end,
    }
end

local position = { book_id = "book", chapter_uid = 22, chapter_idx = 2, chapter_offset = 150, percent = 25 }

test("the upload runs in a child process and answers later", function()
    local f = fixture()
    local answers = {}
    f.report:upload_position_async("book", position, 0, function(accepted, outcome)
        answers[#answers + 1] = { accepted = accepted, outcome = outcome }
    end)
    eq(f.runner.started, 1, "one child started")
    eq(#f.sent, 0, "nothing sent from KOReader's thread")
    eq(#answers, 0, "no answer before the child is done")
    eq(f.report.job ~= nil, true, "the report slot is taken meanwhile")

    f.runner.finish(1, { accepted = true, has_synckey = true,
        book = { book_id = "book", title = "Book", token = "new-token" } })
    f.drain()
    eq(#answers, 1, "answered once")
    eq(answers[1] and answers[1].accepted, true, "accepted")
    eq(f.report.job, nil, "the slot is free again")
    eq(f.records().book.token, "new-token", "the reader context the child refreshed is kept")
end)

test("a report already running: the upload is refused as busy", function()
    local f = fixture()
    f.report.job = { pid = 99 }
    local answer
    f.report:upload_position_async("book", position, 0, function(accepted, outcome)
        answer = { accepted = accepted, outcome = outcome }
    end)
    eq(f.runner.started, 0, "no child")
    eq(answer and answer.accepted, false, "not accepted")
    eq(answer and answer.outcome and answer.outcome.error_kind, "busy", "busy, so it is tried again")
end)

test("a refused upload answers with the reason", function()
    local f = fixture()
    local answer
    f.report:upload_position_async("book", position, 0, function(accepted, outcome)
        answer = { accepted = accepted, outcome = outcome }
    end)
    f.runner.finish(1, { accepted = false, error = "server said no", error_kind = "server" })
    f.drain()
    eq(answer and answer.accepted, false, "not accepted")
    eq(answer and answer.outcome.error, "server said no", "the reason")
end)

test("stopping the reports ends a running upload as failed, once", function()
    local f = fixture()
    local answers = {}
    f.report:upload_position_async("book", position, 0, function(accepted, outcome)
        answers[#answers + 1] = { accepted = accepted, outcome = outcome }
    end)
    f.report:stop("suspend")
    eq(f.runner.terminated[1], true, "the child is stopped")
    eq(#answers, 1, "answered")
    eq(answers[1] and answers[1].accepted, false, "not accepted")
    f.drain()
    eq(#answers, 1, "answered once")
end)

test("the upload reads and writes its book's record only", function()
    local f = fixture()
    local settings = f.report.settings
    local book = { book_id = "book", title = "Book", token = "old-token" }
    local collection, patches = 0, {}
    local get = settings.get
    settings.get = function(self, key, default)
        if key == "books" then collection = collection + 1 end
        return get(self, key, default)
    end
    settings.get_book = function(_self, book_id) return book_id == "book" and book or nil end
    settings.patch_book = function(_self, book_id, patch)
        patches[#patches + 1] = { book_id = book_id, patch = patch }
        for key, value in pairs(patch) do
            if value == false then book[key] = nil else book[key] = value end
        end
    end
    local answer
    f.report:upload_position_async("book", position, 0, function(accepted) answer = accepted end)
    f.runner.finish(1, { accepted = true, book = { book_id = "book", title = "Book", token = "new-token" } })
    f.drain()
    eq(answer, true, "accepted")
    eq(collection, 0, "no book collection decoded")
    eq(#patches, 1, "one change written")
    eq(patches[1] and patches[1].patch.token, "new-token", "the refreshed context")
    eq(patches[1] and patches[1].patch.title, nil, "an unchanged field is not written")
    eq(patches[1] and patches[1].patch.psvts, nil, "a field missing on both sides is not written")
end)

test("a check in the child may answer instead of sending", function()
    -- The child function is run here by hand (a real fork runs it in a copy of the process).
    local f = fixture()
    local child
    local run = f.runner.run
    f.runner.run = function(fn) child = fn return run(fn) end
    local written, encoded = nil, {}
    f.runner.write_all = function(_fd, data) written = encoded[data] end
    f.report.client.json_encode = function(_self, value)
        local key = "encoded-" .. (#encoded + 1)
        encoded[#encoded + 1] = value
        encoded[key] = value
        return key
    end
    local checked = 0
    f.report:upload_position_async("book", position, 0, function() end, {
        check = function()
            checked = checked + 1
            return { skipped = "cloud_newer" }
        end,
    })
    eq(checked, 0, "the check runs in the child, not here")
    child(1, "fd1")
    eq(checked, 1, "checked in the child")
    eq(type(written) == "table" and written.skipped, "cloud_newer", "the check's answer")
    eq(type(written) == "table" and written.accepted, false, "not accepted")
    eq(#f.sent, 0, "nothing sent")
end)

test("a check that lets it through: sent", function()
    local f = fixture({ inline = true })
    local answer, outcome
    f.report:upload_position_async("book", position, 0, function(accepted, value)
        answer, outcome = accepted, value
    end, { check = function() return nil end })
    eq(answer, true, "accepted")
    eq(outcome and outcome.skipped, nil, "not skipped")
    eq(#f.sent, 2, "sent")
end)

test("without child processes a check answers here", function()
    local f = fixture({ inline = true })
    local answer, outcome
    f.report:upload_position_async("book", position, 0, function(accepted, value)
        answer, outcome = accepted, value
    end, { check = function() return { skipped = "already_in_cloud" } end })
    eq(answer, false, "not accepted")
    eq(outcome and outcome.skipped, "already_in_cloud", "the check's answer")
    eq(#f.sent, 0, "nothing sent")
end)

test("without child processes the upload runs here, as before", function()
    local f = fixture({ inline = true })
    local answer
    f.report:upload_position_async("book", position, 0, function(accepted)
        answer = accepted
    end)
    eq(answer, true, "answered before returning")
    eq(#f.sent, 2, "entered and reported from here")
    eq(f.sent[2] and f.sent[2].elapsed, 0, "no reading time with a position")
end)

print(string.format("read_report_upload_async_spec: %d checks, %d failure(s)", checks, failures))
os.exit(failures == 0 and 0 or 1)
