-- Progress sync messages. Nothing is asked any more (silent sync): after the reader followed the
-- cloud position a toast says where to, and a tap on it goes back (撤回).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local shown = {}
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_self, args) args.kind = "confirm" return args end }
end
package.preload["ui/widget/infomessage"] = function()
    return { new = function(_self, args) args.kind = "info" return args end }
end
package.preload["ui/uimanager"] = function()
    return { show = function(_self, widget) shown[#shown + 1] = widget end }
end
package.preload["ffi/util"] = function()
    return { template = function(text, ...)
        local values = { ... }
        return (text:gsub("%%(%d)", function(n) return tostring(values[tonumber(n)]) end))
    end }
end
package.preload["airead.lib.i18n"] = function()
    return { tr = function(text) return text end }
end
local toasts = {}
package.preload["airead.ui.undo_toast"] = function()
    return { new = function(_self, args)
        args.show = function(toast) toasts[#toasts + 1] = toast return toast end
        return args
    end }
end

local Dialog = require("airead.ui.progress_sync_dialog")
expect(Dialog.show_choice == nil, "no conflict dialog")

local undone = 0
Dialog.notify("remote_applied_undo", { title = "第三章 山间来信", position = { percent = 50 },
    undo = function() undone = undone + 1 end })
local toast = toasts[1]
expect(toast and toast.text == "Synced to: 第三章 山间来信 · Tap to undo", tostring(toast and toast.text))
toast.on_undo()
expect(undone == 1, "the toast undoes")
expect(#shown == 0, "no dialog or message box")

-- Without a chapter title the percent says where.
Dialog.notify("remote_applied_undo", { position = { percent = 42.4 }, undo = function() end })
expect(toasts[2].text == "Synced to: 42% · Tap to undo", toasts[2].text)
print(("progress_sync_dialog_spec: %d checks"):format(checks))
