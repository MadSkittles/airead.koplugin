-- 章节版 files on disk: each chapter of a book's ranges is kept rendered in the book's range
-- workspace under its catalogue index (so a range can grow before or after it without fetching
-- it again), and a range's EPUB is packed from those files, one chapter in memory at a time,
-- numbered by its place in the range.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local archive_calls = {}
package.preload["logger"] = function() return { info = function() end, warn = function() end, err = function() end } end
package.preload["airead.lib.crypto"] = function()
    return { sha256_hex = function(data) return ("%08x"):format(#data) end }
end
package.preload["airead.lib.reader_state"] = function() return {} end
package.preload["airead.lib.protocol"] = function()
    return { reader_url = function(book_id) return "https://reader/" .. tostring(book_id) end }
end
package.preload["airead.lib.thoughts"] = function() return {} end
package.preload["ffi/util"] = function()
    return { purgeDir = function(path) return os.execute("rm -rf " .. string.format("%q", path)) end }
end
package.preload["lfs"] = function()
    local function quoted(path) return string.format("%q", path) end
    return {
        attributes = function(path, attribute)
            local probe = io.popen("test -d " .. quoted(path) .. " && echo directory || (test -f " .. quoted(path) .. " && echo file)")
            local mode = probe:read("*l")
            probe:close()
            return attribute == "mode" and mode or (mode and { mode = mode } or nil)
        end,
        dir = function(path)
            local listing = io.popen("ls -a " .. quoted(path))
            return function()
                local name = listing:read("*l")
                if not name then listing:close() end
                return name
            end
        end,
    }
end
package.preload["ffi/archiver"] = function()
    local Writer = {}
    function Writer:new() return setmetatable({}, { __index = self }) end
    function Writer:open(path)
        local file = assert(io.open(path, "wb"))
        file:write("archive")
        file:close()
        return true
    end
    function Writer:setZipCompression() return true end
    function Writer:addFileFromMemory(name, data)
        archive_calls[#archive_calls + 1] = { kind = "memory", name = name, data = data }
        return true
    end
    function Writer:addPath(name, path, recursive)
        archive_calls[#archive_calls + 1] = { kind = "path", name = name, path = path, recursive = recursive }
        return false
    end
    function Writer:close() end
    return { Writer = Writer }
end

local Content = require("airead.lib.content")
local root = os.tmpname()
os.remove(root)
assert(os.execute("mkdir -p " .. string.format("%q", root)))
local settings = { cache_dir = root, get = function(_self, _key, default) return default end }
local book = { book_id = "q", title = "庆余年", cache_dir = root }
local chapters = {}
for index = 1, 200 do chapters[index] = { chapterUid = 1000 + index, title = "第" .. index .. "章" } end

-- The workspace: chapters kept under their catalogue index, checked by their uid.
local ws = Content.open_range_workspace(settings, book)
expect(ws.path:find("/.airead-range", 1, true) and ws.text_dir and ws.asset_dir, "a range workspace in the book folder")
Content.save_range_chapter(ws, chapters[150], 150, "<p>一百五十</p>")
Content.save_range_chapter(ws, chapters[151], 151, "<p>一百五十一</p>")
expect(Content.range_chapter_exists(ws, chapters[150], 150), "kept")
expect(not Content.range_chapter_exists(ws, chapters[152], 150), "another chapter at that index is not it")
expect(not Content.range_chapter_exists(ws, chapters[152], 152), "not fetched yet")
Content.save_range_css(ws, "body{}")
expect(Content.load_range_css(ws) == "body{}", "the book's stylesheet kept")
local image = assert(io.open(ws.asset_dir .. "/a.jpg", "wb"))
image:write("\255\216\255\224 jpeg")
image:close()

-- The EPUB: chapter-001… by their place in the range, each read from its file when packed.
-- Named after the book: "<书名>【章节版】", the book's other 章节版 files "(2)", "(3)"... in the
-- order they were made (names keep the record's ids, "range", "range-2", ...).
local path = Content.range_epub_path(settings, book, "range")
expect(path:sub(-#"/庆余年【章节版】.epub") == "/庆余年【章节版】.epub", "named after the book: " .. path)
local second = Content.range_epub_path(settings, book, "range-2")
expect(second:sub(-#"/庆余年【章节版】(2).epub") == "/庆余年【章节版】(2).epub", "the second file: " .. second)
expect(second:match("^(.*)/") == path:match("^(.*)/"), "in the same folder")

-- The 完整版: "<书名>【完整版】". A book downloaded before keeps its file and name
-- ("<书名> - full.epub"), so KOReader keeps its reading position and highlights.
local dir = path:match("^(.*)/")
local full = Content.full_epub_path(settings, book)
expect(full == dir .. "/庆余年【完整版】.epub", "a new 完整版: " .. tostring(full))
local legacy = dir .. "/庆余年 - full.epub"
local legacy_file = assert(io.open(legacy, "wb"))
legacy_file:write("epub")
legacy_file:close()
expect(Content.full_epub_path(settings, book) == legacy, "the file already there keeps its name")
book.cached_full_book = legacy
expect(Content.full_epub_path(settings, book) == legacy, "as recorded")
os.remove(legacy)
expect(Content.full_epub_path(settings, book) == dir .. "/庆余年【完整版】.epub", "gone: the new name")
book.cached_full_book = "/elsewhere/庆余年 - full.epub"
expect(Content.full_epub_path(settings, book) == dir .. "/庆余年【完整版】.epub", "a record pointing elsewhere: the new name")
book.cached_full_book = nil
local out = Content.save_range_epub(settings, book, { { chapter = chapters[150], index = 150 },
    { chapter = chapters[151], index = 151 } }, ws, path .. ".new")
expect(out == path .. ".new", "written where it was asked")
local by_name = {}
for _i, call in ipairs(archive_calls) do by_name[call.name] = call end
expect(by_name["OEBPS/text/chapter-001.xhtml"] and by_name["OEBPS/text/chapter-001.xhtml"].data:find("一百五十</p>", 1, true),
    "the first chapter of the range")
expect(by_name["OEBPS/text/chapter-002.xhtml"] and by_name["OEBPS/text/chapter-002.xhtml"].data:find("一百五十一", 1, true),
    "the second")
expect(by_name["OEBPS/images"] and by_name["OEBPS/images"].kind == "path", "the images folder, whole")
expect(by_name["OEBPS/style.css"].data == "body{}", "the book's stylesheet")
expect(by_name["OEBPS/content.opf"].data:find("weread-q-range", 1, true), "its own identifier")
expect(not by_name["OEBPS/text/cover.xhtml"], "no cover page: the range's first chapter is DocFragment 1")
expect(book.annotation_documents == nil, "the book record is RangePlan.apply's, once the file is in place")

-- A chapter missing from the workspace cannot be packed.
local ok = pcall(Content.save_range_epub, settings, book, { { chapter = chapters[152], index = 152 } }, ws, path .. ".x")
expect(not ok, "missing chapter: an error, no file")

os.execute("rm -rf " .. string.format("%q", root))
print(("range_content_spec: %d checks"):format(checks))
