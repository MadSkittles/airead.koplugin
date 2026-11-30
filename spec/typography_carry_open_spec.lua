-- Opening a WeRead book's file gives it the book's typography first: the open chapter's live
-- values when it is the same book, else those of the book's file read last. Other files open
-- untouched.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function empty_module() return {} end
for _i, name in ipairs({ "airead.ui.book_reviews_view", "ui/widget/confirmbox", "ui/widget/inputdialog",
    "ui/widget/progressbardialog", "ui/widget/textviewer", "airead.lib.content", "airead.lib.shelf_groups" }) do
    package.preload[name] = empty_module
end
package.preload["airead.lib.book_reviews"] = function() return { format_date = function() return "" end } end
package.preload["ui/uimanager"] = function() return { scheduleIn = function() end } end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end }
end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring, file_exists = function() return true end }
end

-- Document settings by path; the order of events shows the target was written before it opened.
local docs, events = {}, {}
package.preload["docsettings"] = function()
    return {
        open = function(_self, path)
            local data = docs[path] or {}
            docs[path] = data
            return {
                data = data,
                readSetting = function(_s, key) return data[key] end,
                saveSetting = function(_s, key, value) data[key] = value end,
                flush = function() events[#events + 1] = "flush " .. path end,
            }
        end,
    }
end
local history = {}
package.preload["readhistory"] = function() return { hist = history } end

local Library = require("airead.ui.library")

local function host_with(ui)
    return setmetatable({
        settings = { book_dirs = function() return { ["900001"] = "/cache/900001", ["900002"] = "/cache/900002" } end },
        ui = ui,
        closeWeReadUI = function() end,
        showInfo = function() end,
    }, { __index = Library })
end

-- Reading chapter 1 with font size 25 (not yet written to its settings): chapter 2 gets it.
local live = { copt_font_size = 22, last_xpointer = "/body/DocFragment[2]" }
local reader = {
    document = { file = "/cache/900001/c1.epub" },
    doc_settings = { data = live },
    config = { onSaveSettings = function() live.copt_font_size = 25 end },
    font = { onSaveSettings = function() live.font_face = "Noto Serif CJK SC" end },
    switchDocument = function(_self, path) events[#events + 1] = "open " .. path end,
}
host_with(reader):openFile("/cache/900001/c2.epub")
local c2 = docs["/cache/900001/c2.epub"]
expect(c2 and c2.copt_font_size == 25 and c2.font_face == "Noto Serif CJK SC", "chapter 2 gets the live typography")
expect(c2.last_xpointer == nil, "not the position")
expect(events[1] == "flush /cache/900001/c2.epub" and events[2] == "open /cache/900001/c2.epub",
    "written before it opens: " .. table.concat(events, ", "))

-- From the shelf (no book open): the book's file read last.
events = {}
docs["/cache/900001/c1.epub"] = { copt_font_size = 27 }
history[#history + 1] = { file = "/cache/900001/c1.epub", time = 100 }
history[#history + 1] = { file = "/books/other.epub", time = 200 }
local manager = { openFile = function(_self, path) events[#events + 1] = "open " .. path end }
host_with(manager):openFile("/cache/900001/c3.epub")
expect(docs["/cache/900001/c3.epub"].copt_font_size == 27, "the chapter read last")

-- The file read last is the one being opened: its own settings are the newest.
events = {}
docs["/cache/900001/c1.epub"] = { copt_font_size = 30 }
host_with(manager):openFile("/cache/900001/c1.epub")
expect(docs["/cache/900001/c1.epub"].copt_font_size == 30 and events[1] == "open /cache/900001/c1.epub",
    "nothing carried onto the newest file")

-- Another book open: its typography stays with it.
events = {}
local other_live = { copt_font_size = 40 }
local other = {
    document = { file = "/cache/900002/x.epub" },
    doc_settings = { data = other_live },
    switchDocument = function(_self, path) events[#events + 1] = "open " .. path end,
}
host_with(other):openFile("/cache/900001/c4.epub")
expect(docs["/cache/900001/c4.epub"].copt_font_size == 30, "the same book's file read last, not the other book")

-- Not a WeRead book: opened as it is.
events = {}
host_with(manager):openFile("/books/local.epub")
expect(docs["/books/local.epub"] == nil and events[1] == "open /books/local.epub", "local books untouched")
print(("typography_carry_open_spec: %d checks"):format(checks))
