-- KOReader keeps typography per file, and App books are read one chapter file at a time: the
-- next chapter opened with the defaults (font size 25 in chapter 1, 22 again in chapter 2).
-- airead.lib.typography_carry picks the typography out of a file's settings and finds the
-- book's file used last, so a book's chapters look alike.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Carry = require("airead.lib.typography_carry")

-- Typography: the bottom-menu options (copt_*), the font, style tweaks, the style sheet,
-- hyphenation and language, our paragraph CSS. Not the position, notes or statistics.
for _i, key in ipairs({ "copt_font_size", "copt_line_spacing", "copt_h_page_margins", "font_face",
    "font_family_fonts", "style_tweaks", "style_tweaks_enabled", "css", "hyphenation", "text_lang",
    "floating_punctuation", "airead_typeset" }) do
    expect(Carry.is_key(key), key .. " is typography")
end
for _i, key in ipairs({ "last_xpointer", "percent_finished", "annotations", "summary", "stats",
    "doc_props", "config_panel_index", "bookmarks" }) do
    expect(not Carry.is_key(key), key .. " is not typography")
end

local data = {
    copt_font_size = 25, copt_h_page_margins = { 10, 12 }, font_face = "Noto Serif CJK SC",
    airead_typeset = { paragraph_spacing = 1 }, last_xpointer = "/body/DocFragment[3]", percent_finished = 0.4,
}
local values = Carry.capture(data)
expect(values.copt_font_size == 25 and values.font_face == "Noto Serif CJK SC", "captured")
expect(values.last_xpointer == nil and values.percent_finished == nil, "the position stays with its file")
expect(Carry.capture(nil) and next(Carry.capture(nil)) == nil, "nothing from nothing")

-- apply(): writes what differs (tables copied, not shared) and says whether anything changed.
local saved = { copt_font_size = 22, copt_h_page_margins = { 10, 12 } }
local target = {
    readSetting = function(_self, key) return saved[key] end,
    saveSetting = function(_self, key, value) saved[key] = value end,
}
expect(Carry.apply(target, values) == true, "changed")
expect(saved.copt_font_size == 25 and saved.font_face == "Noto Serif CJK SC", "applied")
expect(saved.airead_typeset ~= values.airead_typeset and saved.airead_typeset.paragraph_spacing == 1,
    "a copy of each table")
expect(Carry.apply(target, values) == false, "nothing to change the second time")

-- The book folder of a file, among the books' folders.
local dirs = { ["900001"] = "/cache/900001", ["MP_WXS_1"] = "/cache/MP_WXS_1" }
expect(Carry.book_dir("/cache/900001/书 - 第2章.epub", dirs) == "/cache/900001", "a chapter of a book")
expect(Carry.book_dir("/cache/9000012/x.epub", dirs) == nil, "not a prefix of another id")
expect(Carry.book_dir("/books/local.epub", dirs) == nil, "not a WeRead book")

-- The book's file read last (KOReader's history entries carry the time). When that is the file
-- being opened, its own settings are the newest: the caller carries nothing.
local history = {
    { file = "/books/other.epub", time = 500 },
    { file = "/cache/900001/书 - 第1章.epub", time = 300 },
    { file = "/cache/900001/书 - 第2章.epub", time = 400 },
}
expect(Carry.latest_in_dir("/cache/900001", history) == "/cache/900001/书 - 第2章.epub", "the chapter read last")
expect(Carry.latest_in_dir("/cache/MP_WXS_1", history) == nil, "none read yet")
expect(Carry.latest_in_dir("/cache/9000", history) == nil, "a folder name is not a prefix match")
print(("typography_carry_spec: %d checks"):format(checks))
