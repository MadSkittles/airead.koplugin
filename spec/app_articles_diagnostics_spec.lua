-- 微信文章: each loaded list part leaves one diagnostics line (which list, the showWx sent, how
-- many articles came, the response's field names, whether more follow, how it went), so an
-- exported log shows what WeRead answered when a list stays empty. No title or account gets in.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end, nextTick = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end

local Diagnostics = require("airead.lib.diagnostics")
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
Diagnostics.configure(dir)
local function lines()
    local file = io.open(dir .. "/diagnostics.log", "rb")
    local text = file and file:read("*a") or ""
    if file then file:close() end
    local out = {}
    for line in text:gmatch("[^\n]+") do out[#out + 1] = line:match("articles_loaded.*") end
    return out, text
end

local App = require("airead.ui.app_controller")
local config = { accountsets = { mpBookGranted = true } }
local replies = {}
local eink = {
    request = function(_self, _method, path)
        if path == "/config" then return config end
        if path == "/mp/list" then return table.remove(replies, 1) end
        error("unexpected " .. path)
    end,
}
local host = setmetatable({
    runOnlineTask = function(_self, _label, task) task() return true end,
    einkClient = function() return eink end,
}, { __index = App })
local function load(kind, state)
    local result
    host:loadAppArticles(kind, state, function(value) result = value end)
    return result
end

-- The empty answer the service gave while a count was sent.
replies = { { lists = {}, synckey = 7 } }
expect(load(0, nil), "loaded")
expect(lines()[1] == "articles_loaded count=0 fields=lists.synckey kind=0 more=false result=ok show_wx=1 stage=first",
    tostring(lines()[1]))

-- Not granted, the 浮窗 list with a next part; titles and accounts are not written.
config = { accountsets = { mpBookGranted = false } }
replies = { { lists = { { reviewId = "r1", idx = 9, title = "标题", account = "账号", key = "k1" },
    { reviewId = "r2", idx = 8, title = "标题二", account = "账号", key = "k2" } }, continueFlag = 1 } }
local state = load(1, nil)
expect(lines()[2] == "articles_loaded count=2 fields=continueFlag.lists kind=1 more=true result=ok show_wx=0 stage=first",
    tostring(lines()[2]))
replies = { { lists = { { reviewId = "r3", idx = 5, title = "标题三", account = "账号", key = "k3" } }, continueFlag = 0 } }
load(1, state)
expect(lines()[3] == "articles_loaded count=1 fields=continueFlag.lists kind=1 more=false result=ok show_wx=0 stage=more",
    tostring(lines()[3]))

-- An answer that is not a list: logged with its field names, then shown as an error.
replies = { { errMsg = "x" } }
load(0, nil)
local all, text = lines()
expect(all[4] == "articles_loaded count=0 fields=errMsg kind=0 result=invalid show_wx=0 stage=first", tostring(all[4]))
expect(not text:find("标题", 1, true) and not text:find("账号", 1, true) and not text:find("r1", 1, true),
    "no title, account or id")

Diagnostics.configure(nil)
os.execute("rm -rf '" .. dir .. "'")
print(("app_articles_diagnostics_spec: %d checks"):format(checks))
