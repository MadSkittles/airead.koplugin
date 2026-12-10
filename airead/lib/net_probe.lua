--[[--
Whether background work can use the network, found out without KOReader waiting.

NetworkMgr:isOnline() looks a host name up on the UI thread. On a Kindle woken where its Wi-Fi is
gone, the interface keeps its old address for a while, so the link looks connected and the lookup
waits for the resolver's timeouts: the reader froze for many seconds, once per background task.
Background work asks NetProbe.usable() instead: a recent answer of a lookup made in a child
process, or false while a new one runs (it is started then). When a lookup answers "usable", the
work refused meanwhile is resumed through the listener. 觅阅 MiuRead keeps the same rule: never
isOnline() on lifecycle paths, and the resolver is reset on resume (NetProbe.reset_resolver).
]]

local NetProbe = {
    HOST = "weread.qq.com",
    OK_SECONDS = 300,     -- a success is trusted this long (callers check the link first)
    FAIL_SECONDS = 30,    -- after a failure, no new lookup before this
    TIMEOUT_SECONDS = 10, -- a lookup still running then is stopped and counts as a failure
    POLL_SECONDS = 0.5,
}

local Diagnostics = require("airead.lib.diagnostics")

local state = {}
local deps = {}
local listener

--- Make the resolver read the current network settings again (glibc keeps them across suspend
-- and fork). false where that is not available.
function NetProbe.reset_resolver()
    local ok, ffi = pcall(require, "ffi")
    if not ok then return false end
    pcall(ffi.cdef, "int __res_init(void);")
    local called, result = pcall(function() return ffi.C.__res_init() end)
    return called and result == 0
end

local function lookup()
    NetProbe.reset_resolver()
    local ok, socket = pcall(require, "socket")
    if not ok then return false end
    return socket.dns.toip(NetProbe.HOST) ~= nil
end

-- Android too (KOReader forks there as well); where no child can start, the link check decides.
local function default_runner()
    local ok, FFIUtil = pcall(require, "ffi/util")
    if not ok or type(FFIUtil.runInSubProcess) ~= "function" then return nil end
    local ffi = require("ffi")
    require("ffi/posix_h")
    return {
        start = function(task)
            local pid, fd = FFIUtil.runInSubProcess(function(_pid, write_fd)
                FFIUtil.writeToFD(write_fd, task() and "1" or "0", true)
            end, true)
            if not pid then return nil end
            return { pid = pid, fd = fd }
        end,
        done = function(job) return FFIUtil.isSubProcessDone(job.pid) end,
        result = function(job)
            local data = job.fd and FFIUtil.readAllFromFD(job.fd) or ""
            job.fd = nil
            return data == "1"
        end,
        stop = function(job)
            FFIUtil.terminateSubProcess(job.pid)
            if job.fd then ffi.C.close(job.fd) job.fd = nil end
            -- The killed child still has to be collected.
            local tries = 0
            local function reap()
                tries = tries + 1
                if not FFIUtil.isSubProcessDone(job.pid) and tries < 30 then
                    deps.scheduler:scheduleIn(1, reap)
                end
            end
            reap()
        end,
    }
end

--- Tests: { runner = { start(task), done(job), result(job), stop(job) } | false, scheduler, now }.
function NetProbe.configure(options)
    options = options or {}
    if state.job and deps.runner then pcall(deps.runner.stop, state.job.handle) end
    state = { refused = state.refused }
    if options.runner == false then
        deps.runner = nil
    else
        deps.runner = options.runner or default_runner()
    end
    deps.scheduler = options.scheduler or require("ui/uimanager")
    deps.now = options.now or os.time
end

--- fn() runs each time a lookup finds the network usable after background work was refused.
function NetProbe.set_listener(fn)
    listener = fn
end

local function finish(usable)
    state.result, state.at = usable, deps.now()
    if usable and state.refused then
        state.refused = false
        if listener then pcall(listener) end
    end
end

-- Each lookup goes to the diagnostics log: usable or not, its seconds, and a timeout.
local function record(usable, job, reason)
    Diagnostics.record("net_probe", { result = usable, seconds = deps.now() - job.started, reason = reason })
end

local function poll(job)
    if state.job ~= job then return end
    if deps.runner.done(job.handle) then
        state.job = nil
        local ok, usable = pcall(deps.runner.result, job.handle)
        record(ok and usable == true, job)
        finish(ok and usable == true)
    elseif deps.now() - job.started >= NetProbe.TIMEOUT_SECONDS then
        state.job = nil
        pcall(deps.runner.stop, job.handle)
        record(false, job, "timeout")
        finish(false)
    else
        deps.scheduler:scheduleIn(NetProbe.POLL_SECONDS, function() poll(job) end)
    end
end

--- Start a lookup in a child process unless one runs. false when none can start.
local function start()
    if state.job then return true end
    local ok, handle = pcall(deps.runner.start, lookup)
    if not ok or not handle then return false end
    local job = { handle = handle, started = deps.now() }
    state.job = job
    deps.scheduler:scheduleIn(NetProbe.POLL_SECONDS, function() poll(job) end)
    return true
end

--- Whether background work may use the network now (call it after the link check). Never waits:
-- while no recent answer is known, a lookup starts and the answer is false. true where no child
-- process can look up (the link check decides there).
function NetProbe.usable()
    if not deps.scheduler then NetProbe.configure() end
    if not deps.runner then return true end
    local now = deps.now()
    if state.result == true and now - state.at < NetProbe.OK_SECONDS then return true end
    if state.result == false and now - state.at < NetProbe.FAIL_SECONDS then
        state.refused = true
        return false
    end
    if not start() then return true end
    state.refused = true
    return false
end

--- Forget the answer and stop a running lookup (the network may have changed: suspend, resume,
-- KOReader saw the Wi-Fi connect).
function NetProbe.invalidate()
    if state.job and deps.runner then pcall(deps.runner.stop, state.job.handle) end
    state.job, state.result, state.at = nil, nil, nil
end

return NetProbe
