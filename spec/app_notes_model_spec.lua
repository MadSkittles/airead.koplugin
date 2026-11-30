-- 笔记 page model: KOReader annotations of the book as closed-source note rows.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Notes = require("airead.lib.app.notes_model")

local annotations = {
    { page = "/body/p[1]", chapter = "第四章 早期记忆", datetime = "d1" }, -- page bookmark
    { page = "/body/p[2]", pos0 = "/body/p[2]/text().0", pos1 = "/body/p[2]/text().9", chapter = "第四章 早期记忆",
        text = "对父亲感兴趣应该是发展的第二阶段。", datetime = "d2" },
    { page = "/body/p[3]", pos0 = "/body/p[3]/text().0", pos1 = "/body/p[3]/text().5", chapter = "第五章",
        text = "原文片段", note = "我的想法\n第二行", datetime = "d3" },
    { page = "/body/p[4]", pos0 = "/body/p[4]/text().0", pos1 = "/body/p[4]/text().5", chapter = "第五章",
        text = "公开的原文", note = "公开想法", datetime = "d4" },
}
local public = { ["d4|/body/p[4]/text().0"] = false }
local items = Notes.items(annotations, { privacy = function(id) return public[id] end })
expect(#items == 4, "all annotations listed")
expect(items[1].kind == "bookmark" and items[1].label == "Bookmark" and items[1].chapter == "第四章 早期记忆"
    and items[1].text == "" , "bookmark row")
expect(items[2].kind == "highlight" and items[2].label == "Highlight" and items[2].text == "对父亲感兴趣应该是发展的第二阶段。",
    "highlight row")
expect(items[3].kind == "thought" and items[3].label == "Private thought" and items[3].text == "我的想法 第二行"
    and items[3].quote == "原文片段", "private thought row (default private)")
expect(items[4].label == "Public thought", "public thought from the sync record")
expect(items[2].position == "/body/p[2]/text().0" and items[1].position == "/body/p[1]", "jump targets")

local only = Notes.items(annotations, { only_bookmarks = true })
expect(#only == 1 and only[1].kind == "bookmark", "only bookmarks")
expect(#Notes.items(nil) == 0, "no annotations")

-- Notes made in the WeRead app (gateway /book/bookmarklist and /review/list/mine, read-only):
-- underlines and thoughts on passages, with the chapter and where they start in it. Book
-- reviews without a passage are not notes. Shapes as on the service (scripts/verify_my_notes.py).
local marks = {
    updated = {
        { bookId = "1", chapterUid = 5, chapterIdx = 5, markText = "第五章里划的线", range = "120-131",
            bookmarkId = "1_5_120-131", type = 1, createTime = 300 },
        { bookId = "1", chapterUid = 4, chapterIdx = 4, markText = "对父亲感兴趣应该是发展的第二阶段。",
            range = "40-58", bookmarkId = "1_4_40-58", type = 1, createTime = 200 },
        { bookId = "1", chapterUid = 4, chapterIdx = 4, markText = "第四章靠前的一句", range = "10-18",
            bookmarkId = "1_4_10-18", type = 1, createTime = 100 },
    },
    removed = {},
    chapters = { { chapterUid = 4, chapterIdx = 4, title = "第四章 早期记忆" }, { chapterUid = 5, chapterIdx = 5, title = "第五章" } },
}
local reviews = { reviews = {
    { review = { reviewId = "r1", content = "手机上的想法", abstract = "第五章的原文", chapterUid = 5, range = "200-206",
        createTime = 400, isPrivate = 1 } },
    { review = { reviewId = "r2", content = "整本书的书评", star = 80, createTime = 500 } },
    { review = { reviewId = "r3", content = "公开的想法", abstract = "第四章另一处", chapterUid = 4, range = "70-76",
        createTime = 450 } },
} }
local cloud = Notes.cloud_rows(marks, reviews)
expect(#cloud == 5, "three underlines and two passage thoughts, no book review: " .. #cloud)
expect(cloud[1].chapter == "第四章 早期记忆" and cloud[1].text == "第四章靠前的一句" and cloud[1].start == 10,
    "book order: chapter, then where in it")
expect(cloud[2].start == 40 and cloud[3].kind == "thought" and cloud[3].text == "公开的想法"
    and cloud[3].quote == "第四章另一处" and cloud[3].label == "Public thought", "a public thought in chapter 4")
expect(cloud[4].chapter == "第五章" and cloud[4].kind == "highlight" and cloud[4].chapter_uid == 5, "then chapter 5")
expect(cloud[5].label == "Private thought" and cloud[5].anchor == "第五章的原文", "a private thought, found by its passage")
expect(cloud[1].anchor == "第四章靠前的一句" and cloud[1].cloud == true, "an underline is found by its own text")
expect(#Notes.cloud_rows(nil, nil) == 0, "nothing fetched yet")

-- Together with this device's notes: what was made here (and synced up) is listed once, and a
-- chapter's notes from the phone follow those made here.
local merged = Notes.merge(items, Notes.cloud_rows(marks, reviews), { "第四章 早期记忆", "第五章" })
local texts = {}
for _i, row in ipairs(merged) do texts[#texts + 1] = row.text end
expect(table.concat(texts, "|") == "|对父亲感兴趣应该是发展的第二阶段。|第四章靠前的一句|公开的想法|"
    .. "我的想法 第二行|公开想法|第五章里划的线|手机上的想法", table.concat(texts, "|"))
expect(#Notes.merge(nil, nil) == 0, "nothing at all")

-- Stats line: 已读 10% · 1 条笔记 · 阅读 97 分钟 (time omitted when unknown).
expect(Notes.stats("10%", 4, 97) == "Read 10% · 4 notes · 97 min read", Notes.stats("10%", 4, 97))
expect(Notes.stats("10%", 1, nil) == "Read 10% · 1 notes", Notes.stats("10%", 1, nil))
print(("app_notes_model_spec: %d checks"):format(checks))
