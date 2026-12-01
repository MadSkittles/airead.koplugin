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
package.preload["ui/uimanager"] = function() return { scheduleIn = function() end } end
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

Diagnostics.configure(nil)
os.execute("rm -rf '" .. dir .. "'")
print(("reader_lifecycle_diagnostics_spec: %d checks"):format(checks))
