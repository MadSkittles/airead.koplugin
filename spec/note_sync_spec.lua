-- Syncing local notes to WeRead: 划线 (with its WeRead range), deletion, 写想法, like,
-- comment, and the captcha pause.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local queue_tasks = {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, callback) queue_tasks[#queue_tasks + 1] = callback end,
        nextTick = function(_self, callback) queue_tasks[#queue_tasks + 1] = callback end,
        show = function() end, close = function() end, setDirty = function() end,
    }
end
local function run_tasks() while #queue_tasks > 0 do table.remove(queue_tasks, 1)() end end
package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
package.preload["airead.lib.logger"] = function()
    local noop = function() end
    return { dbg = noop, info = noop, warn = noop, err = noop }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end
package.preload["util"] = function() return { htmlEntitiesToUtf8 = function(text) return text end } end

-- In-memory annotation store (get / put / write / list).
local Store = {}
Store.__index = Store
function Store:put(book_id, kind, key, value) self:write(book_id, { { kind = kind, key = key, value = value } }) end
function Store:write(book_id, changes)
    self.books[book_id] = self.books[book_id] or {}
    for _i, change in ipairs(changes) do
        self.books[book_id][change.kind] = self.books[book_id][change.kind] or {}
        self.books[book_id][change.kind][tostring(change.key)] = change.value
    end
end
function Store:get(book_id, kind, key) return ((self.books[book_id] or {})[kind] or {})[tostring(key)] end
function Store:list(book_id, kind)
    local result = {}
    for key, value in pairs((self.books[book_id] or {})[kind] or {}) do result[key] = value end
    return result
end
local store = setmetatable({ books = {} }, Store)

local Source = require("airead.lib.annotation_source")
store:put("900001", "original", "2", Source.index("<p>窗外的风穿过树梢，带来远处山谷的回声。</p>"))

local NoteSync = require("airead.ui.note_sync")
local writes, responses = {}, {}
local cloud_reviews = {}
local function cloud(id, content, extra)
    local review = { reviewId = id, type = 1, content = content }
    for key, value in pairs(extra or {}) do review[key] = value end
    cloud_reviews[id] = { reviewId = id, review = review }
end
local infos = {}
local annotations = {}
local host = setmetatable({
    _chrome_book_id = "900001",
    _weread_store = store,
    chromeChapterUid = function() return 2 end,
    chromeChapterIdx = function() return 2 end,
    chromeBook = function() return { version = 3 } end,
    isNetworkConnected = function() return true end,
    showInfo = function(_self, text) infos[#infos + 1] = text end,
    settings = {
        values = {},
        is_cookie_configured = function() return true end,
        get = function(self, key, default) if self.values[key] ~= nil then return self.values[key] end return default end,
        set = function(self, key, value) self.values[key] = value end,
        flush = function() end,
    },
    client = {
        web_write = function(_self, path, body)
            writes[#writes + 1] = { path = path, body = body }
            return table.remove(responses, 1) or { succ = 1 }
        end,
        -- The cloud copy of a thought (GET /web/review/single); a deleted one answers -2031.
        get_review = function(_self, review_id)
            return cloud_reviews[review_id] or { errCode = -2031, errMsg = "-2031" }
        end,
    },
    ui = {
        annotation = { annotations = annotations },
        document = {
            getPageFromXPointer = function() return 1 end,
            getPageCount = function() return 3 end,
        },
    },
}, { __index = NoteSync })

-- 划线: the local highlight gets its WeRead range and is sent; the remote id is remembered.
annotations[1] = { text = "带来远处山谷的回声", pos0 = "/body/p[1]/text().9", datetime = "2026-11-27 10:00:00",
    drawer = "lighten" }
responses = { { bookmarkId = "bm-7" } }
expect(host:syncWeReadHighlight(1) == true, "highlight queued")
run_tasks()
expect(writes[1].path == "/web/book/addBookmark" and writes[1].body.range == "12-21", "range sent: "
    .. tostring(writes[1] and writes[1].body.range))
expect(writes[1].body.chapterUid == 2 and writes[1].body.chapterIdx == 2 and writes[1].body.bookVersion == 3,
    "chapter fields")
local local_id = NoteSync.localId(annotations[1])
expect(store:get("900001", "remote_bookmark", local_id) == "bm-7", "remote id remembered")

-- Deleting it removes it on WeRead too.
host:onAiReadHighlightDeleted(annotations[1])
run_tasks()
expect(writes[2].path == "/web/book/removeBookmark" and writes[2].body.bookmarkId == "bm-7", "removal synced")
expect(store:get("900001", "remote_bookmark", local_id) == nil, "mapping forgotten")

-- No source text cached for the chapter: kept on this device only.
local no_source = setmetatable({ chromeChapterUid = function() return 5 end }, { __index = host })
annotations[2] = { text = "不存在", pos0 = "x", datetime = "d2" }
expect(no_source:syncWeReadHighlight(2) == false and toasts[#toasts] == "Highlight saved on this device only",
    "no range: local only")

-- Offline: queued, sent later; deleting before sending just drops the pending write.
local offline = setmetatable({ isNetworkConnected = function() return false end }, { __index = host })
annotations[3] = { text = "窗外的风", pos0 = "y", datetime = "d3", drawer = "underscore" }
offline:syncWeReadHighlight(3)
run_tasks()
expect(#writes == 2 and #host:weReadWriteQueue():pending("900001") == 1, "offline write queued")
offline:onAiReadHighlightDeleted(annotations[3])
expect(#host:weReadWriteQueue():pending("900001") == 0 and #writes == 2, "unsent highlight just dropped")

-- 写想法: private thought with the passage as abstract.
annotations[4] = { text = "窗外的风", pos0 = "z", datetime = "d4" }
responses = { { reviewId = "rv-1" } }
host:syncWeReadThought(4, "我的想法", true)
run_tasks()
expect(writes[3].path == "/web/review/add" and writes[3].body.content == "我的想法" and writes[3].body.isPrivate == 1
    and writes[3].body.abstract == "窗外的风" and writes[3].body.range == "3-7", "thought sent")

-- Likes and comments on a friend's thought.
host:likeWeReadThought("rv-9", true)
host:commentWeReadThought("rv-9", "说得好")
run_tasks()
expect(writes[4].path == "/web/review/like" and writes[4].body.isUnlike == false, "like")
expect(writes[5].path == "/web/review/comment" and writes[5].body.content == "说得好", "comment")

-- Writes another account left waiting are never sent with this login (airead.lib.account_data).
host.settings.values.data_owner_vid, host.settings.values.account = "A", { user_vid = "B" }
host:likeWeReadThought("rv-8", true)
run_tasks()
expect(#writes == 5 and #host:weReadWriteQueue():pending("900001") == 1, "another account's write kept, not sent")
host.settings.values.data_owner_vid, host.settings.values.account = nil, nil
host:flushWeReadWrites("900001")
run_tasks()
expect(#writes == 6 and writes[6].body.reviewId == "rv-8" and #host:weReadWriteQueue():pending("900001") == 0,
    "sent once it may be")

-- 页书签: the page's first characters locate the start offset; removal uses the remote id.
local page_bookmark = { page = "/body/p[1]/text().0", datetime = "d9" }
responses = { { bookmarkId = "bm-page" } }
expect(host:syncWeReadPageBookmark(page_bookmark, "窗外的风穿过树梢，带来远处山谷的回声。") == true, "page bookmark queued")
run_tasks()
local last = writes[#writes]
expect(last.path == "/web/book/addBookmark" and last.body.type == 0 and last.body.range == "3", "page bookmark start: "
    .. tostring(last.body.range))
expect(store:get("900001", "remote_bookmark", NoteSync.localId(page_bookmark)) == "bm-page", "page bookmark id kept")
host:onAiReadHighlightDeleted(page_bookmark)
run_tasks()
expect(writes[#writes].path == "/web/book/removeBookmark" and writes[#writes].body.bookmarkId == "bm-page",
    "page bookmark removal")
expect(host:syncWeReadPageBookmark({ page = "p", datetime = "d10" }, "不在本章的文字") == false, "unknown page text")

-- Editing the note of a synced thought edits it on WeRead; removing the note deletes it
-- (a public thought would otherwise stay visible to others).
host.settings.values.cookies = { wr_vid = "900000" }
local thought_id = NoteSync.localId(annotations[4])
expect(store:get("900001", "remote_review", thought_id) == "rv-1", "thought id kept")
expect(store:get("900001", "thought_meta", thought_id).synced == "我的想法", "the text on WeRead is remembered")
-- The edit goes out over the cloud's copy (unchanged since our sync), keeping its visibility.
cloud("rv-1", "我的想法", { isPrivate = 1 })
annotations[4].note = "改过的想法"
host:onAiReadNoteChanged(annotations[4])
run_tasks()
local edited = writes[#writes]
expect(edited.path == "/web/review/edit" and edited.body.reviewId == "rv-1" and edited.body.content == "改过的想法"
    and edited.body.isPrivate == 1 and edited.body.bookId == "900001" and edited.body.fromId == "900000",
    "thought edited")
expect(store:get("900001", "thought_meta", thought_id).synced == "改过的想法", "the new text remembered")
annotations[4].note = nil
host:onAiReadNoteChanged(annotations[4])
run_tasks()
expect(writes[#writes].path == "/web/review/delete" and writes[#writes].body.reviewId == "rv-1",
    "note removed: thought deleted")
expect(store:get("900001", "remote_review", thought_id) == nil, "thought mapping forgotten")
local count = #writes
host:onAiReadHighlightDeleted(annotations[4])
run_tasks()
expect(#writes == count, "nothing left to delete")

-- Deleting the highlight of a synced thought deletes the thought.
annotations[5] = { text = "带来远处山谷的回声", pos0 = "w", datetime = "d5", note = "另一个想法" }
responses = { { reviewId = "rv-2" } }
host:syncWeReadThought(5, "另一个想法", false)
run_tasks()
host:onAiReadHighlightDeleted(annotations[5])
run_tasks()
expect(writes[#writes].path == "/web/review/delete" and writes[#writes].body.reviewId == "rv-2",
    "highlight deleted: thought deleted")

-- Not sent yet (offline): an edit changes the queued thought, deleting drops it.
annotations[6] = { text = "窗外的风", pos0 = "v", datetime = "d6", note = "离线想法" }
offline:syncWeReadThought(6, "离线想法", true)
annotations[6].note = "离线改过"
offline:onAiReadNoteChanged(annotations[6])
local queued = host:weReadWriteQueue():pending("900001")
expect(#queued == 1 and queued[1].type == "add_review" and queued[1].payload.content == "离线改过",
    "unsent thought updated")
offline:onAiReadHighlightDeleted(annotations[6])
expect(#host:weReadWriteQueue():pending("900001") == 0, "unsent thought dropped")

-- A note on a highlight that was never a synced thought changes nothing on WeRead.
count = #writes
annotations[7] = { text = "窗外的风", pos0 = "u", datetime = "d7", note = "只在本机" }
host:onAiReadNoteChanged(annotations[7])
run_tasks()
expect(#writes == count, "plain KOReader note stays local")

-- Visibility unknown (no stored meta, none in the cloud's answer): an edit keeps it private.
annotations[8] = { text = "窗外的风", pos0 = "t", datetime = "d8", note = "旧想法" }
store:put("900001", "remote_review", NoteSync.localId(annotations[8]), "rv-8")
cloud("rv-8", "旧想法")
annotations[8].note = "新想法"
host:onAiReadNoteChanged(annotations[8])
run_tasks()
expect(writes[#writes].body.reviewId == "rv-8" and writes[#writes].body.isPrivate == 1,
    "unknown visibility stays private")

-- Edited in the WeRead app since our last sync: our edit is not sent over it (it stays here).
annotations[9] = { text = "窗外的风", pos0 = "s", datetime = "d9", note = "第一版" }
responses = { { reviewId = "rv-9" } }
host:syncWeReadThought(9, "第一版", true)
run_tasks()
local nine = NoteSync.localId(annotations[9])
cloud("rv-9", "手机上改过", { isPrivate = 1 })
count = #writes
annotations[9].note = "本机也改了"
host:onAiReadNoteChanged(annotations[9])
run_tasks()
expect(#writes == count and #host:weReadWriteQueue():pending("900001") == 0, "not sent over the app's edit")
expect(toasts[#toasts] == "This thought was changed in the WeRead app, so your edit stays on this device only.",
    tostring(toasts[#toasts]))
expect(store:get("900001", "remote_review", nine) == "rv-9", "still linked")
-- Deleted in the app: nothing sent, the link forgotten (later edits stay local).
cloud_reviews["rv-9"] = nil
annotations[9].note = "再改一次"
host:onAiReadNoteChanged(annotations[9])
run_tasks()
expect(#writes == count and store:get("900001", "remote_review", nine) == nil, "deleted in the app: link forgotten")
-- An expired session or another error while reading the cloud copy: kept for later, not sent.
annotations[10] = { text = "窗外的风", pos0 = "r", datetime = "d10", note = "甲" }
store:put("900001", "remote_review", NoteSync.localId(annotations[10]), "rv-10")
cloud_reviews["rv-10"] = { errCode = -2012 }
annotations[10].note = "乙"
host:onAiReadNoteChanged(annotations[10])
run_tasks()
expect(#writes == count and #host:weReadWriteQueue():pending("900001") == 1, "waits for a readable copy")
cloud("rv-10", "甲")
host:flushWeReadWrites("900001")
run_tasks()
expect(writes[#writes].body.reviewId == "rv-10" and writes[#writes].body.content == "乙", "sent once readable")

-- 读完: once WeRead has it, the change made here no longer needs to show on its own, and the
-- cached shelf shows WeRead's new state (airead.lib.app.finish_state).
local shelf_cache = { { bookId = "900001", finishReading = 0 }, { bookId = "5", finishReading = 1 } }
host.library_db = {
    getShelf = function() return shelf_cache end,
    getShelfArchives = function() return { "groups" } end,
    cacheShelf = function(_self, books, archives) shelf_cache, host.cached_archives = books, archives return true end,
}
host.app_shelf_snapshot = { books = { { bookId = "900001", finishReading = 0 } } }
host.settings.values.books = { ["900001"] = { finish_reading = true, finish_changed_at = 100 } }
host:markWeReadFinished(true)
run_tasks()
expect(writes[#writes].path == "/web/book/markStatus" and writes[#writes].body.finishInfo == 1
    and writes[#writes].body.bookId == "900001", "marked finished")
expect(host.settings.values.books["900001"].finish_changed_at == nil, "confirmed: WeRead has it")
expect(shelf_cache[1].finishReading == 1 and shelf_cache[2].finishReading == 1 and host.cached_archives[1] == "groups",
    "the cached shelf shows it, the rest unchanged")
expect(host.app_shelf_snapshot.books[1].finishReading == 1, "and the shelf on screen")
local writes_before_captcha = #writes

-- Captcha: writes pause and the user is told what to do.
responses = { { errCode = -2041 } }
host:likeWeReadThought("rv-9", false)
run_tasks()
expect(host._weread_writes_paused and #infos == 1, "paused on captcha")
host:likeWeReadThought("rv-9", true)
run_tasks()
expect(#writes == writes_before_captcha + 1 and #host:weReadWriteQueue():pending("900001") == 2, "nothing sent while paused")
-- 同步阅读数据: pending writes of every book, and "立即同步" for all of them.
local summary = host:weReadPendingSummary()
expect(summary.total == 2 and summary.interactions == 2 and summary.notes == 0 and summary.books == 1,
    "pending summary while paused")
-- 书签 (page bookmarks, type 0) have their own row; 读完 only counts in the total.
host:weReadWriteQueue():enqueue("900001", { type = "add_bookmark", payload = { type = 0 } })
host:weReadWriteQueue():enqueue("900001", { type = "mark_finished", payload = {} })
summary = host:weReadPendingSummary()
expect(summary.total == 4 and summary.bookmarks == 1 and summary.notes == 0 and summary.interactions == 2,
    "page bookmarks counted apart, 读完 only in the total")
host._weread_writes_paused = nil
responses = {}
host:syncAllWeReadWrites()
run_tasks()
summary = host:weReadPendingSummary()
expect(summary.total == 0 and summary.books == 0 and summary.last_sync, "all sent, last sync time kept")
print(("note_sync_spec: %d checks"):format(checks))
