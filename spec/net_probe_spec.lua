-- airead.lib.net_probe: background work asks whether the network can be used without KOReader
-- waiting on a name lookup. On a Kindle woken where its Wi-Fi is gone, the interface keeps its old
-- address for a while and NetworkMgr:isOnline() (a lookup on the UI thread) froze the reader for
-- many seconds. The lookup now runs in a child process; until it answers, background work counts
-- as offline, and when it answers "usable" the work that was refused meanwhile resumes.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local NetProbe = require("airead.lib.net_probe")

local clock = 0
local scheduled = {}
local scheduler = {
    scheduleIn = function(_self, delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn } end,
}
local function run_scheduled()
    local list = scheduled
    scheduled = {}
    for _i, entry in ipairs(list) do entry.fn() end
end
local jobs = {}
local runner = {
    start = function(task)
        local job = { task = task, finished = false }
        jobs[#jobs + 1] = job
        return job
    end,
    done = function(job) return job.finished end,
    result = function(job) return job.answer end,
    stop = function(job) job.stopped = true end,
}
local function now() return clock end
local resumed = 0
NetProbe.configure{ runner = runner, scheduler = scheduler, now = now }
NetProbe.set_listener(function() resumed = resumed + 1 end)

-- Nothing known yet: not usable, and one lookup starts (one at a time).
expect(NetProbe.usable() == false and #jobs == 1, "a lookup starts")
expect(NetProbe.usable() == false and #jobs == 1, "only one lookup at a time")
expect(type(jobs[1].task) == "function", "the child process gets the lookup")

-- It answers: usable, and the work refused meanwhile resumes once.
jobs[1].finished, jobs[1].answer = true, true
run_scheduled()
expect(NetProbe.usable() == true and resumed == 1 and #jobs == 1, "usable; the waiting work resumes")
expect(NetProbe.usable() == true and resumed == 1, "nothing resumes again while usable")

-- A success is trusted for a while, then checked again.
clock = clock + NetProbe.OK_SECONDS
expect(NetProbe.usable() == false and #jobs == 2, "checked again after a while")
jobs[2].finished, jobs[2].answer = true, true
run_scheduled()
expect(NetProbe.usable() == true and resumed == 2, "the work refused meanwhile resumes")

-- A failure: not usable, no new lookup for FAIL_SECONDS, nothing resumes.
NetProbe.invalidate()
expect(NetProbe.usable() == false and #jobs == 3, "forgotten: a new lookup")
jobs[3].finished, jobs[3].answer = true, false
run_scheduled()
expect(NetProbe.usable() == false and #jobs == 3 and resumed == 2, "failed: not usable, no new lookup yet")
clock = clock + NetProbe.FAIL_SECONDS
expect(NetProbe.usable() == false and #jobs == 4, "asked again later")

-- A lookup that hangs (the resolver waiting on a network that is gone) is stopped: a failure.
clock = clock + NetProbe.TIMEOUT_SECONDS
run_scheduled()
expect(jobs[4].stopped == true and NetProbe.usable() == false and #jobs == 4, "a hanging lookup is stopped")

-- Suspend and resume forget the answer and stop a running lookup; its late answer is ignored.
clock = clock + NetProbe.FAIL_SECONDS
NetProbe.usable()
expect(#jobs == 5, "a fifth lookup")
NetProbe.invalidate()
expect(jobs[5].stopped == true, "a running lookup stops when the answer is forgotten")
jobs[5].finished, jobs[5].answer = true, true
run_scheduled()
expect(NetProbe.usable() == false and #jobs == 6, "the stopped lookup's answer is ignored; a new one starts")

-- Without child processes (Android, or a fork that fails) the caller's link check decides.
NetProbe.configure{ runner = false, scheduler = scheduler, now = now }
expect(NetProbe.usable() == true, "no child processes: the link check decides")
NetProbe.configure{ runner = { start = function() return nil end }, scheduler = scheduler, now = now }
expect(NetProbe.usable() == true, "a lookup that cannot start: the link check decides")

-- Resetting the resolver (so the next lookup reads the current network settings) never fails.
expect(type(NetProbe.reset_resolver()) == "boolean", "resolver reset")

-- The diagnostics log keeps each lookup: usable or not and how long it took (a timeout said so):
-- after waking, it shows when the network became usable.
local Diagnostics = require("airead.lib.diagnostics")
local probes = {}
Diagnostics.record = function(event, fields) if event == "net_probe" then probes[#probes + 1] = fields end end
NetProbe.configure{ runner = runner, scheduler = scheduler, now = now }
scheduled = {}
NetProbe.usable()
clock = clock + 3
jobs[#jobs].finished, jobs[#jobs].answer = true, true
run_scheduled()
expect(#probes == 1 and probes[1].result == true and probes[1].seconds == 3, "a lookup that answered")
NetProbe.invalidate()
NetProbe.usable()
clock = clock + NetProbe.TIMEOUT_SECONDS
run_scheduled()
expect(#probes == 2 and probes[2].result == false and probes[2].reason == "timeout"
    and probes[2].seconds == NetProbe.TIMEOUT_SECONDS, "a lookup that timed out")

print(("net_probe_spec: %d checks"):format(checks))
