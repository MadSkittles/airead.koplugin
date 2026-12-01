-- A write whose answer was lost (a timeout after it was sent) may already be on WeRead: it is not
-- sent again blindly (a second public thought, a second underline). Before the next try the
-- cloud is asked; found there, it counts as done. A request that never left (connection refused,
-- name not resolved, the cooldown) is just sent again.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local WriteQueue = require("airead.lib.write_queue")
local data = {}
local store = {
    put = function(_self, book, kind, key, value)
        data[book] = data[book] or {}
        data[book][kind] = data[book][kind] or {}
        data[book][kind][key] = value
    end,
    list = function(_self, book, kind) return data[book] and data[book][kind] or {} end,
    write = function(_self, book, changes)
        for _i, change in ipairs(changes) do
            if data[book] and data[book][change.kind] then data[book][change.kind][change.key] = nil end
        end
    end,
}
local queue = WriteQueue:new(store, function() return 100 end)
queue:enqueue("1", { type = "add_review", payload = { bookId = "1", chapterUid = 3, range = "10-20", content = "想法" } })

-- The answer is lost after sending: the op is kept, marked as maybe sent.
local sent = 0
local report = queue:flush("1", function()
    sent = sent + 1
    error("timeout")
end)
expect(report.stopped == "network" and sent == 1, "stops on the network error")
expect(queue:pending("1")[1].uncertain == true, "maybe sent")

-- Next time the cloud already has it: done, not sent again.
local verified = 0
report = queue:flush("1", function() sent = sent + 1 return { succ = 1 } end, function(op)
    verified = verified + 1
    expect(op.payload.range == "10-20", "asked with the op")
    return { reviewId = "r9" }
end)
expect(verified == 1 and sent == 1, "found on WeRead: not sent again")
expect(#report.done == 1 and report.done[1].response.reviewId == "r9", "reported done with the cloud's id")
expect(#queue:pending("1") == 0, "and removed")

-- Not on WeRead: sent now.
queue:enqueue("1", { type = "add_bookmark", payload = { bookId = "1", chapterUid = 3, range = "30-40" } })
queue:flush("1", function() error("closed") end)
report = queue:flush("1", function() sent = sent + 1 return { succ = 1, bookmarkId = "b1" } end,
    function() return nil end)
expect(sent == 2 and #report.done == 1 and report.done[1].response.bookmarkId == "b1", "not found: sent")

-- The cloud cannot be asked (offline again): wait, send nothing.
queue:enqueue("1", { type = "add_bookmark", payload = { bookId = "1", chapterUid = 4, range = "1-5" } })
queue:flush("1", function() error("timeout") end)
report = queue:flush("1", function() sent = sent + 1 return { succ = 1 } end, function() error("timeout") end)
expect(report.stopped == "network" and sent == 2 and #queue:pending("1") == 1, "nothing sent while it cannot be told")

-- A request that never left is not "maybe sent".
data = {}
queue:enqueue("2", { type = "add_review", payload = { bookId = "2" } })
queue:flush("2", function() error("connection refused") end)
expect(queue:pending("2")[1].uncertain == nil, "connection refused: certainly not sent")
queue:flush("2", function() error("WeRead asked to slow down (rate limited): https://weread.qq.com/web/review/add", 0) end)
expect(queue:pending("2")[1].uncertain == nil, "refused during the cooldown: not sent")
-- A write held back by a check before sending (a thought edit whose cloud copy could not be read).
queue:flush("2", function() error("write not sent: its WeRead copy could not be read (timeout)", 0) end)
expect(queue:pending("2")[1].uncertain == nil, "held back before sending: not sent")
print(("write_queue_uncertain_spec: %d checks"):format(checks))
