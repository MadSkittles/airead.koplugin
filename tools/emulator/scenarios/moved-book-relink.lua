-- Scenario (any profile; uses only a throwaway folder in /tmp): a bound local book that is
-- renamed into another folder keeps its WeRead match, with KOReader's real SQLite and file
-- system (airead.lib.external_annotations_db: fingerprint, relink, document path update).
local dev = ...
local DB = require("airead.lib.external_annotations_db")
local root = "/tmp/airead-moved-book-check"
dev.run{
    {0.3, function()
        os.execute("rm -rf '" .. root .. "' && mkdir -p '" .. root .. "/books/sub' '" .. root .. "/data'")
        local book = root .. "/books/山谷来信.epub"
        local file = io.open(book, "wb")
        file:write(string.rep("第一章 风起。", 4000))
        file:close()
        local first = DB:new({ data_dir = root .. "/data" })
        local saved = first:saveDocument(book, { binding = { book_id = "900001", title = "山谷来信" } })
        local moved = root .. "/books/sub/山谷来信（精校）.epub"
        os.rename(book, moved)
        local second = DB:new({ data_dir = root .. "/data" })
        local entry = second:getDocument(moved)
        dev.log("MOVED saved=", tostring(saved), "found after move=", tostring(entry and entry.binding
            and entry.binding.book_id), "old path empty=", tostring(second:getDocument(book) == nil))
        os.execute("rm -rf '" .. root .. "'")
        dev.done()
    end},
}
