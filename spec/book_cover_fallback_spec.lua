-- The lock screen (KOReader's 封面 sleep screen) shows the WeRead cover for chapter files too.
-- A book read one chapter file at a time keeps one full-size cover in its folder
-- (Content.ensure_book_cover, fetched once); when a file has no cover of its own, KOReader's
-- cover lookup is given that one (airead.ui.book_cover_fallback). Whether a cover is shown at
-- all stays KOReader's setting.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "/book'"))
local function exists(path)
    local file = io.open(path, "rb")
    if file then file:close() return true end
    return false
end
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path, what)
            if path == dir .. "/book" then return what == "mode" and "directory" or { mode = "directory" } end
            if exists(path) then
                local file = io.open(path, "rb")
                local size = file:seek("end")
                file:close()
                if what == "mode" then return "file" end
                if what == "size" then return size end
                return { mode = "file", size = size }
            end
            return nil
        end,
        mkdir = function() return true end,
    }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.lib.crypto"] = function() return {} end
package.preload["airead.lib.reader_state"] = function() return {} end
package.preload["airead.lib.thoughts"] = function() return {} end
package.preload["airead.lib.protocol"] = function()
    return { normalize_cover_url = function(url) return url and url:gsub("^//", "https://") or nil end }
end

local Content = require("airead.lib.content")
local JPEG = "\255\216\255\224" .. string.rep("x", 200)
local requests = {}
local client = { get_binary = function(_self, url) requests[#requests + 1] = url return JPEG end }
local settings = { cache_dir = dir }
local book = { book_id = "900001", cache_dir = dir .. "/book", cover = "//res.weread.qq.com/cover.jpg" }

-- Fetched once per book, kept in its folder.
local path = Content.ensure_book_cover(client, settings, book)
expect(path == dir .. "/book/.airead-cover.jpg" and exists(path), "cover saved: " .. tostring(path))
expect(#requests == 1 and requests[1] == "https://res.weread.qq.com/cover.jpg", "fetched once")
expect(Content.ensure_book_cover(client, settings, book) == path and #requests == 1, "not fetched again")
-- Any file of the book finds it; files elsewhere do not.
expect(Content.book_cover_for_file(dir .. "/book/山谷来信 - 第一章.epub") == path, "a chapter file finds it")
expect(Content.book_cover_for_file(dir .. "/other.epub") == nil, "a file elsewhere does not")
expect(Content.book_cover_for_file(nil) == nil, "no file")
-- Not an image, or no cover URL: nothing saved.
local text_book = { book_id = "2", cache_dir = dir .. "/book2", cover = "https://x/c.jpg" }
local bad = { get_binary = function() return "<html>not found</html>" end }
expect(Content.ensure_book_cover(bad, settings, text_book) == nil, "not an image")
expect(Content.ensure_book_cover(client, settings, { book_id = "3", cache_dir = dir .. "/book" }) == path,
    "no URL: the cover already there is used")
expect(Content.ensure_book_cover(client, settings, { book_id = "4", cache_dir = dir .. "/none" }) == nil,
    "no URL, nothing there")

-- KOReader's cover lookup: its own result first; else the book's cover file.
local Fallback = require("airead.ui.book_cover_fallback")
local own = { file = "own" }
local BookInfo = { getCoverImage = function(_self, document, file)
    if (file or document.file) == "/has-cover.epub" then return own, nil end
    return nil
end }
local opened = {}
expect(Fallback.install(BookInfo, function(file)
    return file == "/chapter.epub" and "/book/.airead-cover.jpg" or nil
end, function(image) opened[#opened + 1] = image return { image = image } end), "installed")
expect(not Fallback.install(BookInfo, function() end, function() end), "installed once")
expect(BookInfo:getCoverImage(nil, "/has-cover.epub") == own and #opened == 0, "a file's own cover wins")
local bb, from = BookInfo:getCoverImage({ file = "/chapter.epub" })
expect(bb and bb.image == "/book/.airead-cover.jpg" and from == "/book/.airead-cover.jpg", "the book's cover")
expect(BookInfo:getCoverImage(nil, "/plain.epub") == nil, "no cover anywhere: as before")

os.execute("rm -rf '" .. dir .. "'")
print(("book_cover_fallback_spec: %d checks"):format(checks))
