-- Scenario (MOCK profile): the lock screen's cover for a book read chapter by chapter. Opening
-- a chapter keeps the book's cover in its folder (once); KOReader's own cover lookup (used by
-- the 封面 sleep screen and Book information) then returns it for the chapter file.
local dev = ...
local ReaderUI = require("apps/reader/readerui")
local Content = require("airead.lib.content")
assert(dev.plugin().settings.mock_endpoint, "mock-lockscreen-cover must run in the mock profile")

local record
dev.run{
    {0.5, function()
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2, function()
        local app = dev.plugin()
        record = app.settings:get("books", {})["900001"]
        dev.log("COVER record has a cover URL:", tostring(type(record) == "table" and record.cover ~= nil))
        local existing = record and Content.book_cover_path(app.settings, record)
        if existing then os.remove(existing) end
        -- Open chapter 3 by its downloaded file being removed first: the worker downloads it.
        local chapters = Content.fetch_catalog(app.client, { book_id = "900001" })
        local target = chapters[3]
        local cached = record and record.cached_chapters and record.cached_chapters[tostring(target.chapterUid)]
        if cached then os.remove(cached); record.cached_chapters[tostring(target.chapterUid)] = nil end
        app:appOpenChapterNow(record or { book_id = "900001", bookId = "900001" }, target)
    end},
    {10, function()
        local app = dev.plugin()
        local ui = ReaderUI.instance
        local file = ui and ui.document and ui.document.file
        local cover = record and Content.book_cover_path(app.settings, record)
        dev.log("COVER kept in the book's folder:", tostring(cover ~= nil), tostring(cover and cover:match("[^/]+$")))
        local bb = ui and ui.bookinfo and ui.bookinfo:getCoverImage(ui.document, file)
        dev.log("COVER KOReader's cover for the chapter file:", bb and (bb:getWidth() .. "x" .. bb:getHeight()) or "none")
        if bb then bb:free() end
        if ui then ui:onHome() end
        dev.done()
    end},
}
