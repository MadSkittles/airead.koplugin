-- The progress conflict dialog: only its two buttons decide. KOReader's ConfirmBox runs the
-- cancel callback on a tap outside or Back, and ours keeps the KOReader position and uploads
-- it, so a stray tap (even a page-turn tap queued while the cloud progress was fetched) would
-- overwrite a newer position from the phone.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local shown = {}
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_self, args) return args end }
end
package.preload["ui/widget/infomessage"] = function()
    return { new = function(_self, args) return args end }
end
package.preload["ui/uimanager"] = function()
    return { show = function(_self, widget) shown[#shown + 1] = widget end }
end
package.preload["ffi/util"] = function()
    return { template = function(text) return text end }
end
package.preload["airead.lib.i18n"] = function()
    return { tr = function(text) return text end }
end

local Dialog = require("airead.ui.progress_sync_dialog")
local chosen
local context = {
    book_title = "某本书",
    local_position = { percent = 10 },
    remote_position = { percent = 40 },
    use_remote = function() chosen = "remote" end,
    keep_local = function() chosen = "local" end,
}
Dialog.show_choice(context)
local box = shown[#shown]
expect(box and box.ok_callback == context.use_remote and box.cancel_callback == context.keep_local,
    "the two buttons keep their meaning")
expect(box.dismissable == false, "a tap outside or Back does not choose")
expect(box.flush_events_on_show == true, "taps queued while the progress was fetched are dropped")
expect(chosen == nil, "nothing chosen yet")
print(("progress_sync_dialog_spec: %d checks"):format(checks))
