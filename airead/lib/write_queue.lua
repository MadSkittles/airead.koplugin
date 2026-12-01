--[[--
Offline-capable queue of WeRead writes (划线, 想法, 点赞, 评论...), persisted per book in
the annotation store (kind "write") so writes made offline are sent later.

op = { id, type, payload, local_id, created, seq, attempts, last_error }
flush(book_id, send) sends ops in order; send(op) returns the server response or raises
on network errors. Responses are classified by airead.lib.app.write_model:
  success   -> op removed, reported in `done`
  captcha   -> stop (-2041: WeRead wants a captcha; stop every write)
  session   -> stop (session could not be renewed)
  network   -> stop, retry later
  rejected  -> attempts + 1; dropped and reported in `failed` after MAX_ATTEMPTS
]]

local WriteModel = require("airead.lib.app.write_model")

local KIND = "write"
local MAX_ATTEMPTS = 3

local WriteQueue = {}
WriteQueue.__index = WriteQueue

--- store: airead.lib.annotation_store instance; clock: optional time function.
function WriteQueue:new(store, clock)
    return setmetatable({ store = store, clock = clock or os.time, counter = 0 }, self)
end

function WriteQueue:enqueue(book_id, op)
    self.counter = self.counter + 1
    op.created = op.created or self.clock()
    op.seq = op.seq or self.counter
    op.id = op.id or string.format("%d-%04d-%04d", op.created, op.seq, math.random(0, 9999))
    op.attempts = op.attempts or 0
    self.store:put(tostring(book_id), KIND, op.id, op)
    return op.id
end

--- Pending ops of a book, oldest first.
function WriteQueue:pending(book_id)
    local list = {}
    for _key, op in pairs(self.store:list(tostring(book_id), KIND) or {}) do list[#list + 1] = op end
    table.sort(list, function(a, b)
        if a.created ~= b.created then return (a.created or 0) < (b.created or 0) end
        if a.seq ~= b.seq then return (a.seq or 0) < (b.seq or 0) end
        return tostring(a.id) < tostring(b.id)
    end)
    return list
end

function WriteQueue:remove(book_id, id)
    self.store:write(tostring(book_id), { { kind = KIND, key = id } })
end

--- Change a queued op in place: mutate(op) edits it.
function WriteQueue:update(book_id, id, mutate)
    for _i, op in ipairs(self:pending(book_id)) do
        if op.id == id then
            mutate(op)
            self.store:put(tostring(book_id), KIND, op.id, op)
            return op
        end
    end
end

local never_left = require("airead.lib.net_errors").never_left
local Diagnostics = require("airead.lib.diagnostics")

-- A flush that did something leaves a line in the diagnostics log: counts and why it stopped.
local function logged(report)
    if #report.done > 0 or #report.failed > 0 or report.stopped then
        Diagnostics.record("writes_flushed",
            { done = #report.done, failed = #report.failed, reason = report.stopped })
    end
    return report
end

--- Send pending ops in order. Returns { done = { { op, response } }, failed = { op }, stopped }.
-- verify(op), optional: for an op that may already be on WeRead (its answer was lost), the
-- cloud's copy as a response table, nil when it is not there; it may raise (network).
function WriteQueue:flush(book_id, send, verify)
    local report = { done = {}, failed = {} }
    for _i, op in ipairs(self:pending(book_id)) do
        local ok, response, verdict
        if op.uncertain and verify then
            local asked, found = pcall(verify, op)
            if not asked then
                report.stopped = "network"
                return logged(report)
            end
            if found then ok, response = true, found end
        end
        if not ok then
            ok, response = pcall(send, op)
            if not ok and not never_left(response) then
                -- The answer may have been lost after sending: ask the cloud before trying again.
                op.uncertain = true
                self.store:put(tostring(book_id), KIND, op.id, op)
            end
        end
        verdict = "network"
        if ok then verdict = WriteModel.classify(response) end -- nil = success
        if not verdict then
            self:remove(book_id, op.id)
            report.done[#report.done + 1] = { op = op, response = response }
        elseif verdict == "rejected" then
            op.attempts = (op.attempts or 0) + 1
            op.last_error = type(response) == "table" and tostring(response.errMsg or response.errCode) or tostring(response)
            if op.attempts >= MAX_ATTEMPTS then
                self:remove(book_id, op.id)
                report.failed[#report.failed + 1] = op
            else
                self.store:put(tostring(book_id), KIND, op.id, op)
            end
        else
            report.stopped = verdict
            return logged(report)
        end
    end
    return logged(report)
end

return WriteQueue
