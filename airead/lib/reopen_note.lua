--[[--
Where a book opened to go on reading should be (the App's 继续阅读, airead.ui.library): the place
this device left it, for the reader that opens next. KOReader opens a file at the page it saved
for it, which may no longer be that place (a 章节版 file joined with the chapters before it):
airead.lib.progress_sync goes back there first. Kept for the KOReader process (the file opens in
another plugin instance), for one open.
]]

local ReopenNote = {}

-- An open takes seconds; a note older than this was not for the reader opening now.
ReopenNote.SECONDS = 10 * 60

local note

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copy(item) end
    return result
end

--- Book `book_id` opens to go on at `position` (its last_local_position); without a position,
--- nothing is expected.
function ReopenNote.expect(book_id, position, now)
    if book_id == nil or type(position) ~= "table" then
        note = nil
        return
    end
    note = { book_id = tostring(book_id), position = copy(position), at = now or os.time() }
end

--- The note for the open now ({ book_id, position }), taken: the next open has none. nil when
--- there is none or it is too old.
function ReopenNote.take(now)
    local taken = note
    note = nil
    if not taken or (now or os.time()) - taken.at > ReopenNote.SECONDS then return nil end
    return taken
end

return ReopenNote
