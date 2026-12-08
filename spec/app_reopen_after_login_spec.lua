-- After a login (the account changed) the App, if it showed, comes back fresh on the same tab:
-- logging in from 书架 or 我的 no longer leaves the reader on KOReader's file manager. While a book
-- is open it comes back when the book closes, without the pages of the previous account.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end,
        nextTick = function(_self, fn) fn() end }
end
package.preload["airead.ui.app.widgets"] = function() return { toast = function() end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end

local App = require("airead.ui.app_controller")

local opened = {}
local host = setmetatable({
    ui = {},
    openAiReadApp = function(_self, tab) opened[#opened + 1] = tab end,
}, { __index = App })

host:reopenAiReadAppFresh("me")
expect(opened[1] == "me", "the App comes back on its tab")

-- A book is open: the App comes back when it closes (fresh, no pages of the previous account).
host.ui = { document = {} }
host:reopenAiReadAppFresh("shelf")
expect(#opened == 1, "not over the book")
host.ui = {}
host:reopenAiReadApp()
expect(opened[2] == "shelf" and host.app_shell == nil, "back on 书架 once the book closed")

-- The App did not show: nothing comes back.
host:reopenAiReadAppFresh(nil)
host:reopenAiReadApp()
expect(#opened == 2, "nothing to bring back")

print(("app_reopen_after_login_spec: %d checks"):format(checks))
