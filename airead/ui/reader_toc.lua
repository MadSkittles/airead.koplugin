--[[--
Reader 目录 (☰ in the reading toolbar, plugin mixin). Books read one chapter file at a
time list the WeRead chapter list (tapping a chapter opens it, like 上一章 / 下一章);
full-book files list KOReader's TOC and jump inside the document, recording the origin
for 「‹ 返回原进度」. The page itself is airead/ui/app/toc_page.lua.
]]

local Event = require("ui/event")
local TocModel = require("airead.lib.app.toc_model")

local M = {}

--- Entries for the 目录 page (airead.lib.app.toc_model).
function M:weReadTocEntries()
    local chapter = self:chromeChapterContext()
    if chapter and not chapter.full_book and chapter.index then
        return TocModel.from_chapters(chapter.chapters, chapter.index)
    end
    local toc = self.ui and self.ui.toc
    if not toc then return {} end
    toc:fillToc()
    return TocModel.from_toc(toc.toc, self.ui:getCurrentPage())
end

function M:weReadTocTitle()
    local book = self:chromeBook()
    if book and book.title and book.title ~= "" then return book.title end
    local props = self.ui and self.ui.doc_props
    return props and props.display_title or ""
end

function M:jumpToWeReadTocEntry(shell, entry)
    if shell then shell:close() end
    if not entry then return end
    local chapter = entry.chapter and self:chromeChapterContext()
    if entry.chapter and (not entry.current or (chapter and chapter.range)) then
        -- Another chapter, or (in a 章节版 file) the start of this one: the reader may come back.
        return self:appOpenChapterNow(chapter and chapter.book or self:chromeBook(), entry.chapter, { remember = true })
    end
    if self.ui.link then self.ui.link:addCurrentLocationToStack() end
    if entry.chapter then
        -- The open chapter file: back to its start.
        self.ui:handleEvent(Event:new("GotoPage", 1))
    elseif entry.xpointer and self.ui.rolling then
        self.ui:handleEvent(Event:new("GotoXPointer", entry.xpointer, entry.xpointer))
    elseif entry.page then
        self.ui:handleEvent(Event:new("GotoPage", entry.page))
    end
end

function M:chromeShowToc()
    return self:chromeShowPage(require("airead.ui.app.toc_page"):new(self))
end

--- The notes page in 仅显示书签 mode (the 目录 page's bookmark icon).
function M:showWeReadBookmarks()
    local page = require("airead.ui.app.notes_page"):new(self)
    page.only_bookmarks = true
    return self:chromeShowPage(page)
end

return M
