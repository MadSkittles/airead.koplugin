-- 目录 page model: entries from the WeRead chapter list or KOReader's TOC, collapsing,
-- title search and the page that shows the current chapter.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Toc = require("airead.lib.app.toc_model")

-- WeRead chapter list (one file per chapter): levels and the open chapter.
local chapters = {
    { chapterUid = 1, title = "封面", level = 1 },
    { chapterUid = 2, title = "版权信息", level = 1 },
    { chapterUid = 3, title = "第一篇 自卑与超越", level = 1 },
    { chapterUid = 4, title = "第二章 心灵与肉体", level = 2 },
    { chapterUid = 5, title = "第四章 早期记忆", level = 2 },
    { chapterUid = 6, title = "第五章 梦", level = 3 },
    { chapterUid = 7, title = "后记" },
}
local entries = Toc.from_chapters(chapters, 5)
expect(#entries == 7 and entries[5].current and not entries[4].current, "open chapter is current")
expect(entries[4].level == 2 and entries[7].level == 1, "levels (missing level = 1)")
expect(entries[4].chapter == chapters[4], "an entry keeps its chapter")

local rows = Toc.rows(entries, {})
expect(#rows == 7, "everything expanded by default")
expect(rows[3].has_children and rows[3].expanded and not rows[4].has_children, "parent marks")
expect(rows[1].depth == 0 and rows[4].depth == 1 and rows[6].depth == 2, "depth below the top level")

-- Collapsing a parent hides its whole subtree but not the next siblings.
rows = Toc.rows(entries, { collapsed = { [3] = true } })
expect(#rows == 4 and rows[3].index == 3 and not rows[3].expanded and rows[4].index == 7, "collapsed subtree")
rows = Toc.rows(entries, { collapsed = { [5] = true } })
expect(#rows == 6 and rows[5].index == 5 and rows[6].index == 7, "nested collapse")

-- Search: plain, case-insensitive title match over all entries; no chevrons.
rows = Toc.rows(entries, { keyword = "记忆", collapsed = { [3] = true } })
expect(#rows == 1 and rows[1].index == 5 and rows[1].entry.current and not rows[1].has_children, "search")
expect(rows[1].depth == 1, "search keeps the indentation")
expect(#Toc.rows({ { title = "Chapter One", level = 1 } }, { keyword = "chapter" }) == 1, "case-insensitive")
expect(#Toc.rows(entries, { keyword = "(" }) == 0, "keyword is plain text, not a pattern")

-- KOReader TOC (full-book EPUB): depth is the level; the current entry is the last one at
-- or before the current page.
local toc = {
    { title = "  A ", depth = 1, page = 1, xpointer = "x1" },
    { title = "B", depth = 2, page = 5, xpointer = "x2" },
    { title = "C", depth = 1, page = 9, xpointer = "x3" },
}
entries = Toc.from_toc(toc, 7)
expect(entries[2].current and not entries[1].current and not entries[3].current, "current by page")
expect(entries[1].title == "A" and entries[2].level == 2, "trimmed title, level")
expect(entries[3].xpointer == "x3" and entries[3].page == 9, "jump target kept")
expect(Toc.from_toc(toc, 9)[3].current, "current from its first page")

-- The list opens on the page that shows the current chapter.
local many = {}
for index = 1, 25 do many[index] = { title = "c" .. index, level = 1, current = index == 23 } end
expect(Toc.current_page(Toc.rows(many, {}), 10) == 3, "current chapter on page 3")
expect(Toc.current_page(Toc.rows(many, { keyword = "c1" }), 10) == 1, "no current row: first page")
print(("app_toc_model_spec: %d checks"):format(checks))
