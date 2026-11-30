--[[--
Typography carried between a book's files. KOReader keeps typography per file (the bottom-menu
options as copt_*, the font, style tweaks, the style sheet, hyphenation), and WeRead books from
the App are read one chapter file at a time: without this every new chapter opened with the
defaults. Before a book's file opens it gets the values of the book's file used last.

Pure helpers; the plugin side is M:carryTypographyTo in airead/ui/library.lua.
]]

local M = {}

local NAMED = {
    font_face = true, font_family_fonts = true,                 -- ReaderFont
    style_tweaks = true, style_tweaks_enabled = true,            -- ReaderStyleTweak
    css = true,                                                  -- ReaderTypeset
    text_lang = true, text_lang_embedded_langs = true,           -- ReaderTypography
    hyphenation = true, hyph_trust_soft_hyphens = true, hyph_soft_hyphens_only = true,
    hyph_force_algorithmic = true, floating_punctuation = true,
    airead_typeset = true,                                       -- 段间距 / 首行缩进
}

--- Whether a document setting is typography (not the position, notes or statistics).
function M.is_key(key)
    return type(key) == "string" and (NAMED[key] == true or key:sub(1, 5) == "copt_")
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = copy(item) end
    return out
end

local function same(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for key, value in pairs(a) do
        if not same(value, b[key]) then return false end
    end
    for key in pairs(b) do
        if a[key] == nil then return false end
    end
    return true
end

--- The typography values in a document's settings table (DocSettings.data).
function M.capture(data)
    local out = {}
    for key, value in pairs(type(data) == "table" and data or {}) do
        if M.is_key(key) then out[key] = copy(value) end
    end
    return out
end

--- Write `values` into a DocSettings; true when something changed.
function M.apply(doc_settings, values)
    local changed = false
    for key, value in pairs(values or {}) do
        if not same(doc_settings:readSetting(key), value) then
            doc_settings:saveSetting(key, copy(value))
            changed = true
        end
    end
    return changed
end

--- The book folder `path` is in, among the books' folders ({ [book_id] = dir }); nil for other files.
function M.book_dir(path, dirs)
    if type(path) ~= "string" then return nil end
    for _id, dir in pairs(dirs or {}) do
        if type(dir) == "string" and dir ~= "" and path:sub(1, #dir + 1) == dir .. "/" then
            return dir
        end
    end
    return nil
end

--- The file of folder `dir` read last in KOReader's history ({ file, time } entries); nil when
-- none. (When it is the file being opened, that file's own settings are the newest.)
function M.latest_in_dir(dir, history)
    local best, best_time
    local prefix = dir .. "/"
    for _i, item in ipairs(history or {}) do
        local file = type(item) == "table" and item.file or nil
        local time = type(item) == "table" and tonumber(item.time) or 0
        if type(file) == "string" and file:sub(1, #prefix) == prefix and (not best_time or time > best_time) then
            best, best_time = file, time
        end
    end
    return best
end

return M
