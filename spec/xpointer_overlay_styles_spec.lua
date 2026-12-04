-- airead.ui.xpointer_overlay with your own notes: records in the "own" style (own_mark,
-- own_review) are drawn as solid lines over the other readers' dashed ones, a thought of yours
-- gets a small mark at the end of its passage, and a tap reports every record under it.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Overlay = require("airead.ui.xpointer_overlay")

-- Three passages on one line of the page: a friend's (10..90), yours over the same words
-- (10..90), and a thought of yours (100..140).
local boxes = {
    friend = { x = 10, y = 20, w = 80, h = 14 },
    mine = { x = 10, y = 20, w = 80, h = 14 },
    thought = { x = 100, y = 20, w = 40, h = 14 },
}
local document = {
    getCurrentPos = function() return 100 end,
    getCurrentPage = function() return 4 end,
    getVisiblePageCount = function() return 1 end,
    getPosFromXPointer = function() return 120 end,
    getScreenBoxesFromPositions = function(_self, pos0) return { boxes[pos0] } end,
}
local calls = {}
local buffer = { paintRect = function(_self, x, y, w, h, color)
    calls[#calls + 1] = { x = x, y = y, w = w, h = h, color = color }
end }
local friend = { id = "f", pos0 = "friend", pos1 = "friend" }
local mine = { id = "own:mine", pos0 = "mine", pos1 = "mine", style = "own_mark" }
local thought = { id = "own:thought", pos0 = "thought", pos1 = "thought", style = "own_review",
    own = { reviews = { { content = "写得真好" } } } }
local overlay = Overlay:new{
    style = { width = 1, dash = 4, gap = 3, color = "friend" },
    own_style = { width = 2, color = "own", marker = 3 },
    records = { friend, mine, thought },
    clock = function() return 0 end,
}
overlay.ui = { document = document, dimen = { h = 300 } }
overlay.view = { view_mode = "page" }

overlay:paintTo(buffer, 0, 0)
local friend_dashes, own_lines, markers, last_friend, first_own = 0, {}, {}, 0, nil
for index, call in ipairs(calls) do
    if call.color == "friend" then
        friend_dashes, last_friend = friend_dashes + 1, index
    elseif call.color == "own" and call.w == 3 and call.h == 3 then
        markers[#markers + 1] = call
    elseif call.color == "own" then
        own_lines[#own_lines + 1] = call
        first_own = first_own or index
    end
end
expect(friend_dashes > 0 and #own_lines >= 1, "both kinds drawn")
expect(first_own > last_friend, "yours over the other readers' (drawn after)")
expect(#own_lines == 2 and own_lines[1].x == 10 and own_lines[1].w == 80 and own_lines[1].h == 2
    and own_lines[1].y == 33, "your passage: one solid line on the baseline, 2 px")
expect(own_lines[2].x == 100 and own_lines[2].w == 40, "your thought's passage: solid too")
expect(#markers == 1 and markers[1].x == 137 and markers[1].y == 31,
    "a mark at the end of your thought's passage, resting on its line")

-- A tap on the shared words: both records (yours first: drawn last); elsewhere nothing.
local hits = overlay:hitTestAll({ x = 20, y = 25 })
expect(#hits == 2 and hits[1] == mine and hits[2] == friend, "both records under the tap, yours first")
expect(#overlay:hitTestAll({ x = 120, y = 25 }) == 1, "the thought alone")
expect(#overlay:hitTestAll({ x = 300, y = 300 }) == 0, "nothing")

-- Only the other readers' records: drawn as before (no own pass, one sort).
calls = {}
local plain = Overlay:new{ style = { width = 1, dash = 4, gap = 3, color = "friend" },
    own_style = { width = 2, color = "own", marker = 3 }, records = { friend }, clock = function() return 0 end }
plain.ui = { document = document, dimen = { h = 300 } }
plain.view = { view_mode = "page" }
plain:paintTo(buffer, 0, 0)
for _i, call in ipairs(calls) do expect(call.color == "friend", "no own drawing without own records") end

print(("xpointer_overlay_styles_spec: %d checks"):format(checks))
