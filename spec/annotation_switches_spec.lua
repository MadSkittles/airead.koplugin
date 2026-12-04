-- airead.ui.annotation_switches: the master switch (划线想法与笔记, cache.show_annotations) and
-- each book's switch (本书划线想法与笔记, meta/hidden in the book's annotation store) decide
-- whether underlines, thoughts and notes show; a change applies at once.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local popups_closed = 0
package.preload["airead.ui.thought_popup"] = function()
    return { closeVisible = function() popups_closed = popups_closed + 1 end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end }
end

local Switches = require("airead.ui.annotation_switches")

local rows = {}
local store = {
    get = function(_self, book_id, kind, key) return rows[book_id .. "/" .. kind .. "/" .. key] end,
    put = function(_self, book_id, kind, key, value) rows[book_id .. "/" .. kind .. "/" .. key] = value end,
}
local cache = { show_annotations = true }
local flushes, applied, cancelled, guides, bindings = 0, 0, 0, 0, 0
local binding = { book_id = "b1" }
local toasts = {}
local host = setmetatable({
    settings = {
        get = function(_self, key, default) if key == "cache" then return cache end return default end,
        set = function(_self, key, value) if key == "cache" then cache = value end end,
        flush = function() flushes = flushes + 1 end,
    },
    ui = { document = { file = "/books/b1/book.epub" } },
    _annotationBinding = function() bindings = bindings + 1 return binding end,
    _annotationStore = function() return store end,
    applyAnnotationVisibility = function() applied = applied + 1 end,
    _cancelUnifiedAnnotationSync = function() cancelled = cancelled + 1 end,
    -- Shown again: the automatic work starts; a document bound to no WeRead book is offered a
    -- match first (the "guide").
    ensureAnnotationDisplay = function() guides = guides + 1 return binding == nil end,
    showTransientInfo = function(_self, text) toasts[#toasts + 1] = text end,
}, { __index = Switches })

-- Both on by default.
expect(host:annotationsMasterOn() and host:bookAnnotationsOn() and host:annotationsShown(), "on by default")

-- The book's switch off: kept in the book's store, hidden at once, popup closed, work stopped.
local shown, guided = host:setBookAnnotationsOn(false)
expect(rows["b1/meta/hidden"] == true and shown == false and not guided, "the book's switch is stored")
expect(not host:annotationsShown() and host:annotationsMasterOn(), "hidden for this book only")
expect(popups_closed == 1 and cancelled == 1 and applied == 1, "popup closed, downloads stopped, text updated")

-- On again: the row goes away and the automatic work starts (no question for a bound book).
shown, guided = host:setBookAnnotationsOn(true)
expect(rows["b1/meta/hidden"] == nil and shown == true and guided == false and guides == 1,
    "the row goes away, the automatic work starts")

-- The master switch off hides every book, whatever the book's switch says.
shown = host:setAnnotationsMasterOn(false)
expect(cache.show_annotations == false and flushes == 1 and shown == false and not host:annotationsShown(),
    "master off saved and applied")
expect(host:bookAnnotationsOn(), "the book's own switch is kept")

-- The book's switch cannot be changed while the master is off.
local refused = { host:toggleBookAnnotations() }
expect(refused[1] == false and refused[4] == "master_off" and rows["b1/meta/hidden"] == nil, "master off: not changed")
expect(host:chromeBookAnnotations().master == false and host:chromeBookAnnotations().on == false,
    "the row shows the master switch off")

-- Master on: shown at once and the automatic work starts; the toggle reports its new state.
shown, guided = host:setAnnotationsMasterOn(true)
expect(shown == true and guided == false and guides == 2, "master on: the automatic work starts")
local changed, on, guided_book = host:toggleBookAnnotations()
expect(changed == true and on == false and guided_book == false and rows["b1/meta/hidden"] == true, "toggled off")
expect(host:chromeBookAnnotations().on == false and host:chromeBookAnnotations().master == true, "row state")
changed, on = host:toggleBookAnnotations()
expect(changed and on and rows["b1/meta/hidden"] == nil, "toggled on")

-- The master toggle (menu, gesture) shows a toast unless the guide opened.
toasts = {}
host:toggleAnnotationVisibility()
expect(cache.show_annotations == false and toasts[1] == "Underlines, thoughts and notes off", "menu: off")
host:toggleAnnotationVisibility()
expect(cache.show_annotations == true and toasts[2] == "Underlines, thoughts and notes on", "menu: on")

-- The book id is read once per document; a new binding is read again when told.
local before = bindings
host:annotationBookId()
host:annotationBookId()
expect(bindings == before, "the binding is kept per document")
host:forgetAnnotationSwitchCache()
host:annotationBookId()
expect(bindings == before + 1, "read again after a binding change")
host.ui.document = { file = "/books/b1/other.epub" }
host:annotationBookId()
expect(bindings == before + 2, "another document: read again")

-- A document without a WeRead book: no book switch, nothing stored.
binding = nil
host:forgetAnnotationSwitchCache()
expect(host:annotationBookId() == nil and host:bookAnnotationsOn() and host:chromeBookAnnotations() == nil,
    "no book: no row")
refused = { host:toggleBookAnnotations() }
expect(refused[1] == false and refused[4] == "no_book", "no book: nothing to toggle")
expect(host:setBookAnnotationsOn(false) == nil, "no book: not stored")
-- Shown again with no WeRead book bound: a match is offered first (no toast after it).
host:setAnnotationsMasterOn(false)
toasts = {}
host:toggleAnnotationVisibility()
expect(cache.show_annotations == true and #toasts == 0, "unbound: the match question instead of a toast")

-- No document open (the App's settings page): the master switch is saved, nothing applied.
host.ui.document = nil
applied = 0
expect(host:setAnnotationsMasterOn(false) == false and cache.show_annotations == false and applied == 0, "saved without a document")
host:setAnnotationsMasterOn(true)

print(("annotation_switches_spec: %d checks"):format(checks))
