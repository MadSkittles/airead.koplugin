--[[--
App-style reader chrome for WeRead books (plugin mixin): a tap in the middle of the
page, or where KOReader would open its menus (top and bottom), opens the reference
style toolbar (airead.ui.app.reader_toolbar) with the progress, typesetting and device
panels, chapter navigation and auto page turn. Taps on highlights and links keep their own
behaviour; left/right taps still turn pages; swipes still open KOReader's menus.
]]

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local CornerModel = require("airead.lib.app.corner_model")
local FinishState = require("airead.lib.app.finish_state")
local PluginUtil = require("airead.lib.plugin_util")
local ReadingModel = require("airead.lib.app.reading_model")

local _ = PluginUtil.tr
local T = PluginUtil.T

local M = {}

local function chrome_settings(self)
    local value = self.settings:get("reader_chrome", nil)
    if type(value) ~= "table" then value = {} end
    if value.enabled == nil then value.enabled = true end
    value.autoturn_interval = tonumber(value.autoturn_interval) or 30
    return value
end

--- book_id: the WeRead book, or nil with opts.local_book for a book opened from 本机书籍
-- (the same interface; nothing is synced and there is no 书友互动).
function M:setupWeReadReaderChrome(book_id, opts)
    if not chrome_settings(self).enabled or not (self.ui and self.ui.registerTouchZones) then return end
    self._chrome_book_id = book_id
    self._chrome_local = opts and opts.local_book == true or nil
    self._chrome_readinfo = nil
    self:installWeReadSelectionInvert()
    self.ui:registerTouchZones({
        {
            id = "airead_chrome_center",
            ges = "tap",
            screen_zone = { ratio_x = 0.25, ratio_y = 0.3, ratio_w = 0.5, ratio_h = 0.4 },
            handler = function(ges) return self:onAiReadChromeTap(ges) end,
            overrides = { "tap_forward", "tap_backward" },
        },
    })
    -- 四角长按: hold a corner for 1 s to run its action (airead.lib.app.corner_model, in the
    -- order top left, top right, bottom left, bottom right). Corners without an action and
    -- the rest of the page keep KOReader's text selection.
    local zones = {}
    for index, corner in ipairs({ { 0, 0 }, { 0.85, 0 }, { 0, 0.88 }, { 0.85, 0.88 } }) do
        local rect = { ratio_x = corner[1], ratio_y = corner[2], ratio_w = 0.15, ratio_h = 0.12 }
        zones[#zones + 1] = {
            id = "airead_chrome_corner_" .. index,
            ges = "hold",
            screen_zone = rect,
            handler = function(ges) return self:onAiReadCornerHold(index, ges) end,
            overrides = { "readerhighlight_hold" },
        }
        zones[#zones + 1] = {
            id = "airead_chrome_corner_release_" .. index,
            ges = "hold_release",
            screen_zone = rect,
            handler = function(ges) return self:onAiReadCornerRelease(index, ges) end,
            overrides = { "readerhighlight_hold_release" },
        }
    end
    self.ui:registerTouchZones(zones)
    -- 「‹ 返回原进度」 pill in the footer (falls through to page turning when not shown).
    self.ui:registerTouchZones({
        {
            id = "airead_chrome_return",
            ges = "tap",
            screen_zone = { ratio_x = 0.3, ratio_y = 0.93, ratio_w = 0.4, ratio_h = 0.07 },
            handler = function() return self:onAiReadReturnTap() end,
            overrides = { "tap_forward", "tap_backward", "readerfooter_tap" },
        },
    })
    -- 左侧点击下一页: when enabled, taps on the left side turn forward too.
    self.ui:registerTouchZones({
        {
            id = "airead_chrome_left_next",
            ges = "tap",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 0.25, ratio_h = 1 },
            handler = function()
                if not chrome_settings(self).left_tap_next then return false end
                self.ui:handleEvent(Event:new("GotoViewRel", 1))
                return true
            end,
            overrides = { "tap_backward" },
        },
    })
    -- "(<)" in the top bar closes the book (only while the top bar is shown). The zone is KOReader's
    -- whole top-left corner (1/8 of the screen down): the top 4% alone was less than the bar (on a
    -- 1072x1448 Kindle the bar is 75 px, the icon 12..63, 4% 58), and the taps below went to
    -- KOReader's corner gesture (toggle page flipping, nothing for an EPUB) and did nothing.
    self.ui:registerTouchZones({
        {
            id = "airead_chrome_topbar_back",
            ges = "tap",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 0.15, ratio_h = 1 / 8 },
            handler = function(ges) return self:onAiReadTopBarBack(ges) end,
            overrides = { "tap_top_left_corner", "tap_forward", "tap_backward", "readermenu_tap", "readermenu_ext_tap" },
        },
    })
    -- The top bar's bookmark slot (where its ribbon shows, through to the right edge) adds or
    -- removes the page's bookmark, as KOReader's top-right corner does: the ribbon sits left of
    -- that corner, where a tap opened the toolbar. The zone is wide; the handler checks the slot.
    self.ui:registerTouchZones({
        {
            id = "airead_chrome_topbar_bookmark",
            ges = "tap",
            screen_zone = { ratio_x = 0.5, ratio_y = 0, ratio_w = 0.5, ratio_h = 1 / 8 },
            handler = function(ges) return self:onAiReadTopBarBookmarkTap(ges) end,
            overrides = { "tap_top_right_corner", "tap_forward", "tap_backward", "readermenu_tap", "readermenu_ext_tap" },
        },
    })
    self:installWeReadMenuTaps()
    self:installWeReadFooter()
    if not self._chrome_local then self:installWeReadBookmarkSync() end
    self:applyWeReadTopBar()
    self:startWeReadMinuteRefresh()
    if book_id and self.flushWeReadWrites then self:flushWeReadWrites(book_id) end
    if book_id and self.consumeWeReadPendingJump then self:consumeWeReadPendingJump() end
    self:installWeReadSelectionPopup()
end

------------------------------------------------------------------------------
-- Selection popup: 划线 / 查询 / AI 问书 / 写想法 / 复制 / 听当前 instead of KOReader's menu for
-- new selections (tapping an existing highlight keeps KOReader's dialog).

function M:installWeReadSelectionPopup()
    local highlight = self.ui and self.ui.highlight
    if not highlight or highlight._weread_popup then return end
    highlight._weread_popup = true
    local original = highlight.onShowHighlightMenu
    highlight.onShowHighlightMenu = function(hl, index, ...)
        if index ~= nil or not hl.selected_text then return original(hl, index, ...) end
        return self:showWeReadSelectionPopup(hl)
    end
    -- KOReader looks single words up directly on hold release; the reference App
    -- shows the same popup (with 查询) for one word too.
    local original_lookup = highlight.lookupDictWord
    highlight.lookupDictWord = function(hl, ...)
        if hl.selected_text then return self:showWeReadSelectionPopup(hl) end
        return original_lookup(hl, ...)
    end
    -- Deleting a highlight that was synced removes it on WeRead too.
    local original_delete = highlight.deleteHighlight
    highlight.deleteHighlight = function(hl, index, ...)
        local item = self.ui.annotation and self.ui.annotation.annotations[index]
        local key = item and { datetime = item.datetime, pos0 = item.pos0 }
        local result = original_delete(hl, index, ...)
        if key and self.onAiReadHighlightDeleted then self:onAiReadHighlightDeleted(key) end
        return result
    end
end

function M:uninstallWeReadSelectionPopup()
    local highlight = self.ui and self.ui.highlight
    if highlight and highlight._weread_popup then
        -- Back to the class methods.
        highlight.onShowHighlightMenu = nil
        highlight.lookupDictWord = nil
        highlight.deleteHighlight = nil
        highlight._weread_popup = nil
    end
end

--- The popup's actions for the selection `hl` (划线 / 查询 / 写想法 / 复制 / 听当前). Local
-- books keep everything on the device.
function M:chromeSelectionActions(hl, text)
    local toast = require("airead.ui.app.widgets").toast
    return {
        { icon = "underline", label = _("Underline"), callback = function()
            local index = hl:saveHighlight(true)
            hl:onClose()
            if index and not self._chrome_local and self.syncWeReadHighlight then self:syncWeReadHighlight(index) end
        end },
        { icon = "search", label = _("Look up"), callback = function()
            local word = require("util").cleanupSelectedText(text)
            self:showWeReadDictionary(word, function()
                hl:lookupDict()
                hl:onClose(true) -- keep the selection highlighted while the dictionary is open
            end, function() hl:onClose() end)
        end },
        { icon = "note", label = _("Write thought"), callback = function() self:showWeReadThoughtDialog(hl) end },
        { icon = "copy", label = _("Copy"), callback = function()
            require("device").input.setClipboardText(require("util").cleanupSelectedText(text))
            hl:onClose(true)
            toast(_("Copied"))
        end },
        -- The reference popup shows the 听 glyph itself (gray) for this action.
        { glyph = "听", label = _("Listen"), disabled = true },
    }
end

function M:showWeReadSelectionPopup(hl)
    local Geom = require("ui/geometry")
    local text = hl.selected_text and hl.selected_text.text or ""
    local sbox = hl.selected_text and hl.selected_text.sboxes and hl.selected_text.sboxes[1]
    local popup = require("airead.ui.app.selection_popup"):new{
        anchor = sbox and Geom:new{ x = sbox.x, y = sbox.y, w = sbox.w, h = sbox.h } or nil,
        actions = self:chromeSelectionActions(hl, text),
        on_dismiss = function() hl:onClose() end,
    }
    popup:show()
    return true
end

--- Buttons of the 写想法 dialog: 取消 / 保存私密 / 公开发布 for WeRead books, 取消 / 保存 for
-- local books (the note stays on the device). save(private), cancel().
function M:chromeThoughtButtons(save, cancel)
    if self._chrome_local then
        return {
            { text = _("Cancel"), id = "close", callback = cancel },
            { text = _("Save"), id = "save", is_enter_default = true, callback = function() save(true) end },
        }
    end
    return {
        { text = _("Cancel"), id = "close", callback = cancel },
        { text = _("Save privately"), id = "save_private", callback = function() save(true) end },
        { text = _("Publish"), id = "publish", is_enter_default = true, callback = function() save(false) end },
    }
end

--- 写想法 (reference dialog): "写想法 · 默认私密" with 取消 / 保存私密 / 公开发布. The
-- thought is saved as a KOReader note on the highlight, then queued for WeRead.
function M:showWeReadThoughtDialog(hl)
    local dialog
    local function save(private)
        local text = dialog:getInputText() or ""
        UIManager:close(dialog)
        if not text:match("%S") then return hl:onClose() end
        local index = hl:saveHighlight(true)
        hl:onClose()
        local annotation = index and self.ui.annotation and self.ui.annotation.annotations[index]
        if not annotation then return end
        annotation.note = text
        self.ui:handleEvent(Event:new("AnnotationsModified",
            { annotation, nb_highlights_added = -1, nb_notes_added = 1 }))
        if self._chrome_local then return require("airead.ui.app.widgets").toast(_("Saved")) end
        if self.syncWeReadThought and self:syncWeReadThought(index, text, private) then
            require("airead.ui.app.widgets").toast(private and _("Saved as a private thought")
                or _("Thought published"))
        end
    end
    dialog = require("ui/widget/inputdialog"):new{
        title = self._chrome_local and _("Write thought") or (_("Write thought") .. " · " .. _("Private by default")),
        input = "",
        allow_newline = true,
        text_height = require("airead.ui.app.theme").px(120),
        buttons = { self:chromeThoughtButtons(save, function()
            UIManager:close(dialog)
            hl:onClose()
        end) },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

--- Called on CloseDocument: unhook everything without touching the closing document.
function M:teardownWeReadReaderChrome()
    self:stopWeReadAutoTurn()
    self:uninstallWeReadSelectionInvert(true)
    if self._chrome_toolbar then self._chrome_toolbar:close() end
    self._chrome_toolbar = nil
    self._chrome_book_id = nil
    self._chrome_local = nil
    self._chrome_footer_chapter = nil
    self:uninstallWeReadMenuTaps()
    self:uninstallWeReadFooter()
    self:uninstallWeReadBookmarkSync()
    self:stopWeReadMinuteRefresh()
    self:removeWeReadTopBar(true)
    self:uninstallWeReadSelectionPopup()
    self:uninstallWeReadTypesetCss()
end

------------------------------------------------------------------------------
-- 页书签 sync: page bookmarks toggled in KOReader (corner hold, dog-ear tap) are sent to
-- WeRead; removing one removes it there too.

--- Text shown on the current page (to locate the bookmark in the chapter source).
function M:chromePageText()
    local screen = require("device").screen
    local doc = self.ui.document
    local ok, range = pcall(doc.getTextFromPositions, doc, { x = 0, y = 0 },
        { x = screen:getWidth(), y = screen:getHeight() }, true)
    return ok and type(range) == "table" and range.text or nil
end

function M:installWeReadBookmarkSync()
    local bookmark = self.ui and self.ui.bookmark
    if not bookmark or rawget(bookmark, "_weread_sync") then return end
    bookmark._weread_sync = true
    local original = bookmark.onToggleBookmark
    bookmark.onToggleBookmark = function(bm, ...)
        local position = self.ui.paging and self.ui:getCurrentPage() or self.ui.document:getXPointer()
        local index = bm:getDogearBookmarkIndex(position)
        local existing = index and self.ui.annotation.annotations[index]
        local key = existing and { datetime = existing.datetime, page = existing.page }
        local result = original(bm, ...)
        if key then
            if self.onAiReadHighlightDeleted then self:onAiReadHighlightDeleted(key) end
        else
            local new_index = bm:getDogearBookmarkIndex(position)
            local item = new_index and self.ui.annotation.annotations[new_index]
            local text = item and self:chromePageText()
            if item and text and self.syncWeReadPageBookmark then self:syncWeReadPageBookmark(item, text) end
        end
        return result
    end
    -- Editing or removing the note of a synced thought changes it on WeRead too. KOReader
    -- sends no event when only the note text changes, so wrap its note editor.
    local function note_owner(bm, item_or_index)
        local index = type(item_or_index) == "number" and item_or_index or bm:getBookmarkItemIndex(item_or_index)
        return index and self.ui.annotation.annotations[index]
    end
    local original_set_note = bookmark.setBookmarkNote
    bookmark.setBookmarkNote = function(bm, item_or_index, is_new_note, new_note, caller_callback, ...)
        local annotation = note_owner(bm, item_or_index)
        local before = annotation and annotation.note
        return original_set_note(bm, item_or_index, is_new_note, new_note, function(...)
            if annotation and annotation.note ~= before and self.onAiReadNoteChanged then
                self:onAiReadNoteChanged(annotation)
            end
            if caller_callback then return caller_callback(...) end
        end, ...)
    end
    local original_delete_note = bookmark.deleteItemNote
    bookmark.deleteItemNote = function(bm, item, ...)
        local annotation = note_owner(bm, item)
        local result = original_delete_note(bm, item, ...)
        if annotation and self.onAiReadNoteChanged then self:onAiReadNoteChanged(annotation) end
        return result
    end
end

function M:uninstallWeReadBookmarkSync()
    local bookmark = self.ui and self.ui.bookmark
    if bookmark and rawget(bookmark, "_weread_sync") then
        -- Back to the class methods.
        bookmark.onToggleBookmark = nil
        bookmark.setBookmarkNote = nil
        bookmark.deleteItemNote = nil
        bookmark._weread_sync = nil
    end
end

--- 读完 of a local book: KOReader's own status (the 本机书籍 folder shows it as ✓).
function M:chromeLocalFinished()
    local doc_settings = self.ui and self.ui.doc_settings
    local summary = doc_settings and doc_settings:readSetting("summary")
    return type(summary) == "table" and summary.status == "complete"
end

--- 读完 of the open WeRead book: as the WeRead app has it (the shelf), unless changed here and
--- not on WeRead yet (airead.lib.app.finish_state).
function M:chromeWeReadFinished()
    local key = self._chrome_book_id and tostring(self._chrome_book_id)
    if not key then return false end
    local shelf_book
    if self.getAppShelfSnapshot then
        local ok, snapshot = pcall(self.getAppShelfSnapshot, self)
        for _i, book in ipairs(ok and type(snapshot) == "table" and snapshot.books or {}) do
            if tostring(book.bookId or book.book_id or "") == key then shelf_book = book break end
        end
    end
    return FinishState.finished(self.settings:get("books", {})[key], shelf_book)
end

--- 读完 / 取消读完 for the open book (remembered on the book record; local books: above).
function M:chromeToggleFinished()
    if self._chrome_local then
        local finished = not self:chromeLocalFinished()
        local doc_settings = self.ui.doc_settings
        local summary = doc_settings:readSetting("summary") or {}
        summary.status = finished and "complete" or "reading"
        doc_settings:saveSetting("summary", summary)
        return require("airead.ui.app.widgets").toast(finished and _("Marked as finished")
            or _("No longer marked as finished"))
    end
    local finished = not self:chromeWeReadFinished()
    local books = self.settings:get("books", {})
    local key = self._chrome_book_id and tostring(self._chrome_book_id)
    local book = key and books[key]
    if self.markWeReadFinished then self:markWeReadFinished(finished) end
    if book then
        -- Shown as chosen until WeRead has it (the write queue clears finish_changed_at).
        book.finish_reading = finished
        book.finish_changed_at = os.time()
        self.settings:set("books", books)
        self.settings:flush()
    end
    require("airead.ui.app.widgets").toast(finished and _("Marked as finished") or _("No longer marked as finished"))
end

------------------------------------------------------------------------------
-- The text being selected shows inverted (black with white text), as in the reference
-- App. crengine draws the selection of reflowable books itself in a light gray, and a black
-- selection color would hide the text: draw no crengine color and invert the boxes instead.

function M:installWeReadSelectionInvert()
    local doc = self.ui and self.ui.document
    if not (self.ui.rolling and doc and doc._document and self.view) then return end
    doc._document:setStringProperty("crengine.highlight.selection.color", "#FFFFFF")
    local painter = {
        paintTo = function(_module, bb, x, y)
            local selected = self.ui.highlight and self.ui.highlight.selected_text
            for _i, box in ipairs(selected and selected.sboxes or {}) do
                bb:invertRect(x + box.x, y + box.y, box.w, box.h)
            end
        end,
    }
    if self.view.registerViewModule then
        self.view:registerViewModule("airead_selection", painter)
    else
        self.view.view_modules.airead_selection = painter
    end
    self._weread_selection_invert = true
end

function M:uninstallWeReadSelectionInvert(closing)
    if not self._weread_selection_invert then return end
    self._weread_selection_invert = nil
    if self.view and self.view.view_modules then self.view.view_modules.airead_selection = nil end
    local highlight = self.ui and self.ui.highlight
    if not closing and highlight and highlight.setSelectionColor and self.ui.document then
        pcall(highlight.setSelectionColor, highlight) -- KOReader's own selection color again
    end
end

------------------------------------------------------------------------------
-- 四角长按: per-corner actions (不设置 / 添加／取消书签 / 全屏刷新), run on release after a
-- 1-second hold; an early release or a drag to another corner cancels.

function M:chromeCornerActions()
    return CornerModel.actions(chrome_settings(self).corners)
end

function M:chromeSetCornerAction(corner, action)
    local settings = chrome_settings(self)
    local corners = CornerModel.actions(settings.corners)
    if corners[corner] == nil or CornerModel.actions({ [corner] = action })[corner] ~= action then return end
    corners[corner] = action
    settings.corners = corners
    self.settings:set("reader_chrome", settings)
    self.settings:flush()
end

function M:onAiReadCornerHold(index, ges)
    local action = self:chromeCornerActions()[CornerModel.CORNERS[index]]
    if not action or action == "none" then
        self._corner_hold = nil
        return false
    end
    self._corner_hold = { index = index, time = ges and ges.time }
    return true
end

function M:onAiReadCornerRelease(index, ges)
    local pending = self._corner_hold
    self._corner_hold = nil
    if not pending then return false end
    if pending.index ~= index then return true end -- dragged to another corner
    local Time = require("ui/time")
    local held
    if pending.time and ges and ges.time then held = Time.to_s(ges.time - pending.time) end
    local interval
    pcall(function()
        local detector = require("device").input.gesture_detector
        interval = detector.ges_hold_interval and Time.to_s(detector.ges_hold_interval)
    end)
    if CornerModel.long_enough(held, interval) then
        self:runWeReadCornerAction(self:chromeCornerActions()[CornerModel.CORNERS[index]])
    end
    return true
end

function M:runWeReadCornerAction(action)
    if action == "bookmark" then
        self:chromeToggleBookmark()
    elseif action == "refresh" then
        UIManager:setDirty(nil, "full")
    end
end

--- A tap on the top bar's bookmark slot (recorded by paintWeReadTopBar; nil while the bar is
--- hidden) adds or removes the page's bookmark; elsewhere the tap goes on.
function M:onAiReadTopBarBookmarkTap(ges)
    local slot = self._weread_bookmark_slot
    local pos = ges and ges.pos
    if not (slot and pos) then return false end
    if pos.x < slot.x or pos.x > slot.x + slot.w or pos.y < slot.y or pos.y > slot.y + slot.h then return false end
    self:chromeToggleBookmark()
    return true
end

--- 添加／取消书签 on the current page, with a toast. The toast comes first: a notice the toggle
--- shows itself (the bookmark sync's 书签已保存在本机…) then replaces it rather than being covered.
function M:chromeToggleBookmark()
    local bookmark = self.ui and self.ui.bookmark
    if not bookmark then return end
    local page = self.ui.paging and self.ui:getCurrentPage() or self.ui.document:getXPointer()
    local was = bookmark:isPageBookmarked(page)
    require("airead.ui.app.widgets").toast(was and _("Bookmark removed") or _("Bookmark added"))
    bookmark:onToggleBookmark()
end

------------------------------------------------------------------------------
-- 阅读状态栏: which items show (top bar, time, battery, Wi-Fi, page numbers). The top bar
-- ("(<) chapter title ... bookmark Wi-Fi battery") is painted by a view module over the room
-- crengine reserves for its own header line, which we switch on for WeRead books only.

-- Status items and their defaults (every item shown; no per-minute refresh).
local STATUS_DEFAULTS = { top_bar = true, time = true, battery = true, wifi = true, page = true, percent = true,
    auto_refresh = false }

function M:chromeStatus()
    local raw = chrome_settings(self).status
    local status = {}
    for key, default in pairs(STATUS_DEFAULTS) do
        local value
        if type(raw) == "table" then value = raw[key] end
        if value == nil then value = default end
        status[key] = value == true
    end
    return status
end

--- 每分钟自动刷新: repaint the footer and top bar at each minute boundary while reading.
function M:startWeReadMinuteRefresh()
    self:stopWeReadMinuteRefresh()
    if not self:chromeStatus().auto_refresh then return end
    local tick
    tick = function()
        if self._chrome_minute_tick ~= tick then return end
        if self.ui and self.ui.dialog then UIManager:setDirty(self.ui.dialog, "ui") end
        UIManager:scheduleIn(60 - tonumber(os.date("%S")), tick)
    end
    self._chrome_minute_tick = tick
    UIManager:scheduleIn(60 - tonumber(os.date("%S")), tick)
end

function M:stopWeReadMinuteRefresh()
    if self._chrome_minute_tick and UIManager.unschedule then UIManager:unschedule(self._chrome_minute_tick) end
    self._chrome_minute_tick = nil
end

function M:chromeSetStatus(key, value)
    local settings = chrome_settings(self)
    settings.status = type(settings.status) == "table" and settings.status or {}
    settings.status[key] = value and true or false
    self.settings:set("reader_chrome", settings)
    self.settings:flush()
    if key == "top_bar" then
        if value then self:applyWeReadTopBar() else self:removeWeReadTopBar() end
    elseif key == "auto_refresh" then
        self:startWeReadMinuteRefresh()
        if self.app_shell and not self.app_shell.closed then self.app_shell:scheduleMinuteTick() end
    end
    if self.ui and self.ui.dialog then UIManager:setDirty(self.ui.dialog, "ui") end
end

-- Reference top bar height (design units). crengine sizes its header from the header
-- font size (about 1.39 px per step plus 3.5 px, measured), so that font size sets the room.
local TOPBAR_UNITS = 42

local function header_font_for(height_px)
    return math.max(14, math.floor((height_px - 3.5) / 1.39 + 0.5))
end

-- crengine's header line at the top bar's height: it reserves the room, our painter covers it.
-- Per document only: the book's own header font setting is restored on removal.
local function reserve_top_bar(self)
    local cre = self.ui.document._document
    if cre and cre.setIntProperty then
        if self._weread_header_font == nil and cre.getIntProperty then
            local ok, size = pcall(cre.getIntProperty, cre, "crengine.page.header.font.size")
            self._weread_header_font = ok and tonumber(size) or false
        end
        cre:setIntProperty("crengine.page.header.font.size",
            header_font_for(require("airead.ui.app.theme").px(TOPBAR_UNITS)))
    end
    -- crengine: 0 = header line shown.
    self.ui:handleEvent(Event:new("SetStatusLine", 0))
    self._weread_topbar_room = true
end

--- From onReadSettings, before the first render: the top bar's room, so the book is laid out
--- once, at the page height it is read with. Reserved when the book was ready, it changed the
--- page height after the layout: the book was laid out twice, and the layout KOReader caches on
--- close (with the header) never matched the next open's first one (without it).
function M:reserveWeReadTopBarEarly()
    if not (self.ui and self.ui.document and self.ui.rolling) then return false end
    if not (chrome_settings(self).enabled and self:chromeStatus().top_bar) then return false end
    reserve_top_bar(self)
    return true
end

function M:applyWeReadTopBar()
    if not (self.ui and self.ui.document and self.ui.rolling and self.view) then return end
    if not self:chromeStatus().top_bar then return self:removeWeReadTopBar() end
    if not self._weread_topbar_room then reserve_top_bar(self) end
    local painter = { paintTo = function(_widget, bb, x, y) self:paintWeReadTopBar(bb, x, y) end }
    if self.view.registerViewModule then
        self.view:registerViewModule("airead_topbar", painter)
    else
        self.view.view_modules.airead_topbar = painter
    end
    -- The bar's bookmark ribbon replaces KOReader's dog-ear triangle.
    if self.view.dogear then self.view.dogear.paintTo = function() end end
    self._weread_topbar = true
end

--- Remove the top bar. While reading, the book gets its own header setting back. When the
-- book is closing nothing is restored: its saved setting never changed, and a relayout during
-- CloseDocument would make KOReader update annotation page numbers on the closed document.
function M:removeWeReadTopBar(closing)
    if self.view and self.view.view_modules then self.view.view_modules.airead_topbar = nil end
    if self.view and self.view.dogear then self.view.dogear.paintTo = nil end -- back to the class method
    if self._weread_topbar_room and not closing and self.ui and self.ui.document then
        local cre = self.ui.document._document
        if self._weread_header_font and cre and cre.setIntProperty then
            cre:setIntProperty("crengine.page.header.font.size", self._weread_header_font)
        end
        self.ui:handleEvent(Event:new("SetStatusLine", self.ui.document.configurable.status_line or 1))
    end
    self._weread_topbar = nil
    self._weread_topbar_room = nil
    self._weread_header_font = nil
end

--- The Wi-Fi changed (设备控制's switch, KOReader's menu or a gesture, the network coming or going):
--- the top bar shows it now. The bar is part of the page and repaints with it, so it showed the
--- Wi-Fi as it was until the next page turn. Only the bar's strip repaints.
function M:chromeWifiChanged()
    local area = self._weread_topbar_area
    if not (self._weread_topbar and area and self.ui and self.ui.dialog) then return end
    if not self:chromeStatus().wifi then return end
    UIManager:setDirty(self.ui.dialog, "ui", require("ui/geometry"):new{
        x = 0, y = area.y, w = require("device").screen:getWidth(), h = area.h })
end

--- "(<)": back to the App / file browser. A tap counts only on the bar itself (painted; a
--- quarter of its height of slack under it): its zone is KOReader's whole top-left corner, and
--- under the bar a tap meant for the first lines (the previous page) closed the book.
function M:onAiReadTopBarBack(ges)
    if not self._weread_topbar then return false end
    local pos, area = ges and ges.pos, self._weread_topbar_area
    if pos and (not area or pos.y > area.y + area.h * 1.25) then return false end
    self:chromeExit()
    return true
end

function M:chromeChapterTitle()
    local page = self.ui:getCurrentPage()
    local title = self.ui.toc and page and self.ui.toc:getTocTitleByPage(page) or ""
    if title == "" then
        local book = self:chromeBook()
        title = book and book.title or ""
    end
    return title
end

function M:paintWeReadTopBar(bb, x, y)
    local height = self.ui.document:getHeaderHeight() or 0
    if height <= 0 then
        self._weread_bookmark_slot, self._weread_topbar_area = nil, nil
        return
    end
    -- Where the bar is: its "(<)" and bookmark taps count only here.
    self._weread_topbar_area = { y = y, h = height }
    local IconWidget = require("ui/widget/iconwidget")
    local TextWidget = require("ui/widget/textwidget")
    local Theme = require("airead.ui.app.theme")
    local W = require("airead.ui.app.widgets")
    local width = require("device").screen:getWidth()
    local status = self:chromeStatus()
    local margin = Theme.px(Theme.margin)
    -- Cover crengine's own header (its separator ticks reach a little below the line).
    bb:paintRect(x, y, width, height + Theme.px(2), Theme.white)

    local right = W.deviceStatus{ wifi = status.wifi, battery = status.battery }
    local bookmark = self.ui.bookmark
    local position = self.ui.paging and self.ui:getCurrentPage() or self.ui.document:getXPointer()
    local ribbon_h = math.floor(height * 0.7)
    local ribbon_w, ribbon_gap = math.floor(ribbon_h * 0.7), W.hspace(10)
    -- The bookmark slot: the ribbon's place (drawn or not) through to the right edge, a gap's
    -- width wider on the left (onAiReadTopBarBookmarkTap).
    local slot_x = x + width - margin - right:getSize().w - 2 * ribbon_gap:getSize().w - ribbon_w
    self._weread_bookmark_slot = { x = slot_x, y = y, w = x + width - slot_x, h = height }
    if bookmark and bookmark:isPageBookmarked(position) then
        table.insert(right, 1, ribbon_gap)
        table.insert(right, 1, IconWidget:new{
            file = Theme.icon("bookmark-ribbon"), width = ribbon_w, height = ribbon_h, alpha = true,
        })
    end
    right:resetLayout()
    local right_size = right:getSize()
    local icon_size = math.floor(height * 0.68)
    local back = IconWidget:new{ file = Theme.icon("back-circle"), width = icon_size, height = icon_size, alpha = true }
    local gap = Theme.px(14)
    local title_max = width - 2 * margin - icon_size - gap - right_size.w - gap
    local title = TextWidget:new{
        text = self:chromeChapterTitle(), face = Theme.face(Theme.font_body), padding = 0,
        max_width = math.max(Theme.px(40), title_max),
    }
    back:paintTo(bb, x + margin, y + math.floor((height - icon_size) / 2))
    title:paintTo(bb, x + margin + icon_size + gap, y + math.floor((height - title:getSize().h) / 2))
    right:paintTo(bb, x + width - margin - right_size.w, y + math.floor((height - right_size.h) / 2))
    back:free()
    title:free()
    right:free()
end

------------------------------------------------------------------------------
-- Footer: time on the left, page numbers on the right (reference style), painted
-- into the area KOReader already reserves for its footer. Session-only, per document.

function M:installWeReadFooter()
    local footer = self.view and self.view.footer
    if not footer or footer._weread_paint then return end
    footer._weread_paint = true
    footer.paintTo = function(footer_self, bb, x, y)
        self:paintWeReadFooter(footer_self, bb, x, y)
    end
end

function M:uninstallWeReadFooter()
    local footer = self.view and self.view.footer
    if footer and footer._weread_paint then
        footer.paintTo = nil -- back to the class method
        footer._weread_paint = nil
    end
end

-- The book percentage's chapter fields in `ctx` (airead.lib.app.reading_model.book_percent).
local function chapter_fields(ctx, chapter)
    if not chapter then return end
    ctx.chapter_index, ctx.chapter_count, ctx.full_book = chapter.index, chapter.count, chapter.full_book
    if chapter.range then
        ctx.range_first, ctx.range_count = chapter.range.first, chapter.range.last - chapter.range.first + 1
    end
end

-- The chapter context of the footer's percent, worked out once per document (false: none, e.g.
-- a local book: its own pages count).
function M:chromeFooterChapter()
    if self._chrome_footer_chapter == nil then
        local ok, chapter = pcall(self.chromeChapterContext, self)
        self._chrome_footer_chapter = ok and chapter or false
    end
    return self._chrome_footer_chapter or nil
end

--- The footer's right side: "25 / 100" (页码) and the book's percentage (阅读进度).
function M:chromeFooterRightText(page, count, status)
    local parts = {}
    if status.page then parts[#parts + 1] = string.format("%d / %d", page, count) end
    if status.percent then
        local ctx = { page = page, page_count = count }
        chapter_fields(ctx, self:chromeFooterChapter())
        parts[#parts + 1] = ReadingModel.percent_text(ReadingModel.book_percent(ctx))
    end
    return table.concat(parts, "  ")
end

function M:paintWeReadFooter(footer, bb, x, y)
    local Theme = require("airead.ui.app.theme")
    local TextWidget = require("ui/widget/textwidget")
    local screen = require("device").screen
    local width, height = screen:getWidth(), footer:getHeight()
    local top = y + screen:getHeight() - height
    bb:paintRect(x, top, width, height, Theme.white)
    local margin = Theme.px(Theme.margin)
    local face = Theme.face(Theme.font_status - 1)
    local status = self:chromeStatus()
    local left = TextWidget:new{ text = status.time and os.date("%H:%M") or "", face = face, padding = 0 }
    local page, count = self.ui:getCurrentPage() or 1, self.ui.document:getPageCount() or 1
    local right = TextWidget:new{ text = self:chromeFooterRightText(page, count, status), face = face, padding = 0 }
    local text_y = top + math.floor((height - left:getSize().h) / 2)
    left:paintTo(bb, x + margin, text_y)
    right:paintTo(bb, x + width - margin - right:getSize().w, text_y)
    left:free()
    right:free()
    if self:chromeReturnState() then
        -- 「‹ 返回原进度」 outline pill in the middle of the footer.
        local label = TextWidget:new{
            text = "‹ " .. _("Back to reading position"), face = Theme.face(Theme.font_status - 3), padding = 0,
        }
        local size = label:getSize()
        local pill_h = math.min(height - 2, size.h + Theme.px(8))
        local pill_w = size.w + Theme.px(24)
        local pill_x = x + math.floor((width - pill_w) / 2)
        local pill_y = top + math.floor((height - pill_h) / 2)
        local radius = math.floor(pill_h / 2)
        bb:paintRoundedRect(pill_x, pill_y, pill_w, pill_h, Theme.white, radius)
        bb:paintBorder(pill_x, pill_y, pill_w, pill_h, math.max(1, Theme.px(1)), Theme.black, radius)
        label:paintTo(bb, pill_x + math.floor((pill_w - size.w) / 2), pill_y + math.floor((pill_h - size.h) / 2))
        label:free()
    end
end

function M:onAiReadChromeTap(ges)
    -- Highlights, thought links and footnotes in the middle of the page keep working.
    if self.ui.highlight and self.ui.highlight:onTap(nil, ges) then return true end
    if self.ui.link and self.ui.link:onTap(nil, ges) then return true end
    self:showWeReadReaderToolbar()
    return true
end

-- The KOReader modules whose tap zones open KOReader's own interface, and the methods those
-- zones call: the top menu, the bottom menu, and the footer (hidden under the App footer,
-- where a tap would only cycle its invisible display mode). menu = KOReader menu activation
-- applies ("swipe" only: taps do nothing).
local MENU_TAPS = {
    { find = function(self) return self.ui and self.ui.menu end, method = "onTapShowMenu", menu = true },
    { find = function(self) return self.ui and self.ui.config end, method = "onTapShowConfigMenu", menu = true },
    { find = function(self) return self.view and self.view.footer end, method = "TapFooter" },
}

--- Taps at the top and bottom of the page, where KOReader opens its own menus, open the App
--- toolbar instead, the bottom-left corner's too. Only the tap methods of this book's KOReader
--- module instances are replaced, so every zone keeps its place and precedence (highlights,
--- links, corners, the top bar's "(<)", 返回原进度); swipes still open KOReader's menus.
function M:installWeReadMenuTaps()
    if self._chrome_menu_taps then return end
    local saved = {}
    for _i, tap in ipairs(MENU_TAPS) do
        local module = tap.find(self)
        if type(module) == "table" then
            saved[#saved + 1] = { module = module, method = tap.method, value = rawget(module, tap.method) }
            module[tap.method] = function(target)
                -- Menus set to open on swipes only ignore taps, as KOReader does.
                if tap.menu and target.activation_menu == "swipe" then return end
                self:showWeReadReaderToolbar()
                return true
            end
        end
    end
    -- KOReader's bottom-left corner tap (on a device with a front light: the light on/off) is the
    -- footer's clock here, where a tap at the bottom opens the toolbar: it opens the toolbar too.
    -- The gesture's zone keeps its place (links, underlines and highlights go first); the light
    -- stays in the toolbar's 设备控制 and on KOReader's left-edge swipe.
    local gestures = self.ui and self.ui.gestures
    if type(gestures) == "table" and type(gestures.gestureAction) == "function" then
        local original = gestures.gestureAction
        saved[#saved + 1] = { module = gestures, method = "gestureAction", value = rawget(gestures, "gestureAction") }
        gestures.gestureAction = function(target, action, ges)
            if action == "tap_left_bottom_corner" then
                self:showWeReadReaderToolbar()
                return true
            end
            return original(target, action, ges)
        end
    end
    self._chrome_menu_taps = saved
end

--- Give KOReader its taps back (the book is closing).
function M:uninstallWeReadMenuTaps()
    for _i, entry in ipairs(self._chrome_menu_taps or {}) do
        entry.module[entry.method] = entry.value
    end
    self._chrome_menu_taps = nil
end

--- 排版 → KOReader 排版设置: KOReader's own bottom menu (fonts, margins, page layout...), where
--- a long press on an option makes it the default for new books.
function M:chromeShowKOReaderConfig()
    if self._chrome_toolbar then self._chrome_toolbar:close() end
    UIManager:nextTick(function()
        if self.ui then self.ui:handleEvent(Event:new("ShowConfigMenu")) end
    end)
end

function M:showWeReadReaderToolbar(panel)
    if self._chrome_toolbar and not self._chrome_toolbar.closed then return end
    local ReaderToolbar = require("airead.ui.app.reader_toolbar")
    self._chrome_toolbar = ReaderToolbar:new{
        host = self,
        panel = panel,
        on_close = function() self:chromeToolbarClosed() end,
    }
    UIManager:show(self._chrome_toolbar)
    self:loadChromeReadInfo()
end

function M:chromeBook()
    if not self._chrome_book_id then return nil end
    if self.settings.get_book then return self.settings:get_book(self._chrome_book_id) end
    return self.settings:get("books", {})[tostring(self._chrome_book_id)]
end

-- /book/readinfo (read-only): this book's reading time and note count, once per session.
function M:loadChromeReadInfo()
    if self._chrome_readinfo or self._chrome_readinfo_loading or not self._chrome_book_id then return end
    if not self.settings:is_api_configured() or not self:isNetworkConnected() then return end
    self._chrome_readinfo_loading = true
    UIManager:scheduleIn(0.3, function()
        local ok, info = pcall(self.client.gateway, self.client, "/book/readinfo", { bookId = self._chrome_book_id })
        self._chrome_readinfo_loading = nil
        if ok and type(info) == "table" then
            self._chrome_readinfo = info
            if self._chrome_toolbar and not self._chrome_toolbar.closed then self._chrome_toolbar:refresh() end
        end
    end)
end

function M:chromeLocalNoteCount()
    local annotation = self.ui and self.ui.annotation
    return annotation and type(annotation.annotations) == "table" and #annotation.annotations or 0
end

--- Chapter context of the open document: index, count, full_book flag (or nils).
function M:chromeChapterContext()
    local book = self:chromeBook()
    local doc = self.ui and self.ui.document
    if not (book and doc) then return nil end
    local chapters = self:ensureChaptersLoaded(book)
    if type(chapters) ~= "table" or #chapters == 0 then return nil end
    local index, _chapter, full_book, range = self:getChapterInfoFromFile(book, doc.file)
    if range and self.rangeCurrentIndex then
        -- A 章节版 file: the chapter at the top of the page, as for one chapter per file.
        index = self:rangeCurrentIndex({ range = range })
        full_book = false
    end
    return { index = index, count = #chapters, full_book = full_book, chapters = chapters, book = book,
        range = range }
end


function M:chromeState()
    local doc = self.ui.document
    local page, page_count = self.ui:getCurrentPage() or 1, doc:getPageCount() or 1
    local ctx = { page = page, page_count = page_count }
    local chapter = self:chromeChapterContext()
    chapter_fields(ctx, chapter)
    local percent = ReadingModel.book_percent(ctx)
    local total_pages = (ctx.full_book or not ctx.chapter_count) and page_count or page_count * ctx.chapter_count
    if ctx.range_count and ctx.chapter_count then
        -- A 章节版 file: its pages are those of range_count chapters.
        total_pages = math.floor(page_count / ctx.range_count * ctx.chapter_count)
    end
    local speed = self.ui.statistics and tonumber(self.ui.statistics.avg_time)
    local info = self._chrome_readinfo or {}
    local settings = chrome_settings(self)
    return {
        percent_text = ReadingModel.percent_text(percent),
        eta_minutes = ReadingModel.eta_minutes(math.floor(total_pages * (1 - percent / 100)), speed),
        reading_minutes = tonumber(info.readingTime) and math.floor(tonumber(info.readingTime) / 60) or nil,
        notes = tonumber(info.noteCount) or self:chromeLocalNoteCount(),
        doc_fraction = page_count > 1 and (page - 1) / (page_count - 1) or 0,
        autoturn_on = self._autoturn ~= nil,
        autoturn_interval = settings.autoturn_interval,
        -- 读完 is offered in the last chapter (or near the end of a full book).
        last_chapter = (chapter and not chapter.full_book and chapter.index == chapter.count)
            or ((not chapter or chapter.full_book) and percent >= 95) or false,
        finished = self._chrome_local and self:chromeLocalFinished()
            or (not self._chrome_local and self:chromeWeReadFinished()),
        -- 下载章节 for a WeRead book read chapter by chapter (a full book has them all).
        download_chapters = not self._chrome_local and chapter ~= nil and not chapter.full_book or false,
    }
end

function M:chromeExit()
    -- Once: the toolbar's ← runs on the next tick, so two taps read together (made while
    -- KOReader was busy) give two, and KOReader's onHome reads the closed reader's document.
    if not (self.ui and self.ui.document) then return end
    self:stopWeReadAutoTurn()
    -- onHome = close + show the file browser (where the App reopens on its tab); a bare
    -- onClose would leave nothing on screen when the book was opened at start-up.
    if self.ui.onHome then
        self.ui:onHome()
    else
        self.ui:onClose()
    end
end

function M:chromeShowDetails()
    if self.showCurrentBookDetails then self:showCurrentBookDetails() end
end

function M:chromeShowReviews()
    local book = self:chromeBook()
    if not book then return self:chromeShowDetails() end
    book.book_id = book.book_id or tostring(self._chrome_book_id)
    self:showBookReviews(book)
end

--- WeRead chapterUid of the open chapter file (nil for full-book files or unknown).
function M:chromeChapterUid()
    local chapter = self:chromeChapterContext()
    local current = chapter and not chapter.full_book and chapter.index and chapter.chapters[chapter.index]
    return current and current.chapterUid or nil
end

function M:chromeChapterIdx()
    local chapter = self:chromeChapterContext()
    local current = chapter and not chapter.full_book and chapter.index and chapter.chapters[chapter.index]
    return current and tonumber(current.chapterIdx) or 0
end

function M:chromeAdjacentChapter(delta)
    local chapter = self:chromeChapterContext()
    if not chapter or chapter.full_book or not chapter.index then
        -- Full-book EPUB (or unknown mapping): use the document's own chapter navigation.
        self.ui:handleEvent(Event:new(delta > 0 and "GotoNextChapter" or "GotoPrevChapter"))
        return
    end
    local target = chapter.chapters[chapter.index + delta]
    if not target then
        self:showTransientInfo(delta > 0 and _("Already the last chapter") or _("Already the first chapter"), 2)
        return
    end
    -- Inside a 章节版 file this goes to the chapter in it; past its ends, to the next file.
    self:appOpenChapterNow(chapter.book, target)
end

function M:chromePrevChapter() self:chromeAdjacentChapter(-1) end
function M:chromeNextChapter() self:chromeAdjacentChapter(1) end

function M:chromeSeek(fraction)
    -- Remember where the reader was, once per toolbar session, for 「‹ 返回原进度」.
    if not self._chrome_seek_marked and self.ui.link then
        self.ui.link:addCurrentLocationToStack()
        self._chrome_seek_marked = true
    end
    self.ui:handleEvent(Event:new("GotoPercent", math.floor(fraction * 1000 + 0.5) / 10))
end

function M:chromeToolbarClosed()
    self._chrome_toolbar = nil
    self._chrome_seek_marked = nil
end

------------------------------------------------------------------------------
-- 「‹ 返回原进度」: after a jump (TOC, bookmark, notes, progress slider) KOReader keeps the
-- previous location in its history; the footer shows a pill while the reader stays near
-- the jump target, and tapping it goes back.

local RETURN_PILL_PAGES = 5

--- Pill state ({ size, page }) or nil when the pill should not show.
function M:chromeReturnState()
    local link = self.ui and self.ui.link
    local size = link and type(link.location_stack) == "table" and #link.location_stack or 0
    if size == 0 then
        self._chrome_return = nil
        return nil
    end
    local page = self.ui:getCurrentPage() or 0
    local state = self._chrome_return
    if not state or size > state.size then
        -- A new jump: remember where we landed.
        state = { size = size, page = page }
        self._chrome_return = state
    elseif size < state.size then
        -- Went back with older history left: no pill until the next jump.
        state = { size = size, page = page, hidden = true }
        self._chrome_return = state
    end
    if state.hidden or math.abs(page - state.page) > RETURN_PILL_PAGES then return nil end
    return state
end

function M:onAiReadReturnTap()
    if not self:chromeReturnState() then return false end
    self.ui.link:onGoBackLink()
    return true
end

------------------------------------------------------------------------------
-- 查询: WeRead online dictionary + 百科 (/web/dict/query, read-only); falls back to
-- KOReader's dictionaries offline, in mock mode, without login or on errors.

function M:showWeReadDictionary(word, fallback, on_shown)
    local usable = not self.settings.mock_endpoint and self.settings:is_cookie_configured()
        and self:isNetworkConnected()
    if not usable or not word or word == "" then return fallback and fallback() end
    local ok, result = pcall(self.client.get_dict_query, self.client, word)
    if not ok then require("airead.lib.logger").warn("dictionary lookup failed:", tostring(result)) end
    local entry = ok and require("airead.lib.app.dict_model").parse(word, result) or nil
    if not (entry and entry.found) then return fallback and fallback() end
    if on_shown then on_shown() end
    require("airead.ui.app.dict_popup"):new{
        entry = entry,
        -- AI 问书 asks about a WeRead book; local books keep their text on the device.
        on_ai = not self._chrome_local and function(current) self:showWeReadAiAsk(current) end or nil,
        on_edit = function(current)
            self:showAppTextInput{
                title = _("Edit query"),
                text = current,
                callback = function(new_word)
                    new_word = new_word and new_word:gsub("^%s+", ""):gsub("%s+$", "") or ""
                    if new_word ~= "" then
                        self:showWeReadDictionary(new_word, function()
                            self:showInfo(_("No results"))
                        end)
                    end
                end,
            }
        end,
    }:show()
end

------------------------------------------------------------------------------
-- Auto page turn

function M:stopWeReadAutoTurn()
    if self._autoturn then
        UIManager:unschedule(self._autoturn.tick)
        self._autoturn = nil
    end
end

function M:chromeToggleAutoTurn()
    if self._autoturn then
        self:stopWeReadAutoTurn()
        self:showTransientInfo(_("Auto page turn stopped"), 2)
        return
    end
    local tick
    tick = function()
        local state = self._autoturn
        if not state or state.tick ~= tick or not self.ui or not self.ui.document then return end
        if (self.ui:getCurrentPage() or 0) >= (self.ui.document:getPageCount() or 0) then
            -- Stop at the end of the document instead of looping into end-of-book dialogs.
            self:stopWeReadAutoTurn()
            return
        end
        self.ui:handleEvent(Event:new("GotoViewRel", 1))
        UIManager:scheduleIn(state.interval, tick)
    end
    local interval = chrome_settings(self).autoturn_interval
    self._autoturn = { tick = tick, interval = interval }
    UIManager:scheduleIn(interval, tick)
    self:showTransientInfo(T(_("Auto page turn every %1 s"), interval), 2)
end

function M:chromeAdjustInterval(direction)
    local settings = chrome_settings(self)
    settings.autoturn_interval = ReadingModel.next_interval(settings.autoturn_interval, direction)
    self.settings:set("reader_chrome", settings)
    self.settings:flush()
    if self._autoturn then self._autoturn.interval = settings.autoturn_interval end
end

------------------------------------------------------------------------------
-- Typesetting

local DEFAULT_PARAGRAPH_SPACING = 0.25 -- em; matches the generated chapter CSS (p margin 0.25em)

local TYPESET = {
    { key = "font_size", label = "Text size", min = 12, max = 40, step = 1, event = "SetFontSize" },
    { key = "font_base_weight", label = "Font weight", min = -1, max = 3, step = 0.5, event = "SetFontBaseWeight" },
    { key = "line_spacing", label = "Line spacing", min = 80, max = 200, step = 5, event = "SetLineSpace", suffix = "%" },
    { key = "paragraph_spacing", label = "Paragraph spacing", min = 0, max = 2, step = 0.25, css = true },
    { key = "h_margins", label = "Side margins", min = 0, max = 60, step = 5 },
    { key = "v_margins", label = "Top and bottom margins", min = 0, max = 60, step = 5 },
}

local function typeset_value(conf, spec, host)
    if spec.css then return host:chromeTypesetValues()[spec.key] or DEFAULT_PARAGRAPH_SPACING end
    if spec.key == "h_margins" then return type(conf.h_page_margins) == "table" and conf.h_page_margins[1] or 0 end
    if spec.key == "v_margins" then return conf.t_page_margin or 0 end
    return conf[spec.key] or (spec.key == "font_base_weight" and 0 or spec.min)
end

-- +/− taps are applied this long after the last one, so a few taps make one relayout and one
-- settings write (觅阅 waits 0.42 s); the rows show the value at once.
local TYPESET_SETTLE_SECONDS = 0.42

function M:chromeTypesetRows()
    local conf = self.ui.document.configurable or {}
    local pending = self._typeset_pending or {}
    local rows = {}
    for _i, spec in ipairs(TYPESET) do
        local value = pending[spec.key] or tonumber(typeset_value(conf, spec, self)) or spec.min
        local text = spec.css and string.format("%g", value)
            or (string.format(spec.step < 1 and "%.1f" or "%d", value):gsub("%.0$", ""))
        rows[#rows + 1] = {
            key = spec.key,
            label = _(spec.label),
            value_text = text .. (spec.suffix or ""),
            fraction = (value - spec.min) / (spec.max - spec.min),
        }
    end
    return rows
end

function M:chromeAdjustTypeset(key, direction)
    local conf = self.ui.document.configurable or {}
    for _i, spec in ipairs(TYPESET) do
        if spec.key == key then
            local pending = self._typeset_pending or {}
            self._typeset_pending = pending
            local current = pending[key] or tonumber(typeset_value(conf, spec, self))
            pending[key] = ReadingModel.step(current, direction * spec.step, spec.min, spec.max)
            if self._typeset_apply then UIManager:unschedule(self._typeset_apply) end
            self._typeset_apply = function()
                self._typeset_apply = nil
                self:chromeApplyPendingTypeset()
            end
            UIManager:scheduleIn(TYPESET_SETTLE_SECONDS, self._typeset_apply)
            return
        end
    end
end

--- Apply the values the +/− taps left (once, after the pause); nothing when the book closed.
function M:chromeApplyPendingTypeset()
    local pending = self._typeset_pending
    self._typeset_pending = nil
    if not pending or not (self.ui and self.ui.document) then return end
    for _i, spec in ipairs(TYPESET) do
        local value = pending[spec.key]
        if value ~= nil then
            if spec.css then
                self:chromeSetTypesetValue(spec.key, value)
            elseif spec.key == "h_margins" then
                self.ui:handleEvent(Event:new("SetPageHorizMargins", { value, value }))
            elseif spec.key == "v_margins" then
                self.ui:handleEvent(Event:new("SetPageTopMargin", value))
                self.ui:handleEvent(Event:new("SetPageBottomMargin", value))
            else
                self.ui:handleEvent(Event:new(spec.event, value))
            end
        end
    end
end

------------------------------------------------------------------------------
-- 段间距 / 首行缩进: CSS appended to KOReader's style tweaks for WeRead books, so every
-- stylesheet rebuild keeps it. Values are per book; a long press on the row makes one the
-- default for new books. Installed from onReadSettings (before the first render): applying
-- CSS after the book is ready can make KOReader reload the document over and over.

function M:chromeTypesetValues()
    local defaults = chrome_settings(self).typeset_defaults
    defaults = type(defaults) == "table" and defaults or {}
    local doc_settings = self.ui and self.ui.doc_settings
    local book = doc_settings and doc_settings:readSetting("airead_typeset")
    book = type(book) == "table" and book or {}
    local indent = book.indent
    if indent == nil then indent = defaults.indent end
    if indent == nil then indent = true end
    return {
        indent = indent,
        paragraph_spacing = tonumber(book.paragraph_spacing) or tonumber(defaults.paragraph_spacing),
    }
end

--- This book's 段间距 / 首行缩进 (a long press makes a value the default for new books:
--- chromeSetTypesetDefault).
function M:chromeSetTypesetValue(key, value)
    local doc_settings = self.ui and self.ui.doc_settings
    if doc_settings then
        local book = doc_settings:readSetting("airead_typeset")
        book = type(book) == "table" and book or {}
        book[key] = value
        doc_settings:saveSetting("airead_typeset", book)
    end
    if self.applyAnnotationVisibility then self:applyAnnotationVisibility() end
end

local function save_typeset_default(self, key, value)
    local settings = chrome_settings(self)
    settings.typeset_defaults = type(settings.typeset_defaults) == "table" and settings.typeset_defaults or {}
    settings.typeset_defaults[key] = value
    self.settings:set("reader_chrome", settings)
    self.settings:flush()
end

-- KOReader's own defaults for new books, as a long press in its bottom menu writes them: the
-- crengine option under the "copt_" prefix (read by Configurable:loadDefaults).
local KOREADER_DEFAULTS = {
    font_size = { "copt_font_size" },
    font_base_weight = { "copt_font_base_weight" },
    line_spacing = { "copt_line_spacing" },
    h_margins = { "copt_h_page_margins", pair = true },
    v_margins = { "copt_t_page_margin", "copt_b_page_margin" },
}

--- Long press on a 排版 row: its value (the one shown, a tap still waiting included) becomes
--- the default for books opened for the first time; books already opened keep theirs.
--- Returns the row's label and the value as shown, for the message.
function M:chromeSetTypesetDefault(key)
    if key == "indent" then
        local on = self:chromeIndentOn()
        save_typeset_default(self, "indent", on)
        return _("First-line indent"), on and _("On") or _("Off")
    end
    for _i, spec in ipairs(TYPESET) do
        if spec.key == key then
            local conf = self.ui.document.configurable or {}
            local pending = self._typeset_pending or {}
            local value = pending[key] or tonumber(typeset_value(conf, spec, self)) or spec.min
            if spec.css then
                save_typeset_default(self, key, value)
            else
                local targets = KOREADER_DEFAULTS[key]
                for _j, setting in ipairs(targets) do
                    G_reader_settings:saveSetting(setting, targets.pair and { value, value } or value)
                end
            end
            local text = spec.css and string.format("%g", value)
                or (string.format(spec.step < 1 and "%.1f" or "%d", value):gsub("%.0$", ""))
            return _(spec.label), text .. (spec.suffix or "")
        end
    end
end

function M:chromeIndentOn()
    return self:chromeTypesetValues().indent
end

function M:chromeToggleIndent()
    self:chromeSetTypesetValue("indent", not self:chromeIndentOn())
end

function M:chromeTypesetCss()
    local values = self:chromeTypesetValues()
    local css = { "" }
    css[#css + 1] = values.indent and "p { text-indent: 2em !important; }" or "p { text-indent: 0 !important; }"
    if values.paragraph_spacing then
        css[#css + 1] = "p { margin-top: 0 !important; margin-bottom: 0 !important; }"
        css[#css + 1] = string.format("p + p { margin-top: %gem !important; }", values.paragraph_spacing)
    end
    return table.concat(css, "\n")
end

--- Append the WeRead CSS to KOReader's style tweaks. Returns true when installed.
function M:installWeReadTypesetCss()
    local tweak = self.ui and self.ui.styletweak
    if not tweak or tweak._weread_typeset or not chrome_settings(self).enabled then return false end
    local original = tweak.getCssText
    if type(original) ~= "function" then return false end
    tweak._weread_typeset = true
    tweak.getCssText = function(st) return (original(st) or "") .. self:chromeTypesetCss() end
    return true
end

function M:uninstallWeReadTypesetCss()
    local tweak = self.ui and self.ui.styletweak
    if tweak and tweak._weread_typeset then
        tweak.getCssText = nil -- back to the class method
        tweak._weread_typeset = nil
    end
end

------------------------------------------------------------------------------
-- 阅读器双栏展示: two columns in landscape, one in portrait (on by default). Set before the
-- first render (from onReadSettings) and switched on rotation only when it changes, so a
-- document reload cannot repeat it.

function M:weReadColumnsWanted()
    local screen = require("device").screen
    local landscape = screen:getWidth() > screen:getHeight()
    return (landscape and chrome_settings(self).dual_column ~= false) and 2 or 1
end

function M:applyWeReadColumnsEarly()
    local doc = self.ui and self.ui.document
    if not (doc and self.ui.rolling and doc.setVisiblePageCount and chrome_settings(self).enabled) then return end
    local want = self:weReadColumnsWanted()
    if doc.configurable then doc.configurable.visible_pages = want end
    doc:setVisiblePageCount(want)
end

function M:onSetRotationMode()
    if not (self._chrome_book_id or self._chrome_local) then return end
    UIManager:nextTick(function()
        local doc = self.ui and self.ui.document
        if not (doc and self.ui.rolling and doc.getVisiblePageCount) then return end
        local want = self:weReadColumnsWanted()
        if doc:getVisiblePageCount() ~= want then self.ui:handleEvent(Event:new("SetVisiblePages", want)) end
    end)
end

------------------------------------------------------------------------------
-- Fonts and 阅读状态栏 pages (reference page template, no status bar)

--- Show `view` as a full-screen secondary page over the book ("←" closes it).
function M:chromeShowPage(view)
    local shell = require("airead.ui.app.shell"):new{
        tabs = { { name = "page", view = view } },
        secondary_root = true,
        hide_status = true,
    }
    UIManager:show(shell)
    return shell
end

function M:chromeFontName()
    local font = self.ui and self.ui.font
    return font and font.font_face or _("Font")
end

function M:chromeShowFonts()
    local ok, faces = pcall(function()
        return require("document/credocument"):engineInit().getFontFaces()
    end)
    faces = ok and type(faces) == "table" and faces or {}
    if self.ui.font and self.ui.font.sortFaceList then faces = self.ui.font:sortFaceList(faces) end
    local current = self:chromeFontName()
    local shell
    local rows = {}
    for _i, face in ipairs(faces) do
        rows[#rows + 1] = {
            title = face,
            subtitle = face == current and _("Current font") or nil,
            callback = function()
                if self.ui.font then self.ui.font:onSetFont(face) end
                shell:close()
                if self._chrome_toolbar and not self._chrome_toolbar.closed then self._chrome_toolbar:refresh() end
            end,
        }
    end
    shell = self:chromeShowPage(require("airead.ui.app.list_page"):new(_("Fonts"), rows))
    return shell
end

function M:chromeShowStatusSettings()
    return self:chromeShowPage(self:statusSettingsPage())
end

--- The 阅读状态栏 page (also reachable from App 设置 → 阅读设置).
function M:statusSettingsPage()
    local rows = {
        { key = "top_bar", title = _("Top title bar"), subtitle = _("Back button and chapter title") },
        { key = "time", title = _("Time"), subtitle = _("Bottom left while reading") },
        { key = "battery", title = _("Battery"), subtitle = _("Top right while reading") },
        { key = "wifi", title = _("Wi-Fi status"),
            subtitle = _("Top right while reading; does not check the internet connection") },
        { key = "page", title = _("Page numbers"), subtitle = _("Bottom right while reading") },
        { key = "percent", title = _("Reading progress"), subtitle = _("The book's percentage, after the page numbers") },
        { key = "auto_refresh", title = _("Refresh every minute"),
            subtitle = _("For the home page and reading; by default they update when you turn pages") },
    }
    for _i, row in ipairs(rows) do
        local key = row.key
        row.get = function() return self:chromeStatus()[key] end
        row.set = function(value) self:chromeSetStatus(key, value) end
    end
    -- The reference page starts its rows 10 px higher than the other settings pages.
    return require("airead.ui.app.toggle_page"):new(_("Reading status bar"), rows,
        { header_h = require("airead.ui.app.theme").ref(112) })
end

------------------------------------------------------------------------------
-- Device controls. 设备控制 panel: 亮度 / 色温 sliders (when the device has them) as
-- percentages of the device's range in 10% steps, and Wi-Fi / 夜间模式 switches.

function M:chromeDeviceRows()
    local Device = require("device")
    local DeviceModel = require("airead.lib.app.device_model")
    local rows = {}
    if not Device:hasFrontlight() then return rows end
    local powerd = Device:getPowerDevice()
    local brightness = DeviceModel.percent(powerd:frontlightIntensity(), powerd.fl_min, powerd.fl_max)
    if brightness then
        rows[#rows + 1] = { key = "brightness", label = _("Frontlight"), fraction = brightness / 100,
            value_text = brightness .. "%" }
    end
    if Device:hasNaturalLight() then
        local warmth = DeviceModel.percent(powerd:frontlightWarmth(), 0, 100) -- KOReader's warmth scale
        if warmth then
            rows[#rows + 1] = { key = "warmth", label = _("Color temperature"), fraction = warmth / 100,
                value_text = warmth .. "%" }
        end
    end
    return rows
end

function M:chromeAdjustDevice(key, delta)
    local DeviceModel = require("airead.lib.app.device_model")
    local powerd = require("device"):getPowerDevice()
    if key == "brightness" then
        powerd:setIntensity(DeviceModel.step(powerd:frontlightIntensity(), powerd.fl_min, powerd.fl_max, delta))
    elseif key == "warmth" then
        powerd:setWarmth(DeviceModel.step(powerd:frontlightWarmth(), 0, 100, delta))
    end
end

function M:chromeDeviceSwitches()
    local switches = {}
    if require("device"):hasWifiToggle() then
        switches[#switches + 1] = { key = "wifi", title = _("Wi-Fi"), subtitle = _("Turn the device Wi-Fi on or off"),
            on = require("ui/network/manager"):isWifiOn() and true or false }
    end
    switches[#switches + 1] = { key = "night", title = _("Night mode"), subtitle = _("Invert the screen"),
        on = G_reader_settings:isTrue("night_mode") }
    return switches
end

function M:chromeToggleDeviceSwitch(key)
    if key == "wifi" then
        self.ui:handleEvent(Event:new("ToggleWifi"))
    elseif key == "night" then
        UIManager:broadcastEvent(Event:new("ToggleNightMode"))
    end
end

--- The device's quick settings (设置 → 系统设置): { label, description, callback }.
function M:chromeDeviceActions()
    local Device = require("device")
    local actions = {}
    if Device:hasFrontlight() then
        actions[#actions + 1] = { label = _("Brightness"),
            description = _("Adjust the front light's brightness and warmth"), callback = function()
                self.ui:handleEvent(Event:new("ShowFlDialog"))
            end }
    end
    actions[#actions + 1] = { label = _("Night mode"),
        description = _("White text on black, easier to read in the dark"), callback = function()
            UIManager:broadcastEvent(Event:new("ToggleNightMode"))
        end }
    if Device:hasWifiToggle() then
        actions[#actions + 1] = { label = _("Wi-Fi"),
            description = _("Turn wireless networking on or off"), callback = function()
                self.ui:handleEvent(Event:new("ToggleWifi"))
            end }
    end
    actions[#actions + 1] = { label = _("Refresh screen"),
        description = _("Redraw the whole screen once to clear ghosting"), callback = function()
            UIManager:setDirty("all", "full")
        end }
    return actions
end

return M
