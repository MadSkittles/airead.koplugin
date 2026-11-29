--[[--
Locate text selected in KOReader inside a WeRead chapter's original HTML, as a WeRead
range: "start-end" rune offsets into the source HTML (tags and raw entities count; end
exclusive), as used by /web/book/addBookmark and /web/review/add.

Input: the source spans cached by Content.cache_annotation_source
(airead.lib.annotation_source.index: { start, finish, raw_text, plain }). Matching ignores
whitespace (KOReader joins paragraphs with newlines) and decodes HTML entities. When the
text occurs more than once, the occurrence nearest `hint` (0..1 position of the
selection in the chapter) wins.
]]

local Locator = {}

local NAMED = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160" }

local function rune_length(byte)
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

local function is_space(char)
    return char:match("^%s$") ~= nil or char == "\194\160" or char == "\227\128\128"
end

-- Visible non-space characters of the spans with their raw offsets.
local function stream(spans)
    local chars, starts, finishes = {}, {}, {}
    for _i, span in ipairs(spans) do
        local text, offset, index, plain = span[3] or "", span[1] or 0, 1, span[4]
        while index <= #text do
            local char, bytes, runes
            if not plain and text:byte(index) == 38 then -- "&"
                local name = text:match("^&([#%w]+);", index)
                local decoded = name and decode_entity(name)
                if decoded then char, bytes, runes = decoded, #name + 2, #name + 2 end
            end
            if not char then
                bytes = rune_length(text:byte(index))
                char, runes = text:sub(index, index + bytes - 1), 1
            end
            if not is_space(char) then
                chars[#chars + 1] = char
                starts[#starts + 1] = offset
                finishes[#finishes + 1] = offset + runes
            end
            index, offset = index + bytes, offset + runes
        end
    end
    return chars, starts, finishes
end

local function needle_chars(text)
    local chars, index = {}, 1
    while index <= #text do
        local bytes = rune_length(text:byte(index))
        local char = text:sub(index, index + bytes - 1)
        if not is_space(char) then chars[#chars + 1] = char end
        index = index + bytes
    end
    return chars
end

--- Returns { range = "start-end", text = selected text } or nil when not found.
function Locator.locate(spans, text, hint)
    if type(spans) ~= "table" or type(text) ~= "string" then return nil end
    local needle = needle_chars(text)
    if #needle == 0 then return nil end
    local chars, starts, finishes = stream(spans)
    if #chars < #needle then return nil end
    -- Search the joined characters; map byte positions back to character indexes.
    local index_at, byte = {}, 1
    for index, char in ipairs(chars) do
        index_at[byte] = index
        byte = byte + #char
    end
    local hay, pattern = table.concat(chars), table.concat(needle)
    local best, best_distance
    local from = 1
    while true do
        local found = hay:find(pattern, from, true)
        if not found then break end
        local index = index_at[found]
        if index then
            local distance = hint and math.abs((index - 1) / #chars - hint) or 0
            if not best or distance < best_distance then best, best_distance = index, distance end
            if not hint then break end
        end
        from = found + 1
    end
    if not best then return nil end
    return { range = starts[best] .. "-" .. finishes[best + #needle - 1], text = text }
end

return Locator
