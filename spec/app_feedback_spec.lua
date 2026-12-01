-- 问题反馈 (我的 tab): where to report, and 导出诊断信息, which saves the privacy-safe diagnostics
-- log (airead.lib.diagnostics) with the versions and the device into the download folder, as
-- a file the reader can attach.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local shown = {}
package.preload["ui/uimanager"] = function()
    return { show = function(_self, widget) shown[#shown + 1] = widget end }
end
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_self, options) options.kind = "confirm" return options end }
end
package.preload["ui/widget/infomessage"] = function()
    return { new = function(_self, options) options.kind = "info" return options end }
end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        T = function(text, ...)
            local values = { ... }
            return (text:gsub("%%(%d+)", function(index) return tostring(values[tonumber(index)]) end))
        end,
        log_error = tostring, display_error = tostring,
    }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end

local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "/downloads'"))
local Diagnostics = require("airead.lib.diagnostics")
Diagnostics.configure(dir)
Diagnostics.record("http_failed", { api = "e_0", status = 502 })

local App = require("airead.ui.app_controller")
local host = setmetatable({ version = "1.0.1", settings = { cache_dir = dir .. "/downloads" } }, { __index = App })
host:showAppFeedback()
local box = shown[1]
expect(box and box.kind == "confirm", "a dialog with a choice")
expect(box.text:find("https://github.com/MadSkittles/airead.koplugin/issues", 1, true), "where to report")
expect(box.ok_text == "Export diagnostics", tostring(box.ok_text))

box.ok_callback()
local info = shown[2]
local exported = info and info.text:match("\n(.+)$")
expect(info and info.kind == "info" and exported and exported:find(dir .. "/downloads/airead-diagnostics-", 1, true),
    "the saved file's path is shown: " .. tostring(info and info.text))
local file = io.open(exported, "rb")
local text = file and file:read("*a") or ""
if file then file:close() end
expect(text:find("version=1.0.1", 1, true) and text:find("http_failed api=e_0 status=502", 1, true), text)

-- A folder that cannot be written: said so, nothing else happens.
host.settings.cache_dir = dir .. "/missing"
host:showAppFeedback()
shown[3].ok_callback()
expect(shown[4].kind == "info" and shown[4].text:find("^Could not export diagnostics"), tostring(shown[4].text))

Diagnostics.configure(nil)
os.execute("rm -rf '" .. dir .. "'")
print(("app_feedback_spec: %d checks"):format(checks))
