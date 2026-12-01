-- 读完 of a WeRead book follows the WeRead app (the shelf's finishReading), except while a change
-- made in aiRead has not reached WeRead yet (airead.lib.app.finish_state).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local FinishState = require("airead.lib.app.finish_state")

-- Finished in the WeRead app: shown as finished (the old local flag does not count).
expect(FinishState.finished({ finish_reading = false }, { finishReading = 1 }) == true, "finished on the phone")
expect(FinishState.finished({}, { finishReading = true }) == true, "true works too")
expect(FinishState.finished({ finish_reading = true }, { finishReading = 0 }) == false, "unfinished on the phone")
-- Changed here and not on WeRead yet: the change is shown.
expect(FinishState.finished({ finish_reading = true, finish_changed_at = 5 }, { finishReading = 0 }) == true,
    "our change, not sent yet")
expect(FinishState.finished({ finish_reading = false, finish_changed_at = 5 }, { finishReading = 1 }) == false,
    "our undo, not sent yet")
-- Not on the shelf (or no shelf known): the book record.
expect(FinishState.finished({ finish_reading = true }, nil) == true, "record when the shelf does not know")
expect(FinishState.finished(nil, nil) == false, "nothing known: not finished")

-- The shelf's value for a book, with a change made here applied.
local book = { bookId = "7", finishReading = 0 }
FinishState.apply(book, { finish_reading = true, finish_changed_at = 5 })
expect(book.finishReading == 1, "the shelf shows our change")
local other = { bookId = "8", finishReading = 1 }
FinishState.apply(other, { finish_reading = false })
expect(other.finishReading == 1, "no change made here: the shelf keeps WeRead's value")

print(("finish_state_spec: %d checks"):format(checks))
