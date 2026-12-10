-- The text follows the 划线想法与笔记 switches: applyAnnotationVisibility enables the overlay only
-- when both the master switch and the book's switch are on; the master toggle (menu, gesture)
-- hides at once, and showing an unmatched document opens the matching guide.

package.path = "./?.lua;" .. package.path

package.preload["airead.lib.annotations"] = function() return {} end
package.preload["airead.lib.content"] = function() return {} end
package.preload["ui/event"] = function()
    return { new = function(_self, name) return { name = name } end }
end
package.preload["airead.lib.logger"] = function()
    return { warn = function() end }
end
package.preload["airead.lib.thought_db"] = function() return {} end

local popup_close_count = 0
package.preload["airead.ui.thought_popup"] = function()
    return { closeVisible = function() popup_close_count = popup_close_count + 1 end }
end
package.preload["airead.ui.thought_popup.popup_config"] = function() return {} end
package.preload["ui/time"] = function() return {} end
package.preload["ui/uimanager"] = function()
    return { setDirty = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        thought_perf = function() end,
    }
end

local Controller = require("airead.ui.annotations_controller")
local Switches = require("airead.ui.annotation_switches")

local checks = 0
local function expect(value, message)
    checks = checks + 1
    if not value then error(message or ("check " .. checks .. " failed")) end
end

local cache = { show_annotations = true }
local rows = {}
local enabled
local guides, flushes = 0, 0
local notice
local bound = true
local host = setmetatable({
    settings = {
        get = function(_self, key)
            if key == "cache" then return cache end
        end,
        set = function(_self, key, value)
            if key == "cache" then cache = value end
        end,
        flush = function() flushes = flushes + 1 end,
    },
    ui = { document = { file = "/books/b/b.epub" } },
    _xpointer_overlay = { setEnabled = function(_self, on) enabled = on end },
    _refreshAnnotationOverlay = function() end,
    detectWeReadBook = function() return nil end,
    _annotationBinding = function() return { book_id = "b" } end,
    _annotationStore = function()
        return {
            get = function(_self, book_id, kind, key) return rows[book_id .. kind .. key] end,
            put = function(_self, book_id, kind, key, value) rows[book_id .. kind .. key] = value end,
        }
    end,
    _cancelUnifiedAnnotationSync = function() end,
    -- Shown again: the automatic work starts; with no WeRead book bound a match is offered
    -- first (true: a question is on screen).
    ensureAnnotationDisplay = function()
        guides = guides + 1
        return not bound
    end,
    showTransientInfo = function(_self, text) notice = text end,
}, { __index = function(_t, key) return Switches[key] or Controller[key] end })

-- Both switches on: the overlay shows.
host:applyAnnotationVisibility()
expect(enabled == true, "both on: the overlay is enabled")

-- This book hidden: the overlay is off although the master switch is on.
host:setBookAnnotationsOn(false)
expect(enabled == false and popup_close_count == 1, "the book's switch hides this book at once")

-- The master toggle hides every book at once, with its toast.
host:setBookAnnotationsOn(true)
expect(enabled == true, "shown again")
host:toggleAnnotationVisibility()
expect(cache.show_annotations == false and enabled == false and notice == "Underlines, thoughts and notes off",
    "master off: hidden, reported")
expect(guides == 1, "hiding starts nothing (the one call was the book shown again)")

-- Master on while this book is hidden: still hidden.
host:setBookAnnotationsOn(false)
notice = nil
host:toggleAnnotationVisibility()
expect(cache.show_annotations == true and enabled == false and notice == "Underlines, thoughts and notes on",
    "master on, book off: still hidden")

-- Shown again with no WeRead book bound: the match question instead of a toast.
host:setBookAnnotationsOn(true)
host:toggleAnnotationVisibility()
bound = false
notice = nil
host:toggleAnnotationVisibility()
expect(cache.show_annotations == true and enabled == true and notice == nil, "unbound: the question, no toast")

print(("annotation_visibility_spec: %d checks"):format(checks))
