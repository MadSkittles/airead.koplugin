-- Unit tests for airead/lib/reader_anchor.lua against a fake crengine document.
-- Run from the repo root with:
--   luajit spec/reader_anchor_spec.lua
package.path = "./?.lua;" .. package.path
local Anchor = require("airead.lib.reader_anchor")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function utf8_chars(text)
    local chars, i = {}, 1
    while i <= #text do
        local b = text:byte(i)
        local size = b < 128 and 1 or b < 224 and 2 or b < 240 and 3 or 4
        chars[#chars + 1] = text:sub(i, i + size - 1)
        i = i + size
    end
    return chars
end

-- A fake CreDocument: one DocFragment per string. XPointers are
-- "/body/DocFragment[N]/body/text().K" (K characters into the fragment); every visible
-- character is a word; each character is 10 units tall.
local function fake_document(fragments)
    local doc = { frags = {}, starts = {}, selection_cleared = 0 }
    local total = 0
    for n, text in ipairs(fragments) do
        doc.frags[n] = utf8_chars(text)
        doc.starts[n] = total
        total = total + #doc.frags[n]
    end
    doc.info = { doc_height = total * 10 }
    -- Like crengine, a lone DocFragment is written without an index.
    local function xp(n, k)
        if #fragments == 1 then return ("/body/DocFragment/body/text().%d"):format(k) end
        return ("/body/DocFragment[%d]/body/text().%d"):format(n, k)
    end
    local function parse(pointer)
        pointer = tostring(pointer):gsub("^/body/DocFragment/", "/body/DocFragment[1]/")
            :gsub("^/body/DocFragment$", "/body/DocFragment[1]")
        local n, k = pointer:match("^/body/DocFragment%[(%d+)%]/body/text%(%)%.(%d+)$")
        if n then return tonumber(n), tonumber(k) end
        n = pointer:match("^/body/DocFragment%[(%d+)%]$")
        return tonumber(n), 0
    end
    local function visible(char) return char and not char:match("^%s$") end
    doc.xp = xp
    function doc:getXPointer() return self.current end
    function doc:isXPointerInDocument(pointer)
        local n = parse(pointer)
        return n ~= nil and self.frags[n] ~= nil
    end
    function doc:getPosFromXPointer(pointer)
        local n, k = parse(pointer)
        return (self.starts[n] + k) * 10
    end
    function doc:getNextVisibleWordEnd(pointer)
        local n, k = parse(pointer)
        while self.frags[n] do
            for j = k + 1, #self.frags[n] do
                if visible(self.frags[n][j]) then return xp(n, j) end
            end
            n, k = n + 1, 0
        end
        return nil
    end
    function doc:getPrevVisibleWordStart(pointer)
        local n, k = parse(pointer)
        while self.frags[n] do
            for j = k, 1, -1 do
                if visible(self.frags[n][j]) then return xp(n, j - 1) end
            end
            n = n - 1
            k = self.frags[n] and #self.frags[n] or 0
        end
        return nil
    end
    function doc:getTextFromXPointers(a, b)
        local na, ka = parse(a)
        local nb, kb = parse(b)
        local pieces = {}
        for n = na, nb do
            local from = n == na and ka + 1 or 1
            local to = n == nb and kb or #self.frags[n]
            if n > na then pieces[#pieces + 1] = "\n" end
            pieces[#pieces + 1] = table.concat(self.frags[n], "", from, to)
        end
        return table.concat(pieces)
    end
    function doc:findAllText(pattern, _case_insensitive, context, max_hits)
        self.searches = (self.searches or 0) + 1
        local hits, needle = {}, utf8_chars(pattern)
        for n, chars in ipairs(self.frags) do
            for j = 1, #chars - #needle + 1 do
                local same = true
                for m = 1, #needle do
                    if chars[j + m - 1] ~= needle[m] then same = false break end
                end
                if same then
                    local hit = { start = xp(n, j - 1), ["end"] = xp(n, j - 1 + #needle) }
                    if context and context > 0 then
                        local first, words = j, 0
                        while first > 1 and words < context do
                            first = first - 1
                            if visible(chars[first]) then words = words + 1 end
                        end
                        hit.prev_text = table.concat(chars, "", first, j - 1)
                    end
                    hits[#hits + 1] = hit
                end
                if #hits >= max_hits then return hits end
            end
        end
        return #hits > 0 and hits or nil
    end
    function doc:clearSelection() self.selection_cleared = self.selection_cleared + 1 end
    return doc
end

-- Spine: a cover page, then two chapters (KOReader joins paragraphs with line breaks).
local doc = fake_document({
    "",
    "第一章 启程\n窗外的风雨。他说：“走吧。”\n我们出发了，天色还早。\n窗外的风雨。",
    "第二章 归途\n窗外的风雨。又是一段很长的文字。",
})

expect(Anchor.fragment_of("/body/DocFragment[12]/body/p[3]/text().5") == 12, "fragment index")
expect(Anchor.fragment_of("/body/p[3]") == nil, "no fragment outside EPUBs")
expect(Anchor.fragment_count(doc) == 3, "fragment count")

-- The reading position is the top of the page: the text after it and before it, inside its
-- chapter only.
doc.current = doc.xp(2, 22) -- "我们出发了…"
local anchor = assert(Anchor.capture(doc))
expect(anchor.fragment == 2 and anchor.fragment_count == 3, "anchor fragment")
expect(anchor.forward:sub(1, #"我们出发了") == "我们出发了", "forward text: " .. anchor.forward)
expect(anchor.forward:find("窗外的风雨。", 1, true), "forward runs over the line break")
expect(not anchor.forward:find("第二章", 1, true), "forward stops at the chapter end")
expect(anchor.backward:sub(-#"走吧。”") == "走吧。”", "backward ends at the position: " .. anchor.backward)
expect(anchor.backward:find("第一章", 1, true), "backward reaches the chapter start")
expect(anchor.at_start == false, "not at the chapter start")
local start2, end2 = doc:getPosFromXPointer(doc.xp(2, 0)), doc:getPosFromXPointer(doc.xp(3, 0))
expect(math.abs(anchor.fragment_fraction - (doc:getPosFromXPointer(doc.current) - start2) / (end2 - start2)) < 1e-9,
    "fraction of the chapter by position")

doc.current = doc.xp(3, 0)
anchor = assert(Anchor.capture(doc))
expect(anchor.at_start == true and anchor.backward == "", "first page of a chapter")
expect(anchor.fragment == 3 and anchor.forward:find("第二章", 1, true), "chapter start anchor")
expect(anchor.fragment_fraction == 0, "chapter start fraction")

doc.current = "/body/p[2]/text().0"
expect(Anchor.capture(doc) == nil, "not a DocFragment position")

-- The chapter of a DocFragment: a cover page (one fragment more than chapters) shifts them;
-- an unknown layout gives both neighbours to try.
local uids = { "11", "22" }
expect(table.concat(Anchor.chapter_candidates(uids, 2, 3), ",") == "11", "cover page: shifted")
expect(table.concat(Anchor.chapter_candidates(uids, 2, 2), ",") == "22", "no cover page")
expect(table.concat(Anchor.chapter_candidates(uids, 2, 7), ",") == "22,11", "unknown layout: both")
expect(#Anchor.chapter_candidates(uids, 1, 3) == 0, "the cover page is no chapter")
expect(Anchor.fragment_for(uids, "22", 3) == 3 and Anchor.fragment_for(uids, "22", 2) == 2, "fragment of a chapter")
expect(Anchor.fragment_for(uids, "99", 3) == nil, "chapter not in this file")
expect(Anchor.fragment_for(uids, "22", 7) == nil, "spine does not match the chapters: no guess")
expect(Anchor.text_prefix("  我们出发了，\n天色 还早。", 8) == "我们出发了， 天色", "text prefix")

-- Jumping to a cloud position.
local target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "11", at_start = true })
expect(target.how == "start" and target.xpointer == "/body/DocFragment[2]", "chapter start")

-- Text at the position: the occurrence in the chapter nearest the expected place (the same
-- sentence also opens the chapter and the next chapter).
target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "11", text = "窗外的风雨。", within = 0.9 })
expect(target.how == "text" and target.xpointer == doc.xp(2, 34), "nearest occurrence: " .. tostring(target.xpointer))
target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "11", text = "窗外的风雨。", within = 0.1 })
expect(target.xpointer == doc.xp(2, 7), "nearest occurrence near the start")
target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "22", text = "窗外的风雨。", within = 0 })
expect(target.xpointer == doc.xp(3, 7), "only hits inside the target chapter")
expect(doc.selection_cleared > 0, "search marks are cleared")

-- Repeated text: the text before the position decides over the expected place.
target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "11", text = "窗外的风雨。",
    before = "天色还早。", within = 0.1 })
expect(target.xpointer == doc.xp(2, 34), "text before the position: " .. tostring(target.xpointer))
target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "11", text = "窗外的风雨。",
    before = "第一章启程", within = 0.9 })
expect(target.xpointer == doc.xp(2, 7), "text before the position (chapter title)")

-- Text that runs past what the reader shows (another paragraph): a shorter prefix.
local searches = doc.searches
target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "11", text = "我们出发了，天色还早。窗外", within = 0.5 })
expect(target.how == "text" and target.xpointer == doc.xp(2, 22), "prefix probe")
expect(doc.searches - searches >= 2, "full text tried first")

-- Not found: the expected place inside the chapter, as a percent of the document.
target = Anchor.find(doc, { document_chapters = uids, chapter_uid = "22", text = "不存在的文字", within = 0.5 })
local expected = (end2 + (doc.info.doc_height - end2) * 0.5) / doc.info.doc_height * 100
expect(target.how == "fraction" and math.abs(target.percent - expected) < 1e-9, "fraction fallback: " .. tostring(target.percent))
expect(Anchor.find(doc, { document_chapters = uids, chapter_uid = "99", within = 0.5 }) == nil, "unknown chapter")

-- A one-chapter file: crengine writes "/body/DocFragment/..." (no index) for its only
-- DocFragment.
local single = fake_document({ "第一章 启程\n窗外的风雨。他说：“走吧。”\n我们出发了，天色还早。" })
expect(Anchor.fragment_of("/body/DocFragment/body/p[7]/text().0") == 1, "lone DocFragment")
expect(Anchor.fragment_of("/body/DocFragment") == 1, "lone DocFragment element")
single.current = single.xp(1, 21)
anchor = assert(Anchor.capture(single))
expect(anchor.fragment == 1 and anchor.fragment_count == 1, "single chapter fragment")
expect(anchor.forward:sub(1, #"我们出发了") == "我们出发了" and anchor.backward:find("走吧", 1, true), "single chapter text")
expect(table.concat(Anchor.chapter_candidates({ "7" }, anchor.fragment, anchor.fragment_count), ",") == "7",
    "single chapter candidate")
target = Anchor.find(single, { document_chapters = { "7" }, chapter_uid = "7", text = "我们出发了", within = 0.5 })
expect(target.how == "text" and target.xpointer == single.xp(1, 22), "single chapter search")

print(("reader_anchor_spec: %d checks"):format(checks))
