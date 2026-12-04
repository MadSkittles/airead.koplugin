-- Focused tests for automatic opening after a progress-target chapter download.
-- Run from the repo root with:
--   lua spec/downloader_completion_spec.lua

package.path = "./?.lua;" .. package.path

local shown = {}
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_self, options) return options end }
end
package.preload["device"] = function()
    return {
        isKindle = function() return false end,
        isCervantes = function() return false end,
        isKobo = function() return false end,
    }
end
package.preload["pluginshare"] = function() return {} end
local scheduled = {}
package.preload["ui/uimanager"] = function()
    return {
        show = function(_self, widget) shown[#shown + 1] = widget end,
        preventStandby = function() end,
        allowStandby = function() end,
        scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end,
    }
end
package.preload["logger"] = function()
    return {
        info = function() end,
        warn = function() end,
        err = function() end,
    }
end
package.preload["ui/time"] = function()
    return { now = function() return 1000 end }
end
package.preload["ffi/util"] = function()
    return {
        template = function(text, ...)
            local values = { ... }
            return (text:gsub("%%(%d+)", function(index)
                return tostring(values[tonumber(index)] or "")
            end))
        end,
    }
end
local full_book_save_count = 0
local cover_fetches = 0
local saved_cover_data
local saved_options
package.preload["airead.lib.content"] = function()
    return {
        -- The book's cover kept once in its folder, for the lock screen.
        ensure_book_cover = function() cover_fetches = cover_fetches + 1 return "/cache/book/.airead-cover.jpg" end,
        save_chapter_epub = function(_settings, _book, chapter)
            return "/cache/book/chapter-" .. tostring(chapter.chapterUid) .. ".epub"
        end,
        save_book_epub = function(_settings, _book, _chapters, _bodies, _suffix, _assets, _css, cover_data, options)
            full_book_save_count = full_book_save_count + 1
            saved_cover_data = cover_data
            saved_options = options
            return "/cache/book/replacement-full.epub"
        end,
        -- "<书名>【完整版】", or the file the book already has.
        full_epub_path = function(_settings, book) return "/cache/book/" .. tostring(book.title) .. "【完整版】.epub" end,
    }
end
package.preload["airead.ui.download_dialog"] = function() return {} end
package.preload["airead.lib.i18n"] = function()
    return { tr = function(text) return text end }
end
package.preload["airead.lib.thoughts"] = function()
    return { is_download_enabled = function() return false end }
end
local Protocol = require("airead.lib.protocol")

local Downloader = require("airead.lib.downloader")
-- The diagnostics log keeps how each download ended (codes and counts only).
local Diagnostics = require("airead.lib.diagnostics")
local diagnostics_dir = os.tmpname()
os.remove(diagnostics_dir)
assert(os.execute("mkdir -p '" .. diagnostics_dir .. "'"))
Diagnostics.configure(diagnostics_dir)
local function download_lines()
    local file = io.open(diagnostics_dir .. "/diagnostics.log", "rb")
    if not file then return {} end
    local lines = {}
    for line in file:read("*a"):gmatch("[^\n]+") do lines[#lines + 1] = line:match("download_done.*") end
    file:close()
    return lines
end

local failures, checks = 0, 0
local function eq(got, want, label)
    checks = checks + 1
    if got ~= want then
        failures = failures + 1
        print(string.format("FAIL %s: got %s, want %s",
            label, tostring(got), tostring(want)))
    end
end

local stored_books
local live_books = {
    book = {
        book_id = "book",
        progress = 88,
        cached_chapters = { existing = "/cache/book/existing.epub" },
    },
}
local opened
local info_messages = {}
local completion_count = 0
local completion_ok
local completion_path
local settings = {
    get = function(_self, key)
        return key == "books" and live_books or nil
    end,
    set = function(_self, key, value)
        if key == "books" then
            stored_books = value
            live_books = value
        end
    end,
    flush = function() end,
}
local downloader = Downloader:new{
    settings = settings,
    client = {},
    refresh_shelf = function() end,
    open_file = function(path) opened = path end,
    show_info = function(text) info_messages[#info_messages + 1] = text end,
    show_transient = function() end,
}
local chapter = { chapterUid = 22, title = "Target" }
local download = {
    book = { book_id = "book", title = "Book" },
    chapters = { chapter },
    selected = { chapter },
    bodies = { ["22"] = "<p>body</p>" },
    assets = {},
    state = { css = "" },
    suffix = "chapter",
    index = 2,
    total = 1,
    failed = {},
    annotation_failed_batches = 0,
    single_chapter = true,
    open_on_complete = true,
    started_at = 999,
    on_complete = function(ok, path)
        completion_count = completion_count + 1
        completion_ok = ok
        completion_path = path
    end,
}

downloader:_step(download)

eq(completion_count, 1, "completion callback count")
eq(completion_ok, true, "completion success")
eq(completion_path, "/cache/book/chapter-22.epub", "completion path")
eq(opened, "/cache/book/chapter-22.epub", "automatically opened path")
eq(#shown, 0, "no redundant read-now dialog")
eq(cover_fetches, 1, "the book's cover fetched for the lock screen")
eq(stored_books.book.cached_chapters["22"],
    "/cache/book/chapter-22.epub", "target chapter persisted")
eq(stored_books.book.progress, 88,
    "download cache merge preserved newer reading progress")
eq(stored_books.book.cached_chapters.existing, "/cache/book/existing.epub",
    "download cache merge preserved unrelated chapter mappings")

local chapter_33 = { chapterUid = 33, title = "Other" }
live_books.book.cached_file = "/cache/book/full.epub"
live_books.book.cached_full_book = "/cache/book/full.epub"
local separate = {
    book = {
        book_id = "book",
        title = "Book",
        cached_file = "/cache/book/full.epub",
        cached_full_book = "/cache/book/full.epub",
    },
    chapters = { chapter, chapter_33 },
    selected = { chapter, chapter_33 },
    bodies = { ["22"] = "<p>22</p>", ["33"] = "<p>33</p>" },
    assets = {},
    assets_by_uid = { ["22"] = {}, ["33"] = {} },
    state = { css = "" },
    suffix = "chapters",
    index = 3,
    total = 2,
    failed = {},
    annotation_failed_batches = 0,
    separate_chapters = true,
    silent_completion = true,
    started_at = 999,
}
downloader:_step(separate)
eq(stored_books.book.cached_chapters["22"],
    "/cache/book/chapter-22.epub", "first selected chapter persisted separately")
eq(stored_books.book.cached_chapters["33"],
    "/cache/book/chapter-33.epub", "second selected chapter persisted separately")
eq(stored_books.book.cached_full_book, "/cache/book/full.epub",
    "partial download preserved the full-book cache")

local incomplete_full_completion_count = 0
local incomplete_full_completion_ok
local incomplete_full_completion_value
local incomplete_full = {
    book = {
        book_id = "book",
        title = "Book",
        cached_file = "/cache/book/full.epub",
        cached_full_book = "/cache/book/full.epub",
    },
    chapters = { chapter, chapter_33 },
    selected = { chapter },
    bodies = { ["22"] = "<p>22</p>" },
    assets = {},
    state = { css = "" },
    suffix = "full",
    index = 3,
    total = 2,
    failed = { "33" },
    annotation_failed_batches = 0,
    started_at = 999,
    on_complete = function(ok, value)
        incomplete_full_completion_count = incomplete_full_completion_count + 1
        incomplete_full_completion_ok = ok
        incomplete_full_completion_value = value
    end,
}
downloader:_step(incomplete_full)
eq(full_book_save_count, 0,
    "incomplete full-book download did not build a partial EPUB")
eq(stored_books.book.cached_full_book, "/cache/book/full.epub",
    "incomplete full-book download preserved the existing full cache")
eq(stored_books.book.cached_file, "/cache/book/full.epub",
    "incomplete full-book download preserved the compatibility cache alias")
eq(incomplete_full_completion_count, 1,
    "incomplete full-book completion callback count")
eq(incomplete_full_completion_ok, false,
    "incomplete full-book completion reported failure")
eq(incomplete_full_completion_value, "incomplete_full_book",
    "incomplete full-book completion reason")
eq(#info_messages, 1,
    "incomplete full-book failure was shown to the user")
local lines = download_lines()
eq(lines[1], "download_done chapters=1 failed=0 result=ok seconds=0 stage=chapter", "a finished chapter, logged")
eq(lines[2], "download_done chapters=2 failed=0 result=ok seconds=0 stage=chapters", "a silent one too")
eq(lines[3], "download_done chapters=1 failed=1 result=incomplete_full_book seconds=0 stage=full",
    "a failure, with its reason code")

local cover_base = "https://cdn.weread.qq.com/weread/cover/52/Example/"
for _, token in ipairs({ "s", "t6", "t12", "t9" }) do
    local source = cover_base .. token .. "_Example.jpg"
    local expected = cover_base .. "t9_Example.jpg"
    eq(Protocol.normalize_cover_url(source), expected, token .. " cover normalization")
    local requested_url
    downloader.client.get_binary = function(_self, url)
        requested_url = url
        return "synthetic cover bytes"
    end
    local full = {
        book = { book_id = "book", title = "Book", cover = source },
        chapters = { chapter }, selected = { chapter },
        bodies = { ["22"] = "<p>body</p>" }, assets = {}, state = { css = "" },
        suffix = "full", index = 2, total = 1, failed = {},
        annotation_failed_batches = 0, silent_completion = true, started_at = 999,
    }
    downloader:_step(full)
    eq(requested_url, expected, token .. " downloader requested upgraded cover")
    eq(saved_cover_data, "synthetic cover bytes", token .. " cover passed to EPUB packaging")
    eq(saved_options and saved_options.path, "/cache/book/Book【完整版】.epub",
        token .. " the whole book is written as <书名>【完整版】")
end
eq(Protocol.normalize_cover_url(nil), nil, "nil cover preserved")
eq(Protocol.normalize_cover_url(""), "", "empty cover preserved")
eq(Protocol.normalize_cover_url(false), false, "non-string cover preserved")
for _, url in ipairs({
    "https://example.com/cover.jpg",
    "https://example.com/books_Example.jpg",
    "https://example.com/small_Example.jpg",
    "https://example.com/t_Example.jpg",
    "https://example.com/twelve_Example.jpg",
}) do
    eq(Protocol.normalize_cover_url(url), url, "unrelated URL preserved: " .. url)
end

-- A download that ends while the device shows its lock screen (a Kindle may lock during a long
-- download) opens its book once the device is awake, not over the lock screen.
local device = require("device")
device.screen_saver_mode = true
opened = nil
downloader:_step({
    book = { book_id = "book", title = "Book" }, chapters = { chapter }, selected = { chapter },
    bodies = { ["22"] = "<p>body</p>" }, assets = {}, state = { css = "" }, suffix = "chapter",
    index = 2, total = 1, failed = {}, annotation_failed_batches = 0, single_chapter = true,
    open_on_complete = true, started_at = 999,
})
eq(opened, nil, "nothing opens over the lock screen")
eq(#scheduled, 2, "the shelf's cached marks and the book wait for the device to wake")
device.screen_saver_mode = false
while #scheduled > 0 do table.remove(scheduled, 1)() end
eq(opened, "/cache/book/chapter-22.epub", "opened once awake")

-- A free-form error is logged as "error" with its kind, never its text (it may name a path).
downloader:_notifyCompletion({ suffix = "chapter", selected = {}, failed = {} }, false,
    "save failed: /mnt/us/books/Some Title.epub: No space left on device")
eq(download_lines()[#download_lines()], "download_done chapters=0 failed=0 result=error stage=chapter",
    "the text of an error is left out")
Diagnostics.configure(nil)
os.execute("rm -rf '" .. diagnostics_dir .. "'")

print(string.format(
    "downloader_completion_spec: %d checks, %d failure(s)", checks, failures))
os.exit(failures == 0 and 0 or 1)
