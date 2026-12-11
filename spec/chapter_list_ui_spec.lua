-- Focused tests for paginated chapter actions and the 下载章节范围 picker: tap the first and the
-- last chapter, the chapters between are downloaded into one file.

package.path = "./?.lua;" .. package.path

local function empty_module() return {} end
local catalog_view_data
local catalog_view_callbacks
package.preload["airead.ui.chapter_list_view"] = function()
    return {
        show = function(data, callbacks)
            catalog_view_data = data
            catalog_view_callbacks = callbacks
            return {}
        end,
    }
end
package.preload["airead.lib.book_reviews"] = function()
    return { format_date = function() return "" end }
end
package.preload["airead.ui.book_reviews_view"] = empty_module
package.preload["ui/widget/buttondialog"] = empty_module
package.preload["ui/widget/confirmbox"] = empty_module
package.preload["airead.lib.content"] = empty_module
package.preload["ui/widget/infomessage"] = empty_module
package.preload["ui/widget/inputdialog"] = empty_module
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end }
end
package.preload["ui/widget/progressbardialog"] = empty_module
package.preload["ui/widget/textviewer"] = empty_module
package.preload["airead.lib.protocol"] = empty_module

local closed = 0
local existing_files = {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, callback) callback() end,
        close = function() closed = closed + 1 end,
    }
end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        T = function(text, ...)
            local values = { ... }
            return (text:gsub("%%(%d+)", function(index)
                return tostring(values[tonumber(index)] or "")
            end))
        end,
        log_error = tostring,
        display_error = tostring,
        file_exists = function(path) return existing_files[path] == true end,
    }
end

G_reader_settings = {
    readSetting = function(_self, key)
        return key == "items_per_page" and 5 or nil
    end,
}

local Library = require("airead.ui.library")

local checks, failures = 0, 0
local function expect(value, label)
    checks = checks + 1
    if not value then
        failures = failures + 1
        print("FAIL " .. label)
    end
end

local chapters = {}
for index = 1, 7 do
    chapters[index] = {
        chapterUid = index,
        title = "Chapter " .. tostring(index),
        wordCount = index * 100,
    }
end

local shown = {}
local fake_menu = {
    updateItems = function() end,
    switchItemTable = function() end,
}
local downloaded_options
local returned_to_parent = false
local opened_chapter
local single_chapter_refresh
local host = {
    safeCallback = function(_self, _label, callback) return callback end,
    loadChapters = function(_self, _book, callback) callback(chapters) end,
    showList = function(_self, title, items, _empty, options)
        shown[#shown + 1] = { title = title, items = items, options = options }
        return fake_menu
    end,
    downloadChapterRange = function(_self, _book, _chapters, first, last, on_done)
        downloaded_options = { first = first, last = last, on_done = on_done }
    end,
    showTransientInfo = function() end,
    openChapter = function(_self, _book, chapter, on_downloaded)
        opened_chapter = chapter
        single_chapter_refresh = on_downloaded
    end,
}
for key, value in pairs(Library) do
    if host[key] == nil then host[key] = value end
end

local persisted_books = {}
host.settings = {
    get = function(_self, key, default)
        if key == "books" then return persisted_books end
        return default
    end,
}
local book = { bookId = "book-1", title = "Book", cached_chapters = {} }
host:showChapterList(book)
expect(catalog_view_data.title == "Book" and #catalog_view_data.chapters == 7,
    "chapter catalog view receives the title and all chapters")
expect(catalog_view_data.chapters[1].status == "100 words",
    "chapter catalog preserves the right-side word-count status")
expect(type(catalog_view_callbacks.on_refresh) == "function"
    and type(catalog_view_callbacks.on_select_download) == "function",
    "chapter catalog keeps refresh and multi-download actions")
catalog_view_callbacks.on_select(chapters[1])
expect(opened_chapter == chapters[1], "chapter row opens the selected chapter")
expect(type(single_chapter_refresh) == "function",
    "chapter row passes a post-download refresh callback")

host:showChapterDownloadSelection(book, chapters, function()
    returned_to_parent = true
    host:showChapterList(book)
end)
local selection_menu = shown[1]
expect(selection_menu.items[1].text_func() == "Tap the first and the last chapter to download",
    "selection page starts with a distinct download action")
expect(selection_menu.items[6].text_func() == selection_menu.items[1].text_func(),
    "download action repeats at the top of the second page")

-- Rows 2..5 are chapters 1..4; row 7 (second page) is chapter 5.
selection_menu.items[3].callback()
expect(selection_menu.items[3].text_func():find("[✓]", 1, true) == 1
    and selection_menu.items[3].mandatory_func() == "First", "the first chapter of the range")
expect(selection_menu.items[1].text_func() == "[Download] Chapters 2–2 (1)", "one chapter so far")
selection_menu.items[7].callback()
expect(selection_menu.items[7].mandatory_func() == "Last" and selection_menu.items[4].text_func():find("[✓]", 1, true) == 1
    and selection_menu.items[2].text_func():find("[  ]", 1, true) == 1, "the chapters between are in it")
expect(selection_menu.items[1].text_func() == "[Download] Chapters 2–5 (4)", "the range")
selection_menu.items[2].callback()
expect(selection_menu.items[1].text_func() == "[Download] Chapters 1–1 (1)", "a third tap starts again")
selection_menu.items[2].callback()
expect(selection_menu.items[1].text_func() == "Tap the first and the last chapter to download",
    "tapping the first chapter again clears it")
selection_menu.items[5].callback()
selection_menu.items[3].callback()
expect(selection_menu.items[1].text_func() == "[Download] Chapters 2–4 (3)", "picked backwards")

selection_menu.items[1].callback()
expect(downloaded_options and downloaded_options.first == 2 and downloaded_options.last == 4,
    "the range is downloaded into one file")
expect(closed == 1, "the picker closes")
existing_files["/cache/chapter-1.epub"] = true
persisted_books["book-1"] = {
    cached_chapters = { ["1"] = "/cache/chapter-1.epub" },
}
downloaded_options.on_done(true)
expect(returned_to_parent, "a successful download returns to the parent list")
expect(catalog_view_data.chapters[1].status == "Cached",
    "a successful download refreshes cached chapter status")

-- The 章节版 file open in the reader has a new version waiting with more chapters (a download
-- joined them while it is read, airead.lib.range_files): they are downloaded and open from it,
-- so both lists call them cached, as they do once the reader lets go of the file.
local RangeFiles = require("airead.lib.range_files")
local open_path = "/cache/range.epub"
existing_files[open_path] = true
local reading = { bookId = "book-1", book_id = "book-1", title = "Book",
    cached_ranges = { { path = open_path, name = "range", uids = { "1", "2" } } },
    cached_chapters = { ["1"] = open_path, ["2"] = open_path } }
local grown = { first = 1, last = 4, name = "range", absorbs = {}, chapters = {} }
for index = 1, 4 do grown.chapters[index] = { chapter = chapters[index], index = index } end
RangeFiles.install(reading, "book-1", grown, { path = open_path, pending = open_path .. ".new" },
    { is_open = function(path) return path == open_path end })
shown = {}
host:showChapterDownloadSelection(reading, chapters)
local picker = shown[1]
-- Rows 2..5 are chapters 1..4; row 7 (second page) is chapter 5.
expect(picker.items[4].mandatory_func() == "Cached" and picker.items[5].mandatory_func() == "Cached",
    "the picker: chapters of the waiting version are cached")
expect(picker.items[7].mandatory_func() == "500 words", "the picker: a chapter not downloaded is not")
persisted_books["book-1"] = reading
host:showChapterList(reading)
expect(catalog_view_data.chapters[3].status == "Cached" and catalog_view_data.chapters[4].status == "Cached",
    "the chapter list: chapters of the waiting version are cached")
expect(catalog_view_data.chapters[5].status == "500 words", "the chapter list: not the others")
expect(reading.cached_chapters["3"] == nil, "the record itself waits for the reader")
RangeFiles._reset()

print(string.format(
    "chapter_list_ui_spec: %d checks, %d failure(s)", checks, failures))
os.exit(failures == 0 and 0 or 1)
