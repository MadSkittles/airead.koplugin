--[[--
Precise WeRead reading positions inside a chapter (pure, no KOReader dependencies).

WeRead's chapterOffset ("co") counts UTF-16 units into the whole decoded chapter XHTML
(e_0 + e_1 + e_3, BOM removed): tags, the head and entities at their written length all
count, and the offset points at a visible character. Verified on real progress with
scripts/verify_progress_offsets.py; the method follows 觅阅 MiuRead.

stream(spans): visible, non-space characters of a chapter with their source offsets, built
from the span index cached for every downloaded chapter (airead.lib.annotation_source:
{ start, finish, text, plain } with code-point offsets; astral characters in the text are
counted twice here, as in UTF-16).
locate(stream, anchors): the character at a reading position, found from the text after
(anchors.forward) and before (anchors.backward) it as KOReader shows it.
]]

local SP = {}

-- Up to 64 characters of text on each side: long repeated passages (refrains) still single
-- out one place.
local MAX_ANCHOR, MIN_ANCHOR = 64, 4
local NAMED = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160" }
-- Ignored when matching: whitespace, NBSP, ideographic space, zero-width characters, BOM,
-- soft hyphen.
local IGNORED = {
    ["\194\160"] = true, ["\227\128\128"] = true, ["\226\128\139"] = true, ["\226\128\140"] = true,
    ["\226\128\141"] = true, ["\239\187\191"] = true, ["\194\173"] = true,
}

local function char_size(byte)
    if byte < 128 then return 1 elseif byte < 224 then return 2 elseif byte < 240 then return 3 end
    return 4
end

local function utf8_char(code)
    if code < 0x80 then return string.char(code) end
    if code < 0x800 then return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40) end
    if code < 0x10000 then
        return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40,
            0x80 + code % 0x40)
    end
    if code <= 0x10FFFF then
        return string.char(0xF0 + math.floor(code / 0x40000), 0x80 + math.floor(code / 0x1000) % 0x40,
            0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
    end
    return nil
end

local function decode_entity(name)
    if NAMED[name] then return NAMED[name] end
    local hex = name:match("^#[xX](%x+)$")
    local dec = name:match("^#(%d+)$")
    local code = hex and tonumber(hex, 16) or dec and tonumber(dec)
    return code and utf8_char(code) or nil
end

local function ignored(char)
    return IGNORED[char] or char:match("^%s$") ~= nil
end

-- Next character of a span's text at byte `index`: decoded char, source bytes, code points.
local function next_char(text, index, plain)
    if not plain and text:byte(index) == 38 then -- "&"
        local name = text:match("^&([#%w]+);", index)
        local decoded = name and decode_entity(name)
        if decoded then return decoded, #name + 2, #name + 2 end
    end
    local size = char_size(text:byte(index))
    return text:sub(index, index + size - 1), size, 1
end

function SP.stream(spans)
    local stream = { chars = {}, units = {}, span_of = {}, byte_of = {}, space_before = {}, spans = spans or {} }
    local astral = 0
    -- Whitespace between two characters reads as one space, unless it is all a span has
    -- (the line breaks and indentation between paragraphs).
    local trailing = false
    for span_index, span in ipairs(stream.spans) do
        local text, offset, index, plain = span[3] or "", span[1] or 0, 1, span[4]
        local space, visible = false, false
        while index <= #text do
            local char, bytes, runes = next_char(text, index, plain)
            if ignored(char) then
                space = true
            else
                local n = #stream.chars + 1
                stream.chars[n] = char
                stream.units[n] = offset + astral
                stream.span_of[n] = span_index
                stream.byte_of[n] = index
                stream.space_before[n] = space or (not visible and trailing)
                space, visible = false, true
            end
            -- A literal astral character is one code point but two UTF-16 units.
            if bytes == 4 and runes == 1 then astral = astral + 1 end
            index, offset = index + bytes, offset + runes
        end
        if visible then trailing = space end
    end
    stream.n = #stream.chars
    stream.text = table.concat(stream.chars)
    stream.index_at_byte = {}
    local byte = 1
    for i, char in ipairs(stream.chars) do
        stream.index_at_byte[byte] = i
        byte = byte + #char
    end
    return stream
end

local function chars_of(text)
    local chars, index = {}, 1
    text = type(text) == "string" and text or ""
    while index <= #text do
        local size = char_size(text:byte(index))
        local char = text:sub(index, index + size - 1)
        if not ignored(char) then chars[#chars + 1] = char end
        index = index + size
    end
    return chars
end

local function find_all(stream, needle)
    local hits, from = {}, 1
    while true do
        local found = stream.text:find(needle, from, true)
        if not found then break end
        local index = stream.index_at_byte[found]
        if index then hits[#hits + 1] = index end
        from = found + 1
    end
    return hits
end

-- The k characters before `index` are the last k characters of `back`.
local function preceded_by(stream, index, back, k)
    if index - k < 1 then return false end
    for j = 1, k do
        if stream.chars[index - k + j - 1] ~= back[#back - k + j] then return false end
    end
    return true
end

-- One of several hits, told apart by the text before the position.
local function pick(stream, hits, back)
    if #hits == 1 then return hits[1] end
    for _i, k in ipairs({ 64, 48, 32, 24, 16, 12, 8, 4 }) do
        if #back >= k then
            local kept = {}
            for _j, index in ipairs(hits) do
                if preceded_by(stream, index, back, k) then kept[#kept + 1] = index end
            end
            if #kept == 1 then return kept[1] end
        end
    end
    return nil, "ambiguous"
end

local function shorter(length)
    return length <= 8 and length - 2 or math.floor(length * 2 / 3)
end

--- The stream index of the reading position, or nil and "not_found" | "ambiguous" | "empty".
-- anchors = { forward = text from the position on, backward = text up to it, at_start = the
-- position is the very start of the chapter }.
function SP.locate(stream, anchors)
    anchors = anchors or {}
    if not stream or stream.n == 0 then return nil, "empty" end
    if anchors.at_start then return 1 end
    local forward, back = chars_of(anchors.forward), chars_of(anchors.backward)
    local reason = "not_found"
    local length = math.min(#forward, MAX_ANCHOR)
    while length >= MIN_ANCHOR do
        local hits = find_all(stream, table.concat(forward, "", 1, length))
        if #hits > 0 then
            local index, why = pick(stream, hits, back)
            if index then return index end
            reason = why
            break -- a shorter anchor would only match more places
        end
        length = shorter(length)
    end
    -- The text before the position alone: the position is the next visible character.
    length = math.min(#back, MAX_ANCHOR)
    while length >= MIN_ANCHOR do
        local hits = find_all(stream, table.concat(back, "", #back - length + 1, #back))
        if #hits == 1 then return math.min(stream.n, hits[1] + length) end
        if #hits > 1 then return nil, "ambiguous" end
        length = shorter(length)
    end
    return nil, reason
end

--- UTF-16 source offset of the character at `index`.
function SP.offset(stream, index)
    return stream.units[index]
end

--- chapterOffset for a located position: 0 at the very start of the chapter (as WeRead
-- writes it), otherwise the source offset of the character.
function SP.chapter_offset(stream, index, at_start)
    if at_start then return 0 end
    return stream.units[index] or 0
end

--- The first character at or after the UTF-16 offset `co` (the last one past the end).
function SP.index_at(stream, co)
    co = tonumber(co) or 0
    local low, high = 1, stream.n
    if high == 0 then return nil end
    if stream.units[high] < co then return high end
    while low < high do
        local middle = math.floor((low + high) / 2)
        if stream.units[middle] < co then low = middle + 1 else high = middle end
    end
    return low
end

--- Share of the chapter's visible characters before `index` (0..1).
function SP.within(stream, index)
    if not stream or stream.n == 0 or not index then return 0 end
    return (index - 1) / stream.n
end

-- Up to `count` visible characters from `index` on, entities decoded and whitespace read
-- as one space; `same_span` stops at the end of the text run (a paragraph or inline tag).
local function text_from(stream, index, count, same_span)
    if not stream or not index or not stream.chars[index] then return "" end
    local pieces, span = {}, stream.span_of[index]
    for i = index, math.min(stream.n, index + count - 1) do
        if same_span and stream.span_of[i] ~= span then break end
        if i > index and stream.space_before[i] then pieces[#pieces + 1] = " " end
        pieces[#pieces + 1] = stream.chars[i]
    end
    return table.concat(pieces)
end

--- Text from `index` on, as written (spaces kept, entities decoded), up to `count` visible
-- characters and no further than the end of its paragraph (span): a search key for the
-- reader, which may not match across tags.
function SP.snippet(stream, index, count)
    return text_from(stream, index, count, true)
end

--- The `count` visible characters before `index` (no spaces), for telling repeated text apart.
function SP.before(stream, index, count)
    if not stream or not index or index <= 1 then return "" end
    return table.concat(stream.chars, "", math.max(1, index - count), index - 1)
end

--- The progress summary WeRead stores for a position: `count` visible characters from
-- `index` on, running into the following paragraphs.
function SP.summary(stream, index, count)
    return text_from(stream, index, count or 30, false)
end

local MIN_SUMMARY, SUMMARY_PROBE, MIN_SUMMARY_SEARCH = 4, 8, 6

local function chars_match(stream, index, wanted, count)
    for j = 1, count do
        if stream.chars[index + j - 1] ~= wanted[j] then return false end
    end
    return true
end

local function nearest(hits, index)
    local best
    for _i, hit in ipairs(hits) do
        if not best or math.abs(hit - index) < math.abs(best - index) then best = hit end
    end
    return best
end

--- The stream index of a cloud position (chapterOffset `co` and its stored `summary`) and how
-- it was found: "start" (co = 0), "offset" (the summary, if any, is there), "summary" (the
-- text at co differs: the summary's occurrence nearest co) or "offset_unverified" (the
-- summary is not in the chapter).
function SP.resolve(stream, co, summary)
    if not stream or stream.n == 0 then return nil, "empty" end
    co = tonumber(co) or 0
    if co <= 0 then return 1, "start" end
    local index = SP.index_at(stream, co)
    local wanted = chars_of(summary)
    if #wanted < MIN_SUMMARY or chars_match(stream, index, wanted, math.min(#wanted, SUMMARY_PROBE)) then
        return index, "offset"
    end
    local length = math.min(#wanted, MAX_ANCHOR)
    while length >= MIN_SUMMARY_SEARCH do
        local hits = find_all(stream, table.concat(wanted, "", 1, length))
        if #hits > 0 then return nearest(hits, index), "summary" end
        length = shorter(length)
    end
    return index, "offset_unverified"
end

--- Book progress the way the Web Reader computes it: floor(100 * (words before the chapter
-- + round(chapter words * within)) / total words).
function SP.book_percent(total_words, words_before, chapter_words, within)
    total_words = tonumber(total_words) or 0
    if total_words <= 0 then return 0 end
    local read = (tonumber(words_before) or 0) + math.floor((tonumber(chapter_words) or 0) * (within or 0) + 0.5)
    return math.max(0, math.min(100, math.floor(100 * read / total_words)))
end

return SP
