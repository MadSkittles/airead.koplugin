--[[--
The lock screen (KOReader's 封面 sleep screen) and Book information show a book's cover, which
KOReader takes from the file (or a custom cover). A WeRead book read one chapter file at a time
has none in those files, so the lock screen fell back to a random image. Each downloaded book
keeps one cover in its folder (Content.ensure_book_cover); when a file has no cover of its own,
KOReader's cover lookup is given that one. Whether a cover is shown at all stays KOReader's
setting (App 阅读设置 → 封面壁纸 switches KOReader's sleep screen to it).
]]

local M = {}

--- KOReader's cover of an image file, as it reads custom covers.
local function open_image(path)
    local DocumentRegistry = require("document/documentregistry")
    local doc = DocumentRegistry:openDocument(path)
    if not doc then return nil end
    local ok, cover = pcall(doc.getCoverPageImage, doc)
    doc:close()
    return ok and cover or nil
end

--- Wrap BookInfo:getCoverImage (KOReader's apps/filemanager/filemanagerbookinfo) once per
--- process. find_cover(file) -> image path or nil; open_cover(image) -> BlitBuffer or nil.
function M.install(BookInfo, find_cover, open_cover)
    if type(BookInfo) ~= "table" or BookInfo._airead_original_cover then return false end
    local original = BookInfo.getCoverImage
    if type(original) ~= "function" then return false end
    find_cover = find_cover or require("airead.lib.content").book_cover_for_file
    open_cover = open_cover or open_image
    BookInfo._airead_original_cover = original
    BookInfo.getCoverImage = function(self, document, file, force_orig)
        local cover, path = original(self, document, file, force_orig)
        if cover then return cover, path end
        local image = find_cover(file or (type(document) == "table" and document.file or nil))
        if not image then return cover, path end
        local ok, bb = pcall(open_cover, image)
        if ok and bb then return bb, image end
        return cover, path
    end
    return true
end

return M
