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

-- Stats line: 已读 10% · 1 条笔记 · 阅读 97 分钟 (time omitted when unknown).
expect(Notes.stats("10%", 4, 97) == "Read 10% · 4 notes · 97 min read", Notes.stats("10%", 4, 97))
expect(Notes.stats("10%", 1, nil) == "Read 10% · 1 notes", Notes.stats("10%", 1, nil))
print(("app_notes_model_spec: %d checks"):format(checks))
