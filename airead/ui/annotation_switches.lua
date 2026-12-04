--[[--
划线想法与笔记 switches (plugin mixin). The master switch is cache.show_annotations (on by
default): other readers' underlines and thoughts and your notes show in the text, and may be
downloaded. Each WeRead book has its own switch (本书划线想法与笔记), kept in the book's annotation
store as meta/hidden (no row: on); a local book uses the WeRead book it is bound to.
Shown = the master switch on and the book's switch on. A change applies at once.
]]

local PluginUtil = require("airead.lib.plugin_util")
local _ = PluginUtil.tr

local M = {}

local function document_path(self)
    return self.ui and self.ui.document and self.ui.document.file or nil
end

function M:annotationsMasterOn()
    local cache = self.settings:get("cache", {})
    return type(cache) ~= "table" or cache.show_annotations ~= false
end

--- The WeRead book the open document's annotations belong to (its binding), or nil. Kept per
--- document: a binding is read from two databases and the book records.
function M:annotationBookId()
    local path = document_path(self)
    if not path then return nil end
    local known = self._annotation_book
    if known and known.path == path then return known.book_id end
    local ok, binding = pcall(function() return self._annotationBinding and self:_annotationBinding() end)
    local book_id = ok and type(binding) == "table" and binding.book_id and tostring(binding.book_id) or nil
    self._annotation_book = { path = path, book_id = book_id }
    return book_id
end

--- Forget what the switches know of the open document (its binding changed).
function M:forgetAnnotationSwitchCache()
    self._annotation_book, self._book_annotations = nil, nil
end

function M:bookAnnotationsOn(book_id)
    book_id = book_id or self:annotationBookId()
    if not book_id then return true end
    local known = self._book_annotations
    if known and known.book_id == book_id then return not known.hidden end
    local ok, hidden = pcall(function() return self:_annotationStore():get(book_id, "meta", "hidden") == true end)
    hidden = ok and hidden == true
    self._book_annotations = { book_id = book_id, hidden = hidden }
    return not hidden
end

function M:annotationsShown()
    return self:annotationsMasterOn() and self:bookAnnotationsOn()
end

-- After a switch changed: hidden closes the thought popup and stops downloads and matching
-- (their progress stays saved); then the text shows the new state. Shown again with nothing
-- matched yet opens the matching guide. Returns shown, guided.
function M:_annotationSwitchesChanged(shown_before)
    local shown = self:annotationsShown()
    if not document_path(self) then return shown, false end
    if not shown then
        require("airead.ui.thought_popup").closeVisible()
        self._thought_popup_open = nil
        if self._cancelUnifiedAnnotationSync then self:_cancelUnifiedAnnotationSync() end
    end
    if self.applyAnnotationVisibility then self:applyAnnotationVisibility() end
    if shown and not shown_before and self.ensureAnnotationDisplay then
        local context = self._annotation_context
        local summary = context and self._annotationSummary and self:_annotationSummary(context)
        if (not summary or summary.chapters == 0) and self:ensureAnnotationDisplay() then
            return shown, true
        end
    end
    return shown, false
end

--- Returns shown, guided.
function M:setAnnotationsMasterOn(on)
    local shown_before = self:annotationsShown()
    local cache = self.settings:get("cache", {})
    if type(cache) ~= "table" then cache = {} end
    cache.show_annotations = on and true or false
    self.settings:set("cache", cache)
    self.settings:flush()
    return self:_annotationSwitchesChanged(shown_before)
end

--- Returns shown, guided; nil when the open document has no WeRead book.
function M:setBookAnnotationsOn(on)
    local book_id = self:annotationBookId()
    if not book_id then return nil end
    local shown_before = self:annotationsShown()
    self:_annotationStore():put(book_id, "meta", "hidden", (not on) or nil)
    self._book_annotations = { book_id = book_id, hidden = not on }
    return self:_annotationSwitchesChanged(shown_before)
end

--- The master switch from a menu or gesture, with its toast (none when the guide opened).
function M:toggleAnnotationVisibility()
    local on = not self:annotationsMasterOn()
    local _shown, guided = self:setAnnotationsMasterOn(on)
    if not guided then
        self:showTransientInfo(on and _("Underlines, thoughts and notes on")
            or _("Underlines, thoughts and notes off"), 1)
    end
    return true
end

function M:onToggleAiReadAnnotations()
    return self:toggleAnnotationVisibility()
end

--- The book's switch: changed, on, guided, why ("master_off" | "no_book" when not changed).
function M:toggleBookAnnotations()
    if not self:annotationsMasterOn() then return false, false, false, "master_off" end
    if not self:annotationBookId() then return false, false, false, "no_book" end
    local on = not self:bookAnnotationsOn()
    local _shown, guided = self:setBookAnnotationsOn(on)
    return true, on, guided == true
end

--- The 排版 panel's row: { on, master }, or nil when the document has no WeRead book.
function M:chromeBookAnnotations()
    if not self:annotationBookId() then return nil end
    local master = self:annotationsMasterOn()
    return { on = master and self:bookAnnotationsOn(), master = master }
end

return M
