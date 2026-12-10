-- airead.ui.own_notes_controller: your notes made in the WeRead app, in the text. Fetched in the
-- background process now and then (kept for the 笔记 page too), matched in the reader for the
-- chapters around it, not again while they stay the same; the ones this file's own KOReader
-- highlights were uploaded as are left to KOReader. A tap shows your thoughts first.
package.path = "./?.lua;" .. package.path
local helper = require("spec.helpers.annotation_test_store")
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local scheduled = {}
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn } end,
        setDirty = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(s) return s end, log_error = tostring }
end
local function drain()
    for _i = 1, 2000 do
        if #scheduled == 0 then return end
        table.remove(scheduled, 1).fn()
    end
    error("scheduler did not settle")
end

local Controller = require("airead.ui.own_notes_controller")
local OwnNotes = require("airead.lib.own_notes")

local store = helper.new()
local shelf_extra = {}
local launched = {}
local gateway_calls = {}
local context = {
    path = "own.epub", book_id = "900001", document_key = "own", store = store,
    binding = { book_id = "900001", automatic = true }, statuses = {}, ranges = {},
    chapters = { { chapterUid = "2" }, { chapterUid = "3" } },
}
local host = setmetatable({
    _reader_session_gen = 1,
    settings = { is_api_configured = function() return true end },
    ui = { document = { file = "own.epub",
        -- Each passage at its own place (in document order).
        findAllText = function(_self, quote)
            local at = ({ ["山谷里的风"] = { "a0", "a1" }, ["远处的回声"] = { "b0", "b1" } })[quote]
            return at and { { start = at[1], ["end"] = at[2] } } or {}
        end,
        compareXPointers = function(_self, a, b) return a == b and 0 or a < b and 1 or -1 end },
        annotation = { annotations = {} } },
    library_db = {
        getShelfExtra = function(_self, key) return shelf_extra[key] end,
        cacheShelfExtra = function(_self, key, value) shelf_extra[key] = value end,
    },
    client = {
        gateway = function(_self, api)
            gateway_calls[#gateway_calls + 1] = api
            if api == "/book/bookmarklist" then
                return { updated = {
                    { chapterUid = 2, markText = "山谷里的风", range = "100-105", bookmarkId = "b1" },
                    { chapterUid = 2, markText = "远处的回声", range = "200-205", bookmarkId = "b2" },
                } }
            end
            return { reviews = { { review = { reviewId = "r1", content = "写得真好", abstract = "远处的回声",
                chapterUid = 2, range = "200-205" } } } }
        end,
    },
    canPrefetchAnnotations = function() return true end,
    scheduleAutomaticAnnotations = function(_self, reason) _self.asked = reason end,
    _annotationInputWait = function() return 0 end,
    _refreshAnnotationOverlay = function(self) self.refreshed = (self.refreshed or 0) + 1 end,
}, { __index = Controller })
host.prefetch_worker = {
    available = function() return true end,
    busy = function(self) return self.running == true end,
    start = function(_self, options) launched[#launched + 1] = options return true, options end,
}
local function finish_worker(index)
    local options = launched[index]
    options.on_done({ ok = true, value = options.task({ checkCancelled = function() end }) })
end

-- Nothing kept yet: fetched in the background process, kept, then the reader is asked again.
expect(host:automateOwnNotes(context, 1) == "fetch" and #launched == 1 and #gateway_calls == 0,
    "fetched in the worker")
finish_worker(1)
expect(#gateway_calls == 2 and shelf_extra["my_notes:900001"]
    and #shelf_extra["my_notes:900001"].marks.updated == 2, "kept (the 笔记 page's copy)")
expect(host.asked ~= nil and not host._external_annotation_sync, "asked again once kept")

-- Kept: chapters 2 and 3 matched here (chapter 3 has none), in the own style.
expect(host:automateOwnNotes(context, 1) == "match", "matched next")
drain()
local key = store:projectionKey("own", "2")
local projection = store:get("900001", "own_projection", key)
expect(projection and #projection.records == 2, "two passages located")
expect(projection.records[1].style == "own_mark" and projection.records[2].style == "own_review"
    and projection.records[2].own.reviews[1].content == "写得真好", "in the own style, the thought with it")
expect(store:get("900001", "own_projection", store:projectionKey("own", "3")), "chapter 3: matched, nothing in it")
expect(not host._external_annotation_sync and host.refreshed and host.refreshed > 0, "done, drawn")

-- The same notes: nothing to do (not fetched again within ten minutes either).
expect(host:automateOwnNotes(context, 1) == nil and #launched == 1, "nothing again")

-- A KOReader highlight of this file was uploaded as b1: that passage is left to KOReader.
host.ui.annotation.annotations = { { datetime = "2026-12-04 10:00:00", pos0 = "/body/p[1]" } }
store:put("900001", "remote_bookmark", "2026-12-04 10:00:00|/body/p[1]", "b1")
expect(host:automateOwnNotes(context, 1) == "match", "matched again without it")
drain()
projection = store:get("900001", "own_projection", key)
expect(#projection.records == 1 and projection.records[1].range == "200-205", "b1 left out")

-- The job slot: a job queued while a fetch runs (a manual match) runs right after it.
host.asked = nil
expect(host:fetchOwnNotes("900002") and host._external_annotation_sync.own_notes, "a fetch holds the job slot")
expect(not host:fetchOwnNotes("900003"), "one job at a time")
host._annotation_pending_prefetch = { context = "queued context", options = "queued options" }
host._runAnnotationJob = function(self, queued_context, options) self.ran = { queued_context, options } end
finish_worker(#launched)
expect(host.ran and host.ran[1] == "queued context" and not host._annotation_pending_prefetch
    and host.asked == nil, "the queued job runs next")
host._runAnnotationJob = nil

-- A fetch that failed: what was kept before is matched still; nothing new kept.
local before = shelf_extra["my_notes:900001"]
expect(host:fetchOwnNotes("900001"), "fetched again")
launched[#launched].on_done({ ok = false, error = "timeout" })
expect(shelf_extra["my_notes:900001"] == before and host.asked == "own notes", "kept copy matched still")

-- Cancelled (the switch turned off, the book closed): nothing kept, nothing asked.
host.asked = nil
expect(host:fetchOwnNotes("900001"), "fetched again")
host._external_annotation_sync.cancelled = true
finish_worker(#launched)
expect(shelf_extra["my_notes:900001"] == before and host.asked == nil and not host._external_annotation_sync,
    "cancelled: nothing")
-- A cancelled fetch (the book closed, the device asleep) is not a fetch: the next one goes on.
local fresh = { book_id = "900004", document_key = "fresh", store = store, statuses = {}, ranges = {},
    binding = { book_id = "900004" }, chapters = { { chapterUid = "2" } } }
expect(host:automateOwnNotes(fresh, 1) == "fetch", "fetched")
host._external_annotation_sync.cancelled = true
finish_worker(#launched)
expect(host:automateOwnNotes(fresh, 1) == "fetch", "fetched again after a cancel")
launched[#launched].on_done({ ok = false, error = "timeout" })
expect(host:automateOwnNotes(fresh, 1) == nil, "a failed fetch waits (nothing kept: nothing to match)")

-- The background process busy (a chapter download): not started, so nothing waiting there is
-- pushed out; asked again next time.
local busy = { book_id = "900005", document_key = "busy", store = store, statuses = {}, ranges = {},
    binding = { book_id = "900005" }, chapters = { { chapterUid = "2" } } }
host.prefetch_worker.running = true
local count = #launched
expect(host:automateOwnNotes(busy, 1) == nil and #launched == count and not host._external_annotation_sync,
    "busy: not started")
host.prefetch_worker.running = nil
expect(host:automateOwnNotes(busy, 1) == "fetch", "free again: fetched")
finish_worker(#launched)

-- Unable to start (low memory: called back before start returns): no retry every half second.
local low = { book_id = "900006", document_key = "low", store = store, statuses = {}, ranges = {},
    binding = { book_id = "900006" }, chapters = { { chapterUid = "2" } } }
local start = host.prefetch_worker.start
host.prefetch_worker.start = function(_self, options)
    options.on_done({ ok = false, error = "low_memory" })
    return false, "low_memory"
end
host.asked = nil
expect(host:automateOwnNotes(low, 1) == nil and not host._external_annotation_sync and host.asked == nil,
    "could not start: nothing asked")
host.prefetch_worker.start = start
count = #launched
expect(host:automateOwnNotes(low, 1) == nil and #launched == count, "waits like a failed fetch")

-- A match cancelled half-way (another job took the slot): stops, saves nothing more.
shelf_extra["my_notes:900001"].marks.updated[1].markText = "山谷里的风"
shelf_extra["my_notes:900001"].reviews.reviews[1].review.content = "改过的想法"
host.ui.annotation.annotations = {}
expect(host:automateOwnNotes(context, 1) == "match", "changed thought: matched again")
local slot = host._external_annotation_sync
slot.cancelled, host._external_annotation_sync = true, nil
drain()
expect(store:get("900001", "own_projection", key).records[1].own.reviews[1].content == "写得真好",
    "cancelled match saved nothing")
expect(host:automateOwnNotes(context, 1) == "match", "asked again later: matched")
drain()
projection = store:get("900001", "own_projection", key)
expect(#projection.records == 2 and projection.records[2].own.reviews[1].content == "改过的想法",
    "the changed thought")

-- In the overlay: yours with the others', in passage order.
local merged = OwnNotes.merge_by_range({ { range = "150-160", id = "f1" }, { range = "300-310", id = "f2" } },
    { { range = "200-205", id = "o1" }, { range = "10-12", id = "o0" } })
local ids = {}
for _i, record in ipairs(merged) do ids[#ids + 1] = record.id end
expect(table.concat(ids, ",") == "o0,f1,o1,f2", "merged in passage order: " .. table.concat(ids, ","))

-- A tap: your thoughts first, then the other readers' on the passages under it.
local friend = { chapter_uid = "2", range = "200-205", text = "远处的回声" }
store:put("900001", "thought", "2:200-205", { { abstract = "远处的回声", author = "读者甲", content = "同感", likes_count = 3 } }, "2")
host._annotation_context = context
local items = host:annotationTapItems({ projection.records[2], friend })
expect(items and #items == 2 and items[1].author == "My thought" and items[1].content == "改过的想法"
    and items[1].abstract == "远处的回声", "your thought first, the quote with it")
expect(items[2].author == "读者甲" and items[2].abstract == nil, "then theirs")
expect(host:annotationTapItems({ { style = "own_mark", range = "1-2", chapter_uid = "2" } }) == nil,
    "only your underline: no popup")
local theirs = host:annotationTapItems({ friend })
expect(#theirs == 1 and theirs[1].author == "读者甲" and theirs[1].abstract == "远处的回声", "theirs alone as before")
-- Two passages of theirs under the tap, the first without thoughts: the thoughts there are
-- shown, with their passage as the quote; the "none returned" note only when there are none.
local bare = { chapter_uid = "2", range = "190-199", text = "空的一段" }
theirs = host:annotationTapItems({ bare, friend })
expect(#theirs == 1 and theirs[1].author == "读者甲" and theirs[1].abstract == "远处的回声",
    "the thoughts there, not the note")
theirs = host:annotationTapItems({ bare })
expect(#theirs == 1 and theirs[1].abstract == "空的一段"
    and theirs[1].content == "No thoughts were returned for this underline.", "none anywhere: the note")

print(("own_notes_controller_spec: %d checks"):format(checks))
