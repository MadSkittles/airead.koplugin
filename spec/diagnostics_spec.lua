-- A privacy-safe diagnostics log for problem reports (airead.lib.diagnostics), as 觅阅 keeps
-- one: what the plugin did and how it went, never what was read or who read it. Only listed
-- fields, and only numbers, true/false or short codes; at most 256 KB with one older file;
-- exported (with versions and device) to a file the reader can attach.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "/out'"))
local function read(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

local Diagnostics = require("airead.lib.diagnostics")

-- Not configured: nothing is written anywhere.
Diagnostics.configure(nil)
Diagnostics.record("http_failed", { api = "e_0" })

Diagnostics.configure(dir)
Diagnostics.record("http_failed", { api = "e_0", status = 502, errcode = -2012, kind = "server", ms = 812.5 }, 1796095534)
local text = read(dir .. "/diagnostics.log")
expect(text == "2026-12-01T03:25:34Z http_failed api=e_0 errcode=-2012 kind=server ms=812.5 status=502\n",
    tostring(text))

-- Only listed fields, only short codes: titles, notes, URLs and names never get in.
Diagnostics.record("http_failed", {
    api = "https://weread.qq.com/web/book/info?bookId=1",  -- not a short code
    title = "山谷来信",                                     -- not a listed field
    reason = "山谷来信",                                    -- listed, but not a short code
    status = 401,
    secret = "wr_skey",
}, 1796095535)
local last = read(dir .. "/diagnostics.log"):match("([^\n]+)\n$")
expect(last == "2026-12-01T03:25:35Z http_failed status=401", last)
Diagnostics.record("bad event name!", { status = 1 })
expect(not read(dir .. "/diagnostics.log"):find("bad event", 1, true), "event names are codes too")

-- At most MAX_BYTES, then one older file is kept.
Diagnostics.MAX_BYTES = 200
for index = 1, 6 do Diagnostics.record("download_done", { chapters = index, seconds = 30 }, 1796095600) end
local current, older = read(dir .. "/diagnostics.log"), read(dir .. "/diagnostics.log.1")
expect(#current <= 200 and older and #older <= 200, "rotated: " .. #current .. " / " .. tostring(older and #older))
expect(current:find("chapters=6", 1, true), "the newest line in the current file")

-- Export: versions and device first, then the older and the current file, as one text file.
local path = Diagnostics.export(dir .. "/out", { version = "1.0.1", koreader = "v2026.07.1", device = "Kindle" },
    1796095700)
local exported = read(path)
expect(path == dir .. "/out/airead-diagnostics-20261201-032820.txt", tostring(path))
expect(exported:find("^airead diagnostics\n") and exported:find("device=Kindle", 1, true)
    and exported:find("koreader=v2026.07.1", 1, true) and exported:find("version=1.0.1", 1, true), exported)
expect(exported:find(older, 1, true) < exported:find(current, 1, true), "older lines first")

-- The environment for the start line and the export's header: versions, device, free memory.
package.preload["version"] = function()
    return { getCurrentRevision = function() return "v2026.07.1" end }
end
package.preload["device"] = function() return { model = "KindlePaperWhite5" } end
local env = Diagnostics.environment("1.0.1",
    "MemTotal:        512000 kB\nMemFree:          20000 kB\nMemAvailable:     98765 kB\n")
expect(env.version == "1.0.1" and env.koreader == "v2026.07.1" and env.device == "KindlePaperWhite5"
    and env.memory_kb == 98765, "environment")
expect(Diagnostics.environment("1.0.1", "MemFree: 100 kB\nCached: 50 kB\n").memory_kb == 150,
    "older kernels: free plus cache")
expect(Diagnostics.environment("1.0.1", "").memory_kb == nil, "unknown memory left out")

-- Where it runs: the platform, from KOReader's device.
package.loaded["device"] = nil
package.preload["device"] = function()
    return { model = "Phone", isAndroid = function() return true end, isKindle = function() return false end }
end
expect(Diagnostics.environment("1.0.1", "").platform == "android", "platform")
package.loaded["device"] = nil
package.preload["device"] = function()
    return { model = "KindlePaperWhite5", isAndroid = function() return false end, isKindle = function() return true end }
end
expect(Diagnostics.environment("1.0.1", "").platform == "kindle", "platform: Kindle")

-- The install's picture (where it runs, whether background work can use child processes, the
-- kind of login, the switches that change what runs) and what waits at export time: codes only.
Diagnostics.MAX_BYTES = 256 * 1024
os.remove(dir .. "/diagnostics.log")
os.remove(dir .. "/diagnostics.log.1")
Diagnostics.record("plugin_start", { platform = "android", fork = false, login = "eink", sync_open = true,
    sync_close = true, report = "manual", prefetch = 10, open_on_start = false, auto_update = true,
    channel = "pre-release", annotations = true }, 1796095800)
local start_line = read(dir .. "/diagnostics.log")
expect(start_line == "2026-12-01T03:30:00Z plugin_start annotations=true auto_update=true channel=pre-release"
    .. " fork=false login=eink open_on_start=false platform=android prefetch=10 report=manual sync_close=true"
    .. " sync_open=true\n", start_line)
local header = read(Diagnostics.export(dir .. "/out",
    { pending_writes = 2, pending_progress = 1, backlog = 3, rate_limited_s = 120 }, 1796095900))
expect(header:find("pending_writes=2", 1, true) and header:find("pending_progress=1", 1, true)
    and header:find("backlog=3", 1, true) and header:find("rate_limited_s=120", 1, true), header)

-- UI stalls: after a moment when freezes happen (waking, the network back, the App or a book
-- opening), KOReader's loop is checked every half second for two minutes. A check two seconds or
-- more late is a stall, named after what ran on KOReader's own thread meanwhile (begin/finish).
expect(Diagnostics.in_main_process(), "this is KOReader's own process")
local clock, queue = 0, {}
local real_now_ms = Diagnostics.now_ms
Diagnostics.now_ms = function() return clock end
Diagnostics.set_scheduler({ scheduleIn = function(_self, seconds, fn)
    queue[#queue + 1] = { at = clock + seconds * 1000, fn = fn }
end })
local function run_due()
    local due = table.remove(queue, 1)
    if due then
        clock = math.max(clock, due.at)
        due.fn()
    end
    return due ~= nil
end
local function last_line() return read(dir .. "/diagnostics.log"):match("([^\n]+)\n$") end
os.remove(dir .. "/diagnostics.log")
Diagnostics.watch("resume")
run_due()
expect(read(dir .. "/diagnostics.log") == nil, "on time: nothing")
-- A request of 24 s on KOReader's own thread.
local request = Diagnostics.begin("shelf.sync")
clock = clock + 24000
expect(Diagnostics.finish(request) == 24000, "finish gives the milliseconds")
run_due()
expect(last_line():find(" ui_stall ms=23500 reason=resume task=shelf.sync$"), tostring(last_line()))
-- Stalled with nothing of ours running: no task.
clock = clock + 5000
run_due()
expect(last_line():find(" ui_stall ms=4500 reason=resume$"), tostring(last_line()))
-- Asleep without a Suspend event (ten minutes or more): not a stall.
clock = clock + 11 * 60 * 1000
run_due()
expect(last_line():find("ms=4500", 1, true), "a sleep is not a stall")
-- Suspended: the checks stop.
Diagnostics.unwatch()
clock = clock + 30000
run_due()
expect(last_line():find("ms=4500", 1, true) and #queue == 0, "no checks while suspended")
-- The window ends after two minutes: nothing keeps running.
Diagnostics.watch("network")
while run_due() do end
expect(clock >= Diagnostics.WATCH_SECONDS * 1000 and #queue == 0, "the checks stop after the window")
Diagnostics.now_ms = real_now_ms
Diagnostics.set_scheduler(nil)

os.execute("rm -rf '" .. dir .. "'")
print(("diagnostics_spec: %d checks"):format(checks))
