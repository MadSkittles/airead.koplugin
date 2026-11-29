--[[--
Reading positions in KOReader's view of a WeRead EPUB, for precise progress sync.

The plugin's EPUBs put one WeRead chapter in each spine item (DocFragment), after an
optional cover page. capture(document) reads the position at the top of the page: its
DocFragment, the text after and before it inside that chapter (anchors for
airead.lib.source_position.locate) and its share of the chapter. find(document, target)
does the reverse for a cloud position: the chapter start, or the text there (the occurrence
nearest the expected place in the chapter), or that place as a document percent.

`document` is a CreDocument (or anything with the same methods); nothing here touches the UI.
]]

local Anchor = {}

-- Text read on each side of the position (see source_position.locate).
local WANT_CHARS = 64
local FIRST_BATCH, NEXT_BATCH, MAX_STEPS = 16, 16, 200
local MAX_HITS = 200
-- Words of text before each search hit, to tell repeated passages apart.
local CONTEXT_WORDS = 16
local MAX_FRAGMENTS = 16384

local counts = setmetatable({}, { __mode = "k" })

local function fragment_pointer(n)
    return ("/body/DocFragment[%d]"):format(n)
end

local function char_size(byte)
    if byte < 128 then return 1 elseif byte < 224 then return 2 elseif byte < 240 then return 3 end
    return 4
end

local function each_char(text, fn)
    local index = 1
    text = tostring(text or "")
    while index <= #text do
        local size = char_size(text:byte(index))
        if fn(text:sub(index, index + size - 1), index, size) == false then return end
        index = index + size
    end
end

local function is_space(char)
    return char:match("^%s$") ~= nil or char == "\194\160" or char == "\227\128\128"
end

local function visible_count(text)
    local count = 0
    each_char(text, function(char) if not is_space(char) then count = count + 1 end end)
    return count
end

local function call(document, method, ...)
    if type(document[method]) ~= "function" then return nil end
    local ok, value = pcall(document[method], document, ...)
    if ok then return value end
    return nil
end

--- DocFragment (spine item) number of an xpointer; crengine writes a lone DocFragment
-- without an index ("/body/DocFragment/body/...").
function Anchor.fragment_of(xpointer)
    xpointer = tostring(xpointer or "")
    local n = xpointer:match("^/body/DocFragment%[(%d+)%]")
    if n then return tonumber(n) end
    if xpointer == "/body/DocFragment" or xpointer:sub(1, 18) == "/body/DocFragment/" then return 1 end
    return nil
end

local function in_document(document, n)
    return n >= 1 and call(document, "isXPointerInDocument", fragment_pointer(n)) == true
end

--- Number of DocFragments (spine items) in the document, or nil.
function Anchor.fragment_count(document)
    if counts[document] then return counts[document] end
    if not in_document(document, 1) then return nil end
    local low, high = 1, 2
    while high <= MAX_FRAGMENTS and in_document(document, high) do low, high = high, high * 2 end
    while high - low > 1 do
        local middle = math.floor((low + high) / 2)
        if in_document(document, middle) then low = middle else high = middle end
    end
    counts[document] = low
    return low
end

-- Share of fragment `n` before `xpointer`, by layout position.
local function fragment_bounds(document, n)
    local start = tonumber(call(document, "getPosFromXPointer", fragment_pointer(n)))
    local finish
    if in_document(document, n + 1) then
        finish = tonumber(call(document, "getPosFromXPointer", fragment_pointer(n + 1)))
    end
    finish = finish or tonumber(document.info and document.info.doc_height)
    return start, finish
end

-- Text from `xpointer` walking word by word with `step` until WANT_CHARS visible characters,
-- staying inside fragment `n`. The text is read after a batch of words (a CJK character can
-- be a word of its own), not after every word.
local function walk(document, xpointer, n, step, forward)
    local edge, steps, batch, text = xpointer, 0, FIRST_BATCH, ""
    while true do
        local moved, at_end = 0, false
        while moved < batch do
            local next_pointer = call(document, step, edge)
            if type(next_pointer) ~= "string" or next_pointer == edge
                or Anchor.fragment_of(next_pointer) ~= n then
                at_end = true
                break
            end
            edge, moved = next_pointer, moved + 1
        end
        steps = steps + moved
        if edge ~= xpointer then
            local value = forward and call(document, "getTextFromXPointers", xpointer, edge)
                or call(document, "getTextFromXPointers", edge, xpointer)
            text = type(value) == "string" and value or text
        end
        if at_end or steps >= MAX_STEPS or visible_count(text) >= WANT_CHARS then return text end
        batch = NEXT_BATCH
    end
end

--- The reading position at the top of the page, or nil and a reason:
-- { xpointer, fragment, fragment_count, forward, backward, at_start, fragment_fraction }.
function Anchor.capture(document)
    if not document then return nil, "no_document" end
    local xpointer = call(document, "getXPointer")
    if type(xpointer) ~= "string" or xpointer == "" then return nil, "no_xpointer" end
    local n = Anchor.fragment_of(xpointer)
    if not n then return nil, "no_fragment" end
    local forward = walk(document, xpointer, n, "getNextVisibleWordEnd", true)
    local backward = walk(document, xpointer, n, "getPrevVisibleWordStart", false)
    local anchor = {
        xpointer = xpointer,
        fragment = n,
        fragment_count = Anchor.fragment_count(document),
        forward = (forward:gsub("^%s+", "")),
        backward = (backward:gsub("%s+$", "")),
    }
    anchor.at_start = visible_count(anchor.backward) == 0
    local start, finish = fragment_bounds(document, n)
    local position = tonumber(call(document, "getPosFromXPointer", xpointer))
    if anchor.at_start then
        anchor.fragment_fraction = 0
    elseif start and finish and position and finish > start then
        anchor.fragment_fraction = math.max(0, math.min(1, (position - start) / (finish - start)))
    end
    return anchor
end

-- 0 without a cover page, 1 with one, nil when the spine does not match the chapter list.
local function cover_shift(chapter_uids, fragment_count)
    local shift = fragment_count and type(chapter_uids) == "table" and fragment_count - #chapter_uids
    if shift == 0 or shift == 1 then return shift end
    return nil
end

--- WeRead chapter uids that DocFragment `n` may hold, most likely first.
function Anchor.chapter_candidates(chapter_uids, n, fragment_count)
    local result = {}
    if type(chapter_uids) ~= "table" or not n then return result end
    local shift = cover_shift(chapter_uids, fragment_count)
    if shift then
        result[1] = chapter_uids[n - shift]
    else
        result[#result + 1] = chapter_uids[n]
        result[#result + 1] = chapter_uids[n - 1]
    end
    return result
end

--- DocFragment holding chapter `uid`, or nil (also when the spine does not match the
-- chapter list, as in older combined files).
function Anchor.fragment_for(chapter_uids, uid, fragment_count)
    local shift = cover_shift(chapter_uids, fragment_count)
    if not shift or uid == nil then return nil end
    for index, value in ipairs(chapter_uids) do
        if tostring(value) == tostring(uid) then return index + shift end
    end
    return nil
end

-- The first `count` visible characters of `text` (whitespace between them kept).
local function prefix(text, count)
    local stop, seen = 0, 0
    each_char(text, function(char, index, size)
        if not is_space(char) then
            if seen == count then return false end
            seen = seen + 1
            stop = index + size - 1
        end
    end)
    return text:sub(1, stop)
end

--- The first `count` visible characters of `text`, whitespace read as one space.
function Anchor.text_prefix(text, count)
    local value = tostring(text or ""):gsub("^%s+", "")
    return (prefix(value, count):gsub("%s+", " "))
end

-- The longest run of text without spaces, at most `count` characters.
local function longest_run(text, count)
    local best, run = "", {}
    local function close()
        if #run > visible_count(best) then best = table.concat(run, "", 1, math.min(#run, count)) end
        run = {}
    end
    each_char(text, function(char)
        if is_space(char) then close() else run[#run + 1] = char end
    end)
    close()
    return best
end

-- Search keys for the text at a position: the text, shorter prefixes (the reader may not
-- match across paragraphs or tags) and the longest run without spaces (whitespace may render
-- differently).
local function probes(text)
    local result, seen = {}, {}
    local function add(value, minimum)
        if value ~= "" and visible_count(value) >= minimum and not seen[value] then
            seen[value] = true
            result[#result + 1] = value
        end
    end
    text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    add(text, 2)
    add(prefix(text, 12), 4)
    add(prefix(text, 6), 4)
    add(longest_run(text, 12), 4)
    return result
end

local function visible_chars(text)
    local chars = {}
    each_char(text, function(char) if not is_space(char) then chars[#chars + 1] = char end end)
    return chars
end

-- How many characters of `before` end the text in front of a hit.
local function context_score(prev_text, before)
    if #before == 0 or type(prev_text) ~= "string" then return 0 end
    local prev = visible_chars(prev_text)
    local score = 0
    while score < #before and score < #prev and before[#before - score] == prev[#prev - score] do
        score = score + 1
    end
    return score
end

-- The hit in fragment `n` whose preceding text matches `before` best, then the one nearest
-- the expected place.
local function best_hit(document, hits, n, expected, before)
    local best, best_score, best_distance
    for _i, hit in ipairs(type(hits) == "table" and hits or {}) do
        if Anchor.fragment_of(hit.start) == n then
            local score = context_score(hit.prev_text, before)
            local position = tonumber(call(document, "getPosFromXPointer", hit.start)) or 0
            local distance = math.abs(position - expected)
            if not best or score > best_score or (score == best_score and distance < best_distance) then
                best, best_score, best_distance = hit.start, score, distance
            end
        end
    end
    return best
end

--- Where to go for a cloud position, or nil and a reason.
-- target = { document_chapters = uids in spine order, chapter_uid, at_start, text = the text
-- at the position, before = the text just before it, within = share of the chapter before
-- it }.
-- Returns { xpointer, how = "start" | "text" } or { percent, how = "fraction" }.
function Anchor.find(document, target)
    if not document or type(target) ~= "table" then return nil, "no_document" end
    local n = Anchor.fragment_for(target.document_chapters, target.chapter_uid, Anchor.fragment_count(document))
    if not n or not in_document(document, n) then return nil, "chapter_not_in_document" end
    if target.at_start then return { xpointer = fragment_pointer(n), how = "start" } end
    local start, finish = fragment_bounds(document, n)
    if not start or not finish then return nil, "layout_unavailable" end
    local within = math.max(0, math.min(1, tonumber(target.within) or 0))
    local expected = start + (finish - start) * within
    local before = visible_chars(target.before)
    for _i, probe in ipairs(probes(target.text)) do
        local hits = call(document, "findAllText", probe, true, #before > 0 and CONTEXT_WORDS or 0, MAX_HITS, false)
        -- findAllText leaves its matches selected in the view.
        call(document, "clearSelection")
        local xpointer = best_hit(document, hits, n, expected, before)
        if xpointer then return { xpointer = xpointer, how = "text" } end
    end
    local height = tonumber(document.info and document.info.doc_height)
    if not height or height <= 0 then return nil, "layout_unavailable" end
    return { percent = math.max(0, math.min(100, expected / height * 100)), how = "fraction" }
end

return Anchor
