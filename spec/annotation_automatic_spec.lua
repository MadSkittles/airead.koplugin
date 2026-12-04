-- Automatic download and matching (划线想法与笔记 on): when a book opens, when the reader moves
-- into another chapter, when the switches are turned on and when the network is back, the
-- current chapter's underlines and thoughts (then the next chapter's) are downloaded in the
-- background process and matched in the reader in small pieces, without the 开始匹配 dialog.
package.path = "./?.lua;" .. package.path
local helper = require("spec.helpers.annotation_test_store")
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local scheduled, shown = {}, {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, delay, callback) scheduled[#scheduled + 1] = { delay = delay, fn = callback } end,
        close = function() end, setDirty = function() end, show = function(_self, widget) shown[#shown + 1] = widget end,
    }
end
package.preload["airead.lib.standby_guard"] = function()
    return { acquire = function() return {} end, release = function() end }
end
package.preload["ui/widget/confirmbox"] = function() return { new = function(_self, args) return args end } end
package.preload["airead.ui.download_dialog"] = function() error("automatic work opened a progress dialog") end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.plugin_util"] = function()
    return { reader_open_perf = function() return 0 end,
        tr = function(s) return s end, T = function(s, ...) local v = { ... }
        return (s:gsub("%%(%d+)", function(i) return tostring(v[tonumber(i)]) end)) end }
end
local cooldown = false
package.preload["airead.lib.rate_limit"] = function() return { active = function() return cooldown end } end

local Controller = require("airead.ui.annotation_sync_controller")
local Switches = require("airead.ui.annotation_switches")

-- Run what is scheduled (and what that schedules) until nothing is left.
local function drain()
    for _i = 1, 2000 do
        if #scheduled == 0 then return end
        table.remove(scheduled, 1).fn()
    end
    error("scheduler did not settle")
end

local store = helper.new()
local cache = {}
local api, online = true, true
local launched, network = {}, {}
local xpointer = "chapter1"
local context = {
    path = "auto.epub", book_id = "auto", document_key = "auto", store = store,
    binding = { book_id = "auto", automatic = true }, statuses = {}, ranges = {},
    chapters = { { chapterUid = "1" }, { chapterUid = "2" }, { chapterUid = "3" } },
    descriptor = { clean = true },
}
local host = setmetatable({
    _reader_session_gen = 1,
    settings = {
        get = function(_self, key, default) if key == "cache" then return cache end return default end,
        set = function() end, flush = function() end,
        is_api_configured = function() return api end,
    },
    ui = { document = { file = "auto.epub", getXPointer = function() return xpointer end,
        findAllText = function() return { { start = "0", ["end"] = "1" } } end,
        compareXPointers = function(_self, a, b) return a == b and 0 or a < b and 1 or -1 end } },
    client = {
        get_chapter_underlines = function(_self, _book, uid)
            network[#network + 1] = "underlines:" .. tostring(uid)
            return true, { underlines = { { range = "0-1", markText = "a" } } }
        end,
        build_chapter_review_batches = function(_self, ranges) return { { { range = ranges[1] } } } end,
        get_chapter_reviews_batch = function()
            network[#network + 1] = "thoughts"
            return true, { reviews = {} }
        end,
    },
    _prepareAnnotationContext = function() return context end,
    _annotationChapterIndex = function(_self, _context, point)
        return ({ chapter1 = 1, chapter2 = 2, chapter3 = 3 })[point]
    end,
    _usesUnifiedAnnotations = function() return true end,
    _refreshAnnotationOverlay = function() end,
    _xpointerOverlayPrototypeAvailable = function() return true end,
    isNetworkConnected = function() return online end,
    backgroundNetworkReady = function() return online end,
    _annotationBinding = function() return context.binding end,
    _annotationStore = function() return store end,
    applyAnnotationVisibility = function() end,
    showInfo = function(_self, text) error("automatic work showed a message: " .. tostring(text)) end,
}, { __index = function(_t, key) return Switches[key] or Controller[key] end })
host.annotation_store = store
local worker_available = true
host.prefetch_worker = {
    available = function() return worker_available end,
    start = function(_self, options)
        launched[#launched + 1] = options
        return true, options
    end,
    cancel = function(_self, handle)
        handle.on_done({ ok = false, cancelled = true })
        return true
    end,
}
-- The worker's child process, run here: its task, then its completion in the reader.
local function finish_worker(index)
    local options = launched[index]
    local result = options.task({ checkCancelled = function() end, emit = function() end, sleep = function() end })
    options.on_done({ ok = true, value = result })
end

-- The gate: both switches, an API key, the network usable in the background, no cooldown.
expect(host:canPrefetchAnnotations(), "all set: downloads allowed")
cache.show_annotations = false
expect(not host:canPrefetchAnnotations(), "hidden: no downloads")
cache.show_annotations = nil
api = false
expect(not host:canPrefetchAnnotations(), "no API key: no downloads")
api = true
online = false
expect(not host:canPrefetchAnnotations(), "offline: no downloads")
online = true
cooldown = true
expect(not host:canPrefetchAnnotations(), "WeRead asked to slow down: no downloads")
cooldown = false

-- A book opens: three seconds later the current chapter and the next are downloaded in the
-- background process (nothing on the reader's thread, no dialog).
host:onUnifiedAnnotationsReady()
expect(#scheduled == 1 and scheduled[1].delay == 3, "opening schedules the automatic work once, 3 s on")
drain()
expect(#launched == 1 and launched[1].kind == "annotation" and #network == 0, "downloads in the worker")
finish_worker(1)
expect(network[1] == "underlines:1" and network[3] == "underlines:2", "the current chapter, then the next")
expect(store:get("auto", "source_status", "1") and store:get("auto", "source_status", "2")
    and not store:get("auto", "source_status", "3"), "only those two")
expect(tonumber(store:get("auto", "source_status", "1").fetched_at), "the download time is kept")

-- Downloaded: matched in the reader, in pieces, without network or dialog.
local requests = #network
drain()
expect(#network == requests and #shown == 0, "matching uses no network and shows nothing")
expect(store:get("auto", "projection", "auto:1") and store:get("auto", "projection", "auto:2"),
    "both chapters matched")
expect(#launched == 1 and not host._external_annotation_sync, "nothing left to do")

-- Into chapter 3: the reader's new chapter is noticed once.
host:_noticeAnnotationChapter(1)
expect(#scheduled == 0, "the same chapter: nothing")
xpointer = "chapter3"
host:_noticeAnnotationChapter(3)
host:_noticeAnnotationChapter(3)
expect(#scheduled == 1 and scheduled[1].delay == 2, "a new chapter schedules once, 2 s on")
drain()
expect(#launched == 2, "chapter 3 downloaded in the worker")
local before = #network
finish_worker(2)
expect(#network == before + 2 and network[before + 1] == "underlines:3", "the last chapter of the file: just it")
drain()
expect(store:get("auto", "projection", "auto:3"), "chapter 3 matched")

-- A page turned or text being selected: matching waits.
host._annotation_input_at = os.time()
expect(host:_annotationInputWait() > 0, "just turned: wait")
host._annotation_input_at = os.time() - 10
expect(host:_annotationInputWait() == 0, "long ago: go on")
host.ui.highlight = { selected_text = { text = "x" } }
expect(host:_annotationInputWait() > 0, "selecting: wait")
host.ui.highlight = nil

-- A week later the chapter's underlines and thoughts are fetched again.
local status = store:get("auto", "source_status", "3")
status.fetched_at = os.time() - 8 * 24 * 3600
store:put("auto", "source_status", "3", status, "3")
host:automateAnnotations("test")
expect(#launched == 3, "a week-old chapter is downloaded again")
before = #network
finish_worker(3)
expect(network[before + 1] == "underlines:3"
    and os.time() - store:get("auto", "source_status", "3").fetched_at < 60, "fetched again, dated now")
drain()

-- Offline: what is downloaded is still matched; nothing is downloaded.
context.statuses = {}
store:put("auto", "status", "auto:3", nil)
store:put("auto", "projection", "auto:3", nil)
online = false
local launches = #launched
expect(host:automateAnnotations("test") == "match", "offline: matching only")
drain()
expect(#launched == launches and store:get("auto", "projection", "auto:3"), "matched offline")
online = true

-- Hidden, or another job running: nothing starts.
cache.show_annotations = false
store:put("auto", "source_status", "3", nil)
expect(host:automateAnnotations("test") == nil and #scheduled == 0 and #launched == launches, "hidden: nothing")
cache.show_annotations = nil
host._external_annotation_sync = { manual = true }
expect(host:automateAnnotations("test") == nil, "a job running: nothing")
host._external_annotation_sync = nil
-- Asked while another job runs (here a next-chapter prefetch, not automatic): when that job
-- ends, the automatic work runs after all.
host:prefetchChapterAnnotations({ book_id = "auto" }, { chapterUid = "4" })
expect(#launched == launches + 1, "a prefetch is running")
expect(host:automateAnnotations("chapter") == nil and #scheduled == 0, "asked meanwhile: waits")
finish_worker(#launched)
expect(#scheduled == 1, "the prefetch's end runs what was asked")
scheduled = {}

-- No background process available: nothing runs on the reader's thread instead.
worker_available = false
requests = #network
host:automateAnnotations("test")
drain()
expect(#network == requests and not host._external_annotation_sync, "no fallback to the reader's thread")
worker_available = true

-- Turning underlines on (or a thought link without data): no 开始匹配 dialog, the automatic
-- work starts.
scheduled = {}
expect(host:ensureAnnotationDisplay() == false and #shown == 0, "no dialog")
expect(#scheduled == 1 and scheduled[1].delay <= 0.1, "the automatic work is scheduled at once")
scheduled = {}

print(("annotation_automatic_spec: %d checks"):format(checks))
