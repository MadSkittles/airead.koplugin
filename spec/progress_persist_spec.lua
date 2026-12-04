-- Progress sync saves one book's fields through Settings:patch_book (only that book's reading
-- state file), not through get/set("books"), which decode and encode every book's record:
-- closing a book saved twice that way on KOReader's thread, before the App could appear.
-- Run from the repo root with:
--   lua spec/progress_persist_spec.lua
package.path = "./?.lua;" .. package.path
local ProgressSync = require("airead.lib.progress_sync")

local checks, failures = 0, 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then
        failures = failures + 1
        print("FAIL " .. tostring(message))
    end
end

local patches, collection_uses = {}, 0
local settings = {
    get = function(_self, key, default)
        if key == "books" then collection_uses = collection_uses + 1 return {} end
        if key == "sync" then return { upload_on_close = true } end
        return default
    end,
    set = function(_self, key)
        if key == "books" then collection_uses = collection_uses + 1 end
    end,
    flush = function() end,
    patch_book = function(_self, book_id, patch)
        patches[#patches + 1] = { book_id = book_id, patch = patch }
        return true
    end,
    is_api_configured = function() return false end,
    is_cookie_configured = function() return true end,
}
local handed_over = {}
local ticks = {}
local sync = ProgressSync:new{
    settings = settings,
    client = {},
    scheduler = { scheduleIn = function(_self, _delay, callback) ticks[#ticks + 1] = callback end },
    get_document = function() return nil end,
    detect_book = function() return nil end,
    get_book = function() return nil end,
    get_chapters = function() return {} end,
    get_file_context = function() return nil, nil, true end,
    run_online = function(_kind, callback) callback() return true end,
    upload_position = function() error("sent from KOReader's thread") end,
    upload_position_async = function(book_id, position, elapsed, on_done)
        handed_over[#handed_over + 1] = on_done
    end,
    goto_fraction = function() return true end,
    open_chapter = function() return true end,
    is_online = function() return true end,
    now = function() return 5000 end,
    pending_store = {},
}

local position = { book_id = "book", chapter_uid = 22, chapter_idx = 2, chapter_offset = 150, percent = 25 }
sync.verified, sync.current_book_id = true, "book"
sync.local_position, sync.dirty = position, true
sync.moved_at = 4000
sync:on_close_document()
expect(collection_uses == 0, "closing never decodes or encodes every record: " .. collection_uses)
expect(#patches == 2, "where the book was left, then what waits to be uploaded: " .. #patches)
expect(patches[1] and patches[1].book_id == "book" and patches[1].patch.last_local_position.percent == 25
    and patches[1].patch.local_changed_at == 4000, "where it was left")
expect(patches[2] and patches[2].patch.pending_upload_position.percent == 25
    and patches[2].patch.pending_upload_reason == "document_close", "what waits")

-- Handed over once the screen after the book has been painted (two ticks on).
while #ticks > 0 do table.remove(ticks, 1)() end
handed_over[1](true, { accepted = true })
expect(collection_uses == 0, "nor does the answer")
local answer = patches[3] and patches[3].patch
expect(answer and answer.pending_upload_position == false and answer.last_uploaded_position.percent == 25,
    "the answer clears what waited")

print(string.format("progress_persist_spec: %d checks, %d failure(s)", checks, failures))
os.exit(failures == 0 and 0 or 1)
