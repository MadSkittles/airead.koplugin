-- Page bookmarks toggled in KOReader (corner hold, dog-ear tap) are synced; 读完 toggles.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, setDirty = function() end, show = function() end, close = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
end

local Chrome = require("airead.ui.reader_chrome")

local annotations = {}
local BookmarkClass = {}
BookmarkClass.__index = BookmarkClass
function BookmarkClass:getDogearBookmarkIndex(position)
    for index, item in ipairs(annotations) do
        if not item.pos0 and item.page == position then return index end
    end
end
function BookmarkClass:onToggleBookmark()
    local index = self:getDogearBookmarkIndex("xp-page")
    if index then table.remove(annotations, index)
    else table.insert(annotations, { page = "xp-page", datetime = "t1" }) end
    return true
end
function BookmarkClass:getBookmarkItemIndex(item)
    for index, annotation in ipairs(annotations) do
        if annotation.datetime == item.datetime then return index end
    end
end
-- Like KOReader's note editor: Save sets the note (blank removes it), then calls back.
local next_note
function BookmarkClass:setBookmarkNote(item_or_index, _is_new_note, _new_note, caller_callback)
    local index = type(item_or_index) == "number" and item_or_index or self:getBookmarkItemIndex(item_or_index)
    annotations[index].note = next_note ~= "" and next_note or nil
    caller_callback()
end
function BookmarkClass:deleteItemNote(item)
    annotations[self:getBookmarkItemIndex(item)].note = nil
end
local bookmark = setmetatable({}, BookmarkClass)

local synced, removed, finished, changed = {}, {}, {}, {}
local books = { ["900001"] = { title = "书" } }
local host = setmetatable({
    _chrome_book_id = "900001",
    settings = {
        get = function(_self, key, default) if key == "books" then return books end return default end,
        set = function(_self, key, value) if key == "books" then books = value end end,
        flush = function() end,
    },
    ui = {
        bookmark = bookmark,
        annotation = { annotations = annotations },
        document = {
            getXPointer = function() return "xp-page" end,
            getTextFromPositions = function() return { text = "页面上的文字" } end,
        },
    },
    syncWeReadPageBookmark = function(_self, item, text) synced[#synced + 1] = { item = item, text = text } end,
    onAiReadHighlightDeleted = function(_self, key) removed[#removed + 1] = key end,
    onAiReadNoteChanged = function(_self, item) changed[#changed + 1] = { item = item, note = item.note } end,
    markWeReadFinished = function(_self, value) finished[#finished + 1] = value end,
}, { __index = Chrome })

host:installWeReadBookmarkSync()
bookmark:onToggleBookmark()
expect(#synced == 1 and synced[1].item.page == "xp-page" and synced[1].text == "页面上的文字", "added bookmark synced")
bookmark:onToggleBookmark()
expect(#removed == 1 and removed[1].page == "xp-page" and removed[1].datetime == "t1", "removed bookmark synced")
-- Editing or removing a note is reported (KOReader sends no event when only the text changes).
annotations[#annotations + 1] = { pos0 = "p0", datetime = "t2", text = "原文", note = "旧" }
local thought_index = #annotations
local callbacks = 0
next_note = "新"
bookmark:setBookmarkNote(thought_index, false, nil, function() callbacks = callbacks + 1 end)
expect(#changed == 1 and changed[1].note == "新" and callbacks == 1, "edited note reported, caller called back")
bookmark:setBookmarkNote(annotations[thought_index], false, nil, function() callbacks = callbacks + 1 end)
expect(#changed == 1 and callbacks == 2, "unchanged note not reported (item from the bookmark list)")
bookmark:deleteItemNote(annotations[thought_index])
expect(#changed == 2 and changed[2].note == nil and changed[2].item == annotations[thought_index], "removed note reported")

host:uninstallWeReadBookmarkSync()
expect(rawget(bookmark, "onToggleBookmark") == nil and rawget(bookmark, "setBookmarkNote") == nil
    and rawget(bookmark, "deleteItemNote") == nil, "back to the class methods")

-- 读完 / 取消读完 for the open book, remembered on the book record.
host:chromeToggleFinished()
expect(finished[1] == true and books["900001"].finish_reading == true and toasts[#toasts] == "Marked as finished",
    "marked finished")
host:chromeToggleFinished()
expect(finished[2] == false and books["900001"].finish_reading == false and toasts[#toasts] == "No longer marked as finished",
    "unmarked")

-- Finished in the WeRead app (the shelf), nothing changed here since it was sent: shown as
-- finished, and the first tap takes it back (it used to send 读完 again and seem to do nothing).
books["900001"].finish_changed_at = nil
host.getAppShelfSnapshot = function() return { books = { { bookId = "900001", finishReading = 1 } } } end
expect(host:chromeWeReadFinished() == true, "finished on the phone")
host:chromeToggleFinished()
expect(finished[3] == false and books["900001"].finish_reading == false
    and books["900001"].finish_changed_at ~= nil and toasts[#toasts] == "No longer marked as finished",
    "first tap: no longer finished")
expect(host:chromeWeReadFinished() == false, "our change shows until WeRead has it")
print(("reader_bookmark_sync_spec: %d checks"):format(checks))
