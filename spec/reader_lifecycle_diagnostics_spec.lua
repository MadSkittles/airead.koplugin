-- The diagnostics log marks each book opened (a WeRead book or another) before anything else
-- runs, so an open whose later steps failed still shows, and each suspend and resume.
package.path = "./?.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    local quiet = { info = function() end, warn = function() end, err = function() end, dbg = function() end }
    quiet.scoped = function() return quiet end
    return quiet
end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["ui/uimanager"] = function() return { scheduleIn = function() end, tickAfterNext = function() end } end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end, T = function(text) return text end, display_error = tostring,
        file_exists = function() return false end, log_error = tostring,
        reader_open_perf = function() return 0 end,
    }
end

local Diagnostics = require("airead.lib.diagnostics")
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
Diagnostics.configure(dir)
local function events()
    local file = io.open(dir .. "/diagnostics.log", "rb")
    local text = file and file:read("*a") or ""
    if file then file:close() end
    local list = {}
    for line in text:gmatch("[^\n]+") do list[#list + 1] = line:match("^%S+ (.*)$") end
    return list
end

local Lifecycle = require("airead.lib.reader_lifecycle")
local book_id
local host = setmetatable({
    _teardownThoughtInterception = function() end,
    _installReaderHighlightTapGuard = function() end,
    detectWeReadBook = function() return book_id end,
    -- A later step fails: the open is in the log all the same.
    settings = { get = function() error("later step failed") end },
    progress_sync = { on_suspend = function() end, on_resume = function() end },
    read_report = { on_suspend = function() end, on_resume = function() end },
}, { __index = Lifecycle })

book_id = "123"
pcall(host.onReaderReady, host)
book_id = nil
pcall(host.onReaderReady, host)
host:onSuspend()
host:onResume()
local list = events()
expect(list[1] == "reader_open kind=weread", tostring(list[1]))
expect(list[2] == "reader_open kind=other", tostring(list[2]))
expect(list[3] == "suspend" and list[4] == "resume", tostring(list[3]) .. " / " .. tostring(list[4]))

-- How long our part of closing a book takes, in milliseconds of KOReader's clock; the close is
-- remembered so the App opened after it can tell how long the whole way back took.
local clock_ms = 1000
package.loaded["ui/time"] = {
    now = function() clock_ms = clock_ms + 5 return clock_ms * 1000 end,
    to_ms = function(fts) return fts / 1000 end,
}
local closed = 0
host.progress_sync.on_close_document = function() end
host.downloader = { cancelPrefetch = function() end }
host._teardownXPointerOverlayPrototype = function() end
host._removeReaderHighlightTapGuard = function() end
host.ui = {}
host.read_report.on_close_document = function() closed = closed + 1 end
host:onCloseDocument()
list = events()
expect(closed == 1 and list[5] == "reader_close ms=5", tostring(list[5]))
-- (The stall check the close starts reads the clock once more: 5 + 5 + 5.)
expect(Diagnostics.since("close", 60000) == 15, "the close remembered")
expect(Diagnostics.since("close", 60000) == nil, "once")

-- Waking, a book opening and a book closing start the check for UI stalls (Diagnostics.watch);
-- going to sleep stops it.
local watched = {}
Diagnostics.watch = function(reason) watched[#watched + 1] = reason end
Diagnostics.unwatch = function() watched[#watched + 1] = "stop" end
host:onSuspend()
host:onResume()
book_id = "123"
pcall(host.onReaderReady, host)
host:onCloseDocument()
expect(table.concat(watched, ",") == "stop,resume,reader_open,reader_close", table.concat(watched, ","))

Diagnostics.configure(nil)
os.execute("rm -rf '" .. dir .. "'")
print(("reader_lifecycle_diagnostics_spec: %d checks"):format(checks))
