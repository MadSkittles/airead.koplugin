-- Unit tests for airead/lib/reading_time_backfill.lua.
-- Run from the repo root with:
--   luajit spec/reading_time_backfill_spec.lua
package.path = "./?.lua;" .. package.path
local Backfill = require("airead.lib.reading_time_backfill")
local Ledger = require("airead.lib.reading_time_ledger")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function fixture(credit_for, options)
    options = options or {}
    local state = { now = 1795000000, rows = {}, steps = {}, eligible = true, queue = {}, batch = options.batch }
    Ledger.add(state.rows, "b1", 150, state.now - 3600)
    Ledger.add(state.rows, "b2", 30, state.now)
    local runner = Backfill:new{
        storage = {
            load = function() return state.rows end,
            save = function(rows) state.rows = rows; state.saved = (state.saved or 0) + 1 end,
        },
        eligible = function() return state.eligible end,
        batch = function() return state.batch end,
        step = function(book_id, seconds, done)
            state.steps[#state.steps + 1] = { book_id = book_id, seconds = seconds }
            done(credit_for(book_id, seconds, #state.steps))
        end,
        scheduler = {
            scheduleIn = function(_self, delay, callback) state.queue[#state.queue + 1] = { delay = delay, callback = callback } end,
            unschedule = function() state.queue = {} end,
        },
        now = function() return state.now end,
    }
    local function run_next()
        local entry = table.remove(state.queue, 1)
        if entry then state.now = state.now + entry.delay; entry.callback() end
        return entry
    end
    return runner, state, run_next
end

-- One report a minute, at most 60 seconds each, the book with the oldest time first, credited
-- by what WeRead actually counted.
local runner, state, run_next = fixture(function(_book, seconds) return { credited = seconds } end)
runner:start()
run_next()
expect(#state.steps == 1 and state.steps[1].book_id == "b1" and state.steps[1].seconds == 60, "first report: 60 s of b1")
expect(Ledger.seconds(state.rows, "b1") == 90, "credited time leaves the ledger")
expect(state.queue[1] and state.queue[1].delay >= 60, "next report a minute later at the earliest")
run_next(); run_next()
expect(state.steps[3].seconds == 30 and Ledger.seconds(state.rows, "b1") == 0, "last 30 s of b1")
run_next()
expect(state.steps[4].book_id == "b2", "then the next book")
run_next()
expect(#state.queue == 0 and runner:status().pending_seconds == 0, "done: nothing scheduled")

-- Nothing credited (WeRead counted the time elsewhere): retry once, then pause for a while.
runner, state, run_next = fixture(function() return { credited = 0 } end)
runner:start()
run_next()
expect(state.queue[1].delay >= 60 and state.queue[1].delay < 300, "retry soon after one zero")
run_next()
expect(state.queue[1].delay >= 600, "pause after two zeros")
expect(Ledger.seconds(state.rows, "b1") == 150, "nothing taken from the ledger")

-- Errors pause too; credit never exceeds what was sent.
runner, state, run_next = fixture(function(_book, _seconds, n)
    if n == 1 then return { error = "offline" } end
    return { credited = 500 }
end)
runner:start()
run_next()
expect(state.queue[1].delay >= 600, "pause after an error")
run_next()
expect(Ledger.seconds(state.rows, "b1") == 90, "credit capped at the seconds sent")

-- Not now (a WeRead book is being reported, or offline): check again later, send nothing.
runner, state, run_next = fixture(function(_book, seconds) return { credited = seconds } end)
state.eligible = false
runner:start()
run_next()
expect(#state.steps == 0 and #state.queue == 1, "waits while not eligible")
state.eligible = true
run_next()
expect(#state.steps == 1, "reports once eligible")

-- With the e-ink client (batch): a book's whole backlog goes in one report, the next book soon after.
runner, state, run_next = fixture(function(_book, seconds) return { credited = seconds } end, { batch = true })
runner:start()
run_next()
expect(#state.steps == 1 and state.steps[1].book_id == "b1" and state.steps[1].seconds == 150, "whole backlog at once")
expect(Ledger.seconds(state.rows, "b1") == 0, "all of it credited")
expect(state.queue[1] and state.queue[1].delay < 60, "next book soon")
run_next()
expect(state.steps[2].book_id == "b2" and state.steps[2].seconds == 30, "then the next book")
-- The e-ink token had expired and was renewed meanwhile: try again soon, not after a pause.
runner, state, run_next = fixture(function(_book, seconds, n)
    if n == 1 then return { error = "e-ink authorization expired", renewed = true } end
    return { credited = seconds }
end, { batch = true })
runner:start()
run_next()
expect(state.queue[1] and state.queue[1].delay < 60, "retry soon after a renewal")
run_next()
expect(Ledger.seconds(state.rows, "b1") == 0, "sent on the retry")
-- ...but only once in a row: a token that keeps expiring pauses like any error.
runner, state, run_next = fixture(function() return { error = "e-ink authorization expired", renewed = true } end,
    { batch = true })
runner:start()
run_next()
run_next()
expect(state.queue[1] and state.queue[1].delay >= 600, "pause when the renewal does not help")
-- Without the e-ink client any more (revoked): back to a minute at a time.
runner, state, run_next = fixture(function(_book, seconds) return { credited = seconds } end, { batch = true })
state.batch = false
runner:start()
run_next()
expect(state.steps[1].seconds == 60, "web reports again")

-- Two runners (two plugin instances): only the newest one reports.
local old = fixture(function(_book, seconds) return { credited = seconds } end)
local newer, newer_state, newer_next = fixture(function(_book, seconds) return { credited = seconds } end)
old:start()
newer:start()
expect(old:status().active == false and newer:status().active == true, "newest runner owns the backfill")
newer_next()
expect(#newer_state.steps == 1, "newest runner reports")
print(("reading_time_backfill_spec: %d checks"):format(checks))
