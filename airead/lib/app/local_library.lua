--[[--
Pure model of the 本机书籍 (local books) library: books found under one folder the user
picked, shown on the App bookshelf. No KOReader dependencies: the file system and the format
check are passed in, so the scan runs in specs.

scan(root, fs, opts) -> index { root, books = { book }, dirs = { [dir] = mtime }, truncated }
  book = { path, name, title, ext, size, mtime, dir }
  fs.list(dir) -> array of entry names (nil when unreadable); fs.attributes(path) -> lfs-like
  { mode = "file" | "directory" | "link", size, modification }
  opts.is_supported(path) -> bool (KOReader's DocumentRegistry decides the formats)
  opts.skip(dir) -> bool (system folders inside the root), opts.max_depth (8), opts.max_books (5000)
Skipped: hidden entries, KOReader's *.sdr metadata folders and symbolic links.
]]

local LocalLibrary = {}

local MAX_DEPTH, MAX_BOOKS = 8, 5000

--- File name without its extension ("三体.epub" -> "三体"); names without one stay as they are.
function LocalLibrary.title_from_name(name)
    local title = name:match("^(.+)%.[^.]+$")
    return title or name
end

function LocalLibrary.scan(root, fs, opts)
    opts = opts or {}
    local index = { root = root, books = {}, dirs = {}, truncated = false }
    local max_depth, max_books = opts.max_depth or MAX_DEPTH, opts.max_books or MAX_BOOKS
    local function walk(dir, depth)
        local attributes = fs.attributes(dir)
        local names = attributes and attributes.mode == "directory" and fs.list(dir) or nil
        if not names then return end
        index.dirs[dir] = attributes.modification
        local sorted = {}
        for _i, name in ipairs(names) do sorted[#sorted + 1] = name end
        table.sort(sorted)
        local subdirs = {}
        for _i, name in ipairs(sorted) do
            if name:sub(1, 1) ~= "." then
                local path = dir:sub(-1) == "/" and dir .. name or dir .. "/" .. name
                local entry = fs.attributes(path)
                local mode = entry and entry.mode
                if mode == "directory" then
                    if not name:match("%.sdr$") and not (opts.skip and opts.skip(path)) then
                        subdirs[#subdirs + 1] = path
                    end
                elseif mode == "file" and (not opts.is_supported or opts.is_supported(path)) then
                    if #index.books >= max_books then
                        index.truncated = true
                        return
                    end
                    index.books[#index.books + 1] = {
                        path = path, name = name, title = LocalLibrary.title_from_name(name),
                        ext = (name:match("%.([^.]+)$") or ""):lower(),
                        size = entry.size, mtime = entry.modification, dir = dir,
                    }
                end
            end
        end
        if depth >= max_depth then return end
        for _i, path in ipairs(subdirs) do
            if index.truncated then return end
            walk(path, depth + 1)
        end
    end
    if type(root) == "string" and root ~= "" then walk(root, 0) end
    return index
end

--- True when a folder of the index changed (time or gone) since the scan, or there is none.
function LocalLibrary.changed(index, fs)
    if type(index) ~= "table" or type(index.dirs) ~= "table" then return true end
    for dir, mtime in pairs(index.dirs) do
        local attributes = fs.attributes(dir)
        if not attributes or attributes.mode ~= "directory" or attributes.modification ~= mtime then return true end
    end
    return false
end

local function inside(path, folder)
    return path == folder or path:sub(1, #folder + 1) == folder .. "/"
end

--- Whether `path` can be the library folder: not empty, not "/", and neither inside nor
-- containing a system folder (KOReader, the Kindle system, extensions...). Returns true, or
-- false and "empty" | "root" | "system".
function LocalLibrary.validate_root(path, forbidden)
    if type(path) ~= "string" or path == "" then return false, "empty" end
    path = path:gsub("/+$", "")
    if path == "" then return false, "root" end
    for _i, folder in ipairs(forbidden or {}) do
        folder = folder:gsub("/+$", "")
        if folder ~= "" and (inside(path, folder) or inside(folder, path)) then return false, "system" end
    end
    return true
end

--- Most recently read first (last_read[path] = time, e.g. KOReader's reading history), then
-- by title, then by path.
function LocalLibrary.sort_recent(books, last_read)
    last_read = last_read or {}
    table.sort(books, function(a, b)
        local ta, tb = last_read[a.path] or 0, last_read[b.path] or 0
        if ta ~= tb then return ta > tb end
        if a.title ~= b.title then return a.title < b.title end
        return a.path < b.path
    end)
    return books
end

return LocalLibrary
