--[[--
读完 of a WeRead book (pure). It follows the WeRead app: the shelf's finishReading (official
/shelf/sync). A change made in aiRead (the book record's finish_reading, with
finish_changed_at) counts instead until WeRead has it; the write queue clears
finish_changed_at once the change is sent. Without a shelf entry, the book record decides.
]]

local FinishState = {}

local function truthy(value) return value == true or tonumber(value) == 1 end

--- Whether the book counts as finished. record: its book record; shelf_book: its shelf entry.
function FinishState.finished(record, shelf_book)
    record = type(record) == "table" and record or {}
    if record.finish_changed_at then return record.finish_reading == true end
    if type(shelf_book) == "table" and shelf_book.finishReading ~= nil then
        return truthy(shelf_book.finishReading)
    end
    return record.finish_reading == true
end

--- A shelf entry with a change made here (not on WeRead yet) applied.
function FinishState.apply(shelf_book, record)
    if type(shelf_book) == "table" and type(record) == "table" and record.finish_changed_at then
        shelf_book.finishReading = record.finish_reading == true and 1 or 0
    end
    return shelf_book
end

return FinishState
