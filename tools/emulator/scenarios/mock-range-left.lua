-- Scenario (MOCK profile, the mock's long_book control on): a chapter asked for in the reader
-- (as progress sync does when the cloud position is in a chapter not downloaded yet) is still
-- downloading when the reader goes back to the App. The download ends in the reader's plugin
-- instance: opening the chapter through the closed reader ended KOReader. Now nothing opens,
-- and the chapter is kept for later.
local dev = ...
assert(dev.plugin().settings.mock_endpoint, "mock-range-left must run in the mock profile")

local BOOK = "900201"
local UID

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function has_chapter(uid)
    local record = dev.plugin().settings:get_book(BOOK) or {}
    for _i, file in ipairs(record.cached_ranges or {}) do
        for _j, item in ipairs(file.uids or {}) do
            if tostring(item) == uid then return true end
        end
    end
    return false
end

-- A chapter after the hundredth not downloaded yet (each run downloads one).
for number = 1101, 1120 do
    if not has_chapter(tostring(number)) then UID = tostring(number) break end
end
assert(UID, "chapters 101..120 are all downloaded: clear the book's cache")

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        app:openAiReadApp("shelf")
        dev.log("LEFT before: chapter=" .. UID, "downloaded=" .. tostring(has_chapter(UID)))
        app:appStartReading({ bookId = BOOK, title = "长篇连载 · 章节版测试" })
    end},
    {7, function()
        local p = reader_plugin()
        assert(p, "the long book did not open")
        local record = p.settings:get_book(BOOK)
        local chapters = p:ensureChaptersLoaded(record)
        local chapter
        for _i, item in ipairs(chapters or {}) do
            if tostring(item.chapterUid) == UID then chapter = item end
        end
        p:openWeReadChapter(record, chapter)
        p:chromeExit()
    end},
    {25, function()
        local ReaderUI = require("apps/reader/readerui")
        local app = dev.plugin()
        dev.log("LEFT after: alive=true", "reader_open=" .. tostring(ReaderUI.instance ~= nil),
            "app=" .. tostring(app.app_shell ~= nil and not app.app_shell.closed),
            "downloaded=" .. tostring(has_chapter(UID)))
        if app.app_shell then app:closeAiReadApp() end
        dev.done()
    end},
}
