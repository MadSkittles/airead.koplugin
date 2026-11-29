--[[--
Report reading time recorded offline (airead.lib.reading_time_ledger), once back online.

WeRead credits at most 60 seconds per report, and no more than the time since the previous
credited report (verified with scripts/verify_read_time.py), so the backlog goes out as one
report of up to 60 seconds a minute, only while nothing else is reported (eligible()), and
each report's credit is what WeRead's own reading time for the book grew by.

With the e-ink client (batch() → true) a book's whole backlog goes out in one report
(airead.lib.eink_readtime, hour buckets), and the next book follows a few seconds later.

Callbacks: storage { load() → rows, save(rows) }; eligible() → bool; batch() → bool (optional);
step(book_id, seconds, done) sends one report and calls done{ credited = seconds counted | error = text }.
]]

local Ledger = require("airead.lib.reading_time_ledger")

local Backfill = {}
Backfill.__index = Backfill

local FIRST_CHECK_SECONDS = 20
local STEP_SECONDS = 65
local BATCH_STEP_SECONDS = 5
local RETRY_SECONDS = 2 * 60
local PAUSE_SECONDS = 10 * 60
local MAX_REPORT_SECONDS = 60

-- Plugin instances come and go with KOReader's file manager and readers; only the newest
-- runner reports.
local owner = { token = nil }

function Backfill:new(options)
    options = options or {}
    assert(options.storage and options.eligible and options.step and options.scheduler,
        "backfill needs storage, eligible, step and scheduler")
    return setmetatable({
        storage = options.storage,
        eligible = options.eligible,
        batch = options.batch or function() return false end,
        step = options.step,
        scheduler = options.scheduler,
        now = options.now or os.time,
        zero_streak = 0,
        state = "idle",
    }, self)
end

function Backfill:_load()
    local ok, rows = pcall(self.storage.load)
    return ok and type(rows) == "table" and rows or {}
end

function Backfill:_later(seconds)
    if owner.token ~= self.token then return end
    if self.task then self.scheduler:unschedule(self.task) end
    local token = self.token
    self.task = function()
        self.task = nil
        if owner.token == token then self:_tick() end
    end
    self.scheduler:scheduleIn(seconds, self.task)
end

--- Start (or restart, e.g. after new offline time was recorded) reporting the backlog.
function Backfill:start()
    self.token = {}
    owner.token = self.token
    self.state = "waiting"
    self:_later(FIRST_CHECK_SECONDS)
end

function Backfill:stop()
    if owner.token == self.token then owner.token = nil end
    if self.task then self.scheduler:unschedule(self.task) end
    self.task = nil
    self.state = "stopped"
end

function Backfill:status()
    local rows = self:_load()
    return {
        active = owner.token ~= nil and owner.token == self.token,
        state = self.state,
        pending_seconds = Ledger.total(rows),
        books = #Ledger.pending(rows),
    }
end

function Backfill:_tick()
    if self.sending then return end
    if not self.eligible() then
        self.state = "waiting"
        return self:_later(STEP_SECONDS)
    end
    local rows = self:_load()
    Ledger.prune(rows, self.now())
    local entry = Ledger.pending(rows)[1]
    if not entry then
        self.state = "done"
        return
    end
    local batch = self.batch() == true
    local seconds = batch and entry.seconds or math.min(MAX_REPORT_SECONDS, entry.seconds)
    local token = self.token
    self.sending, self.state = true, "sending"
    self.step(entry.book_id, seconds, function(result)
        self.sending = false
        if owner.token ~= token then return end
        result = type(result) == "table" and result or { error = "no result" }
        local credited = math.max(0, math.min(seconds, math.floor(tonumber(result.credited) or 0)))
        if credited > 0 then
            -- Reload: time may have been recorded while the report was out.
            local fresh = self:_load()
            Ledger.credit(fresh, entry.book_id, credited)
            pcall(self.storage.save, fresh)
            self.zero_streak = 0
            self.retried_after_renewal = false
            self.state = "waiting"
            return self:_later(batch and BATCH_STEP_SECONDS or STEP_SECONDS)
        end
        self.last_error = result.error
        if result.renewed and not self.retried_after_renewal then
            -- The credentials had expired and were renewed meanwhile: try again soon (once).
            self.retried_after_renewal = true
            self.state = "waiting"
            return self:_later(BATCH_STEP_SECONDS)
        end
        self.retried_after_renewal = false
        self.zero_streak = self.zero_streak + 1
        self.state = result.error and "error" or "waiting"
        if result.error or self.zero_streak >= 2 then
            self.zero_streak = 0
            return self:_later(PAUSE_SECONDS)
        end
        return self:_later(RETRY_SECONDS)
    end)
end

return Backfill
