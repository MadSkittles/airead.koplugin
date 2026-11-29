package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Source = require("airead.lib.annotation_source")
local SP = require("airead.lib.source_position")

-- WeRead's chapterOffset (co) counts UTF-16 units of the whole decoded chapter XHTML: tags,
-- the head and written entities included (verified on real progress with
-- scripts/verify_progress_offsets.py: co lands on the progress summary text).
local html = '<?xml version="1.0"?><html><head><title>第一章</title><style>p{x:1}</style></head>'
    .. '<body><h1>第一章 启程</h1><p>窗外的风&amp;雨。</p><p>他说：“走吧😀。” 我们出发。</p>'
    .. '<p>窗外的风&amp;雨。</p><p>Reading is a way.</p></body></html>'
local stream = SP.stream(Source.index(html))

local function utf16_offset_of(text, needle)
    local byte = assert(html:find(needle, 1, true))
    local units, i = 0, 1
    while i < byte do
        local b = html:byte(i)
        local size = b < 128 and 1 or b < 224 and 2 or b < 240 and 3 or 4
        units, i = units + (size == 4 and 2 or 1), i + size
    end
    return units
end

-- Positions are found from text around the reading position (KOReader's text: entities
-- decoded, whitespace and line breaks anywhere).
local p, why = SP.locate(stream, { forward = "他说：“走吧😀。”\n我们出发", backward = "风&雨。" })
expect(p, "located: " .. tostring(why))
expect(SP.offset(stream, p) == utf16_offset_of(html, "他说"), "co is the UTF-16 source offset of the first character")

-- After the emoji (2 UTF-16 units, 1 code point in the cached index) the offsets shift by one.
p = SP.locate(stream, { forward = "我们出发。", backward = "走吧😀。”" })
expect(SP.offset(stream, p) == utf16_offset_of(html, "我们出发"), "astral characters count twice")

-- Repeated text: the backward anchor picks the occurrence.
local first = SP.locate(stream, { forward = "窗外的风&雨。", backward = "第一章 启程" })
local second = SP.locate(stream, { forward = "窗外的风&雨。", backward = "我们出发。" })
expect(first and second and first < second, "duplicates resolved by the text before the position")
expect(SP.offset(stream, second) == utf16_offset_of(html, "窗外的风&amp;雨。</p><p>Reading"), "second occurrence offset")
local ambiguous, reason = SP.locate(stream, { forward = "窗外的风&雨。", backward = "" })
expect(ambiguous == nil and reason == "ambiguous", "ambiguous without context")
expect(select(2, SP.locate(stream, { forward = "不存在的文字", backward = "也不存在" })) == "not_found", "not found")

-- Forward text that runs past what the source has (e.g. KOReader shows an inserted label) is
-- shortened before giving up; the backward anchor alone also works at the end of a chapter.
p = SP.locate(stream, { forward = "Reading is a way.[1] 注释", backward = "风&雨。" })
expect(p and SP.offset(stream, p) == utf16_offset_of(html, "Reading"), "shortened forward anchor")
p = SP.locate(stream, { forward = "", backward = "我们出发。" })
expect(p and SP.offset(stream, p) == utf16_offset_of(html, "窗外的风&amp;雨。</p><p>Reading"),
    "backward anchor: the next visible character")

-- At the very start of the chapter (KOReader says so) the position is the first character;
-- WeRead writes co = 0 there.
expect(SP.locate(stream, { forward = "第一章 启程", backward = "", at_start = true }) == 1, "chapter start")
expect(SP.chapter_offset(stream, 1, true) == 0 and SP.chapter_offset(stream, 5, false) == SP.offset(stream, 5),
    "co: 0 at the chapter start, the source offset elsewhere")

-- Restoring a cloud position: the first visible character at or after co, a search snippet
-- (spaces kept, entities decoded, stopping at the end of the paragraph) and the fraction of
-- the chapter before it.
local co = utf16_offset_of(html, "我们出发")
local at = SP.index_at(stream, co)
expect(SP.offset(stream, at) == co, "index_at finds the character")
expect(SP.index_at(stream, co - 1) == at, "an offset inside markup moves to the next character")
expect(SP.snippet(stream, at, 30) == "我们出发。", "snippet stops at the paragraph end")
expect(SP.snippet(stream, SP.index_at(stream, utf16_offset_of(html, "Reading")), 10) == "Reading is a",
    "snippet keeps spaces and counts visible characters")
expect(SP.snippet(stream, SP.index_at(stream, utf16_offset_of(html, "窗外的风")), 5) == "窗外的风&", "entities decoded")
local within = SP.within(stream, at)
expect(within > 0.4 and within < 0.7, "fraction of the chapter before the position: " .. within)
expect(SP.within(stream, 1) == 0, "start fraction")
expect(SP.index_at(stream, 10 ^ 9) == stream.n, "past the end: the last character")

-- The progress summary WeRead stores: the visible text from the position on, running past the
-- end of the paragraph (nothing in between), spaces inside a paragraph kept.
expect(SP.summary(stream, at, 9) == "我们出发。窗外的风", "summary runs into the next paragraph")
expect(SP.summary(stream, SP.index_at(stream, utf16_offset_of(html, "Reading")), 9) == "Reading is",
    "summary keeps spaces inside a paragraph")
expect(SP.summary(stream, SP.index_at(stream, utf16_offset_of(html, "Reading")), 100) == "Reading is a way.",
    "summary stops at the end of the chapter")

-- A cloud position: the character at co when the stored summary is found there; otherwise
-- (another edition of the chapter, or an offset that older versions wrote in words) the
-- summary itself, nearest to co; co = 0 is the start of the chapter.
local i, how = SP.resolve(stream, co, "我们出发。窗外的风&雨。")
expect(i == at and how == "offset", "offset confirmed by the summary: " .. tostring(how))
i, how = SP.resolve(stream, 40, "我们出发。窗外的风&雨。")
expect(i == at and how == "summary", "summary corrects a wrong offset: " .. tostring(how))
local second_window = utf16_offset_of(html, "窗外的风&amp;雨。</p><p>Reading")
i, how = SP.resolve(stream, utf16_offset_of(html, "Reading"), "窗外的风&雨。")
expect(SP.offset(stream, i) == second_window and how == "summary", "repeated summary: the occurrence nearest co")
i, how = SP.resolve(stream, co, "")
expect(i == at and how == "offset", "no summary: the offset")
i, how = SP.resolve(stream, co, "山谷来信 · 离线测试")
expect(i == at and how == "offset_unverified", "summary not in the chapter (a book title): the offset")
i, how = SP.resolve(stream, 0, "第一章 启程")
expect(i == 1 and how == "start", "co = 0: the chapter start")

-- Book progress as the Web Reader computes it: floor(100 * (words before the chapter +
-- round(chapter words * fraction)) / total words).
expect(SP.book_percent(1000, 200, 400, 0.5) == 40, "40 %")
expect(SP.book_percent(1000, 0, 400, 0.996) == 39, "floor, not round")
expect(SP.book_percent(0, 0, 0, 0.5) == 0, "no catalog")

-- Long repeated passages (refrains; the mock book repeats every paragraph but its number):
-- 64 characters of text on each side still single out the position.
local QUOTE = "窗外的风穿过树梢，带来远处山谷的回声。"
local TAIL = "我们沿着小路慢慢前行，记下沿途的灯光、溪水和陌生人的问候。每一次翻页，都能看见新的文字。"
local parts = { "<html><head><title>第2章</title></head><body><h1>第2章</h1>" }
for n = 1, 18 do parts[#parts + 1] = ("<p>%s这是第2章的第%d段。%s</p>"):format(QUOTE, n, TAIL) end
parts[#parts + 1] = "</body></html>"
local repeated = table.concat(parts, "\n")
local repeated_stream = SP.stream(Source.index(repeated))
local function visible(text) return (text:gsub("<[^>]*>", "\n")) end
local function utf8_list(text)
    local chars = {}
    for char in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = char end
    return chars
end
local at_byte = assert(repeated:find("这是第2章的第12段。", 1, true)) + #"这是第2章的第12段。我们沿着小路慢慢前行，记下沿途的灯光、溪水和陌生人的问候。"
local after_chars = utf8_list(visible(repeated:sub(at_byte)))
local before_chars = utf8_list(visible(repeated:sub(1, at_byte - 1)))
local forward = table.concat(after_chars, "", 1, 70)
local backward = table.concat(before_chars, "", #before_chars - 69)
p = SP.locate(repeated_stream, { forward = forward, backward = backward })
local units = 0
for _char in repeated:sub(1, at_byte - 1):gmatch("[^\128-\191]") do units = units + 1 end
expect(p and SP.offset(repeated_stream, p) == units, "position inside a repeated passage")
expect(SP.before(repeated_stream, p, 13) == "灯光、溪水和陌生人的问候。", "text before the position")

-- Plain text books (TXT): offsets into the text itself.
local plain = SP.stream(Source.plain("第一行\n第二行有字"))
p = SP.locate(plain, { forward = "第二行有字", backward = "第一行" })
expect(SP.offset(plain, p) == 4, "plain text offsets")
print(("source_position_spec: %d checks"):format(checks))
