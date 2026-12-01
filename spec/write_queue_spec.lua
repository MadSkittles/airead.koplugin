-- Offline-capable queue of WeRead writes, persisted per book in the annotation store.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- In-memory stand-in for airead.lib.annotation_store (put / write with nil value deletes / list).
local Store = {}
Store.__index = Store
function Store.new() return setmetatable({ books = {} }, Store) end
function Store:put(book_id, kind, key, value)
    self:write(book_id, { { kind = kind, key = key, value = value } })
end
function Store:write(book_id, changes)
    local book = self.books[book_id] or {}
    self.books[book_id] = book
    for _i, change in ipairs(changes) do
        book[change.kind] = book[change.kind] or {}
        book[change.kind][tostring(change.key)] = change.value
    end
end
function Store:list(book_id, kind)
    local result = {}
    for key, value in pairs((self.books[book_id] or {})[kind] or {}) do result[key] = value end
    return result
end

local WriteQueue = require("airead.lib.write_queue")
local now = 1000
local queue = WriteQueue:new(Store.new(), function() return now end)

-- Ops keep their order and survive in the store.
local first = queue:enqueue("b1", { type = "add_bookmark", payload = { range = "1-2" }, local_id = "hl-1" })
now = 1001
queue:enqueue("b1", { type = "add_review", payload = { content = "x" } })
now = 1002
queue:enqueue("b1", { type = "like_review", payload = { reviewId = "r" } })
local pending = queue:pending("b1")
expect(#pending == 3 and pending[1].id == first and pending[1].type == "add_bookmark" and pending[3].type == "like_review",
    "ordered pending ops")
expect(#queue:pending("other") == 0, "per book")

-- Flush: successes are removed and reported; a captcha stops every later write.
local sent = {}
local report = queue:flush("b1", function(op)
    sent[#sent + 1] = op.type
    if op.type == "add_bookmark" then return { bookmarkId = "bm-9" } end
    return { errCode = -2041 }
end)
expect(#sent == 2 and report.stopped == "captcha", "captcha stops the flush")
expect(#report.done == 1 and report.done[1].op.local_id == "hl-1" and report.done[1].response.bookmarkId == "bm-9",
    "done ops reported with their response")
expect(#queue:pending("b1") == 2 and queue:pending("b1")[1].type == "add_review", "unsent ops stay queued")

-- Network errors (send raises) stop the flush too and keep the op for later.
report = queue:flush("b1", function() error("timeout") end)
expect(report.stopped == "network" and #queue:pending("b1") == 2, "network keeps everything")

-- Rejected ops are retried, then dropped after three attempts and reported as failed.
local rejected = 0
for _attempt = 1, 3 do
    report = queue:flush("b1", function(op)
        if op.type == "add_review" then rejected = rejected + 1 return { errCode = -1, errMsg = "bad" } end
        return { succ = 1 }
    end)
end
expect(rejected == 3 and #report.failed == 1 and report.failed[1].type == "add_review", "dropped after 3 rejections")
expect(#queue:pending("b1") == 0, "queue empty")

-- A dependent op can be updated in place (e.g. fill a bookmarkId before removal).
local id = queue:enqueue("b2", { type = "remove_bookmark", payload = {}, local_id = "hl-2" })
queue:update("b2", id, function(op) op.payload.bookmarkId = "bm-1" end)
expect(queue:pending("b2")[1].payload.bookmarkId == "bm-1", "update in place")
queue:remove("b2", id)
expect(#queue:pending("b2") == 0, "remove")

-- The diagnostics log keeps how each flush that did something went (counts and why it stopped).
local Diagnostics = require("airead.lib.diagnostics")
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
Diagnostics.configure(dir)
local function logged()
    local file = io.open(dir .. "/diagnostics.log", "rb")
    if not file then return {} end
    local lines = {}
    for line in file:read("*a"):gmatch("[^\n]+") do lines[#lines + 1] = line:match("writes_flushed.*") end
    file:close()
    return lines
end
queue:flush("b3", function() error("not called") end)
expect(#logged() == 0, "an empty queue: nothing logged")
queue:enqueue("b3", { type = "add_bookmark", payload = {} })
queue:enqueue("b3", { type = "add_review", payload = {} })
queue:flush("b3", function(op)
    if op.type == "add_review" then return { errCode = -2041 } end
    return { succ = 1 }
end)
expect(logged()[1] == "writes_flushed done=1 failed=0 reason=captcha", tostring(logged()[1]))
queue:flush("b3", function() return { succ = 1 } end)
expect(logged()[2] == "writes_flushed done=1 failed=0", tostring(logged()[2]))
Diagnostics.configure(nil)
os.execute("rm -rf '" .. dir .. "'")
print(("write_queue_spec: %d checks"):format(checks))
