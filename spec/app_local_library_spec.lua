package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Local = require("airead.lib.app.local_library")

-- A fake file system: tree[path] = { mode, size, modification, children = { names } }.
local tree = {
    ["/docs"] = { mode = "directory", modification = 100, children = { "a.epub", "b.PDF", "notes.txt", ".hidden.epub",
        "a.sdr", "sub", "link.epub", "fonts", "z.unknown" } },
    ["/docs/a.epub"] = { mode = "file", size = 10, modification = 5 },
    ["/docs/b.PDF"] = { mode = "file", size = 20, modification = 6 },
    ["/docs/notes.txt"] = { mode = "file", size = 1, modification = 7 },
    ["/docs/.hidden.epub"] = { mode = "file", size = 1, modification = 8 },
    ["/docs/a.sdr"] = { mode = "directory", modification = 9, children = { "metadata.epub.lua" } },
    ["/docs/a.sdr/metadata.epub.lua"] = { mode = "file", size = 1, modification = 9 },
    ["/docs/sub"] = { mode = "directory", modification = 50, children = { "c.mobi", "deep" } },
    ["/docs/sub/c.mobi"] = { mode = "file", size = 30, modification = 11 },
    ["/docs/sub/deep"] = { mode = "directory", modification = 60, children = { "d.epub" } },
    ["/docs/sub/deep/d.epub"] = { mode = "file", size = 40, modification = 12 },
    ["/docs/link.epub"] = { mode = "link", size = 1, modification = 13 },
    ["/docs/fonts"] = { mode = "directory", modification = 70, children = { "e.epub" } },
    ["/docs/fonts/e.epub"] = { mode = "file", size = 1, modification = 14 },
    ["/docs/z.unknown"] = { mode = "file", size = 1, modification = 15 },
}
local fs = {
    list = function(path)
        local node = tree[path]
        if not node or node.mode ~= "directory" then return nil end
        return node.children
    end,
    attributes = function(path)
        local node = tree[path]
        return node and { mode = node.mode, size = node.size, modification = node.modification } or nil
    end,
}
local supported = { epub = true, pdf = true, mobi = true, txt = true }
local opts = {
    is_supported = function(path) return supported[(path:match("%.([^./]+)$") or ""):lower()] == true end,
    skip = function(path) return path == "/docs/fonts" end,
}

local index = Local.scan("/docs", fs, opts)
local paths = {}
for _i, book in ipairs(index.books) do paths[#paths + 1] = book.path end
expect(table.concat(paths, ",") == "/docs/a.epub,/docs/b.PDF,/docs/notes.txt,/docs/sub/c.mobi,/docs/sub/deep/d.epub",
    "supported files only, recursively, without hidden files, .sdr folders, links or skipped folders: "
        .. table.concat(paths, ","))
local a = index.books[1]
expect(a.title == "a" and a.ext == "epub" and a.size == 10 and a.mtime == 5 and a.dir == "/docs", "book fields")
expect(index.books[2].title == "b" and index.books[2].ext == "pdf", "extension lower-cased, title without it")
expect(index.dirs["/docs"] == 100 and index.dirs["/docs/sub"] == 50 and index.dirs["/docs/sub/deep"] == 60
    and index.dirs["/docs/a.sdr"] == nil and index.dirs["/docs/fonts"] == nil, "scanned folders and their times")
expect(index.root == "/docs" and not index.truncated, "root, complete")

-- Limits: depth and number of books.
local shallow = Local.scan("/docs", fs, { is_supported = opts.is_supported, skip = opts.skip, max_depth = 1 })
expect(#shallow.books == 4 and shallow.dirs["/docs/sub/deep"] == nil, "max_depth stops below the first level")
local capped = Local.scan("/docs", fs, { is_supported = opts.is_supported, skip = opts.skip, max_books = 2 })
expect(#capped.books == 2 and capped.truncated, "max_books caps the list and marks it truncated")
expect(#Local.scan("/missing", fs, opts).books == 0, "a missing root gives no books")

-- Change detection by folder times.
expect(Local.changed(index, fs) == false, "unchanged")
tree["/docs/sub"].modification = 51
expect(Local.changed(index, fs) == true, "a folder time changed")
tree["/docs/sub"].modification = 50
tree["/docs/sub/deep"] = nil
expect(Local.changed(index, fs) == true, "a folder disappeared")
expect(Local.changed(nil, fs) == true, "no index yet")

-- Root folder validation.
local forbidden = { "/mnt/us/koreader", "/mnt/us/system", "/mnt/us/extensions" }
expect(Local.validate_root("/mnt/us/documents", forbidden) == true, "documents is fine")
local ok, reason = Local.validate_root("/", forbidden)
expect(ok == false and reason == "root", "the file-system root is refused")
ok, reason = Local.validate_root("/mnt/us/koreader/plugins", forbidden)
expect(ok == false and reason == "system", "folders inside a system folder are refused")
ok, reason = Local.validate_root("/mnt/us", forbidden)
expect(ok == false and reason == "system", "folders containing a system folder are refused")
expect(Local.validate_root("/mnt/us/koreader-books", forbidden) == true, "a name prefix alone is not inside")
ok, reason = Local.validate_root("", forbidden)
expect(ok == false and reason == "empty", "empty path")

-- Titles from file names.
expect(Local.title_from_name("三体.epub") == "三体" and Local.title_from_name("a.b.pdf") == "a.b"
    and Local.title_from_name("README") == "README" and Local.title_from_name(".epub") == ".epub", "titles")

-- Most recently read first (KOReader history times), then by title.
local books = {
    { path = "/x/b.epub", title = "b" }, { path = "/x/a.epub", title = "a" }, { path = "/x/c.epub", title = "c" },
}
Local.sort_recent(books, { ["/x/c.epub"] = 300, ["/x/b.epub"] = 100 })
expect(books[1].title == "c" and books[2].title == "b" and books[3].title == "a", "recent first, then title")
print(("app_local_library_spec: %d checks"):format(checks))
