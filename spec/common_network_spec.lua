-- Unit tests for shared network task behavior.

package.path = "./?.lua;" .. package.path

local checks = 0

local function eq(got, want, label)
    checks = checks + 1
    if got ~= want then
        error(string.format("%s: got %s, want %s",
            label, tostring(got), tostring(want)))
    end
end

package.preload["ui/bidi"] = function() return {} end
package.preload["ui/widget/confirmbox"] = function() return {} end
package.preload["ui/widget/infomessage"] = function() return {} end
package.preload["ui/widget/menu"] = function() return {} end
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, callback) callback() end,
    }
end
local online_now = false
local lookups = 0
local link_up = false
package.preload["ui/network/manager"] = function()
    return {
        isOnline = function() lookups = lookups + 1 return online_now end,
        isConnected = function() return link_up end,
    }
end
local probe_usable = false
package.preload["airead.lib.net_probe"] = function()
    return { usable = function() return probe_usable end }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        T = function(text) return text end,
        log_error = tostring,
        display_error = tostring,
        unpack_args = function(args) return unpack(args) end,
    }
end

local Common = require("airead.ui.common")
local offline_notices = 0
local host = setmetatable({
    showOffline = function()
        offline_notices = offline_notices + 1
    end,
}, { __index = Common })

-- The diagnostics log keeps failed or slow online checks (a name lookup on KOReader's own
-- thread: a woken Kindle can wait there for many seconds) and each offline notice shown.
local Diagnostics = require("airead.lib.diagnostics")
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
Diagnostics.configure(dir)

eq(host:runOnlineTask("automatic", function() end, nil, {
    silent_offline = true, task = "progress_pull",
}), false, "silent offline task does not start")
eq(offline_notices, 0, "silent offline task does not show a notice")

eq(host:runOnlineTask("manual", function() end), false,
    "regular offline task does not start")
eq(offline_notices, 1, "regular offline task still shows a notice")

local file = io.open(dir .. "/diagnostics.log", "rb")
local log = file and file:read("*a") or ""
if file then file:close() end
local lines = {}
for line in log:gmatch("[^\n]+") do lines[#lines + 1] = line:match("^%S+ (.*)$") end
eq(lines[1], "online_check result=false seconds=0 task=progress_pull", "a failed check, with its task")
eq(lines[2], "online_check result=false seconds=0", "a check without a task code")
eq(lines[3], "offline_notice", "the notice shown")

-- A task that fails once started: its code and the kind of error (never the text).
online_now = true
host.closeBusy = function() end
host.showNetworkFailure = function() end
eq(host:runOnlineTask("automatic", function() error("Lua state broke at /mnt/us/books/x.epub") end, nil,
    { silent_offline = true, task = "progress_pull" }), true, "the task started")
file = io.open(dir .. "/diagnostics.log", "rb")
log = file and file:read("*a") or ""
if file then file:close() end
eq(log:match("task_failed[^\n]*"), "task_failed kind=error task=progress_pull", "the failure, as codes")
eq(log:find("/mnt/us", 1, true), nil, "no path from the error text")

-- Background work never makes KOReader wait on a name lookup (NetworkMgr:isOnline): the link
-- first, then airead.lib.net_probe, whose lookup runs in a child process.
online_now = false
lookups = 0
local ran = 0
local function work() ran = ran + 1 end
eq(host:runOnlineTask("background", work, nil, { silent_offline = true, background = true }), false,
    "link down: background work does not start")
link_up = true
eq(host:runOnlineTask("background", work, nil, { silent_offline = true, background = true }), false,
    "link up but the network not known usable yet: it does not start")
probe_usable = true
eq(host:runOnlineTask("background", work, nil, { silent_offline = true, background = true }), true,
    "usable: background work starts")
eq(ran, 1, "and runs")
eq(lookups, 0, "no lookup on KOReader's own thread")
eq(offline_notices, 1, "and no offline notice")
-- With a mock server on the LAN there is no name to look up: the link decides.
probe_usable = false
host.settings = { mock_endpoint = "http://127.0.0.1:8765" }
eq(host:runOnlineTask("background", work, nil, { silent_offline = true, background = true }), true,
    "mock server: the link decides")
host.settings = nil
file = io.open(dir .. "/diagnostics.log", "rb")
log = file and file:read("*a") or ""
if file then file:close() end
eq(log:match("online_check background=true result=false[^\n]*") ~= nil, true,
    "a refused background check is logged as such")
Diagnostics.configure(nil)
os.execute("rm -rf '" .. dir .. "'")

print(string.format("common_network_spec: %d checks", checks))
