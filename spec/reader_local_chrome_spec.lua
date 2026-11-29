-- Local books opened from the App (本机书籍) get the WeRead reading interface without the
-- WeRead-only parts: nothing is synced, no 书友互动, 读完 is KOReader's own status.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, setDirty = function() end, show = function() end, close = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
end
package.preload["libs/libkoreader-lfs"] = function()
    return { attributes = function(path, what) if what == "mode" and path:find("%.epub$") then return "file" end end }
end

local Chrome = require("airead.ui.reader_chrome")
local LocalBooks = require("airead.ui.app_local_books")
local ToolbarModel = require("airead.lib.app.toolbar_model")

-- Only books opened from 本机书籍 are marked (the reader is a new plugin instance).
local opened = {}
local app = setmetatable({ openFile = function(_self, path) opened[#opened + 1] = path end }, { __index = LocalBooks })
expect(not app:localBookUsesAppChrome("/books/a.epub"), "not opened from the App")
app:appOpenLocalBook({ local_path = "/books/a.epub" })
expect(opened[1] == "/books/a.epub", "opened")
local reader_instance = setmetatable({}, { __index = LocalBooks })
expect(reader_instance:localBookUsesAppChrome("/books/a.epub"), "the reader's instance sees the mark")
expect(not reader_instance:localBookUsesAppChrome("/books/b.epub"), "other files keep KOReader's interface")
-- The mark is also kept in the book's own KOReader settings, so the book keeps the App
-- interface when KOReader reopens it later (at start-up the session mark is gone).
local function sidecar(values)
    return {
        readSetting = function(_self, key) return values[key] end,
        saveSetting = function(_self, key, value) values[key] = value end,
    }
end
local a_settings = {}
expect(reader_instance:localBookUsesAppChrome("/books/a.epub", sidecar(a_settings)), "opened from the App")
local marked = false
for _key, value in pairs(a_settings) do marked = marked or value == true end
expect(marked, "the mark is saved with the book")
expect(reader_instance:localBookUsesAppChrome("/books/b.epub", sidecar(a_settings)), "a marked book, after a restart")
expect(not reader_instance:localBookUsesAppChrome("/books/c.epub", sidecar({})), "never opened from the App")

-- Selection: 划线 saves locally only; 写想法 saves a local note (no 公开发布).
local synced = 0
local doc_status
local function host(local_book)
    return setmetatable({
        _chrome_book_id = not local_book and "900001" or nil,
        _chrome_local = local_book or nil,
        settings = { get = function(_self, _key, default) return default end, set = function() end, flush = function() end },
        ui = {
            annotation = { annotations = {} },
            doc_settings = {
                readSetting = function(_self, key) if key == "summary" then return { status = doc_status } end end,
                saveSetting = function(_self, key, value) if key == "summary" then doc_status = value.status end end,
            },
        },
        syncWeReadHighlight = function() synced = synced + 1 return true end,
        markWeReadFinished = function() synced = synced + 1 end,
    }, { __index = Chrome })
end
local hl = { selected_text = { text = "一段文字" }, saveHighlight = function() return 1 end, onClose = function() end }
local function action(list, label)
    for _i, item in ipairs(list) do if item.label == label then return item end end
end
local local_host = host(true)
local actions = local_host:chromeSelectionActions(hl, "一段文字")
action(actions, "Underline").callback()
expect(synced == 0, "local highlight is not synced")
expect(action(actions, "Write thought") ~= nil and action(actions, "Look up") ~= nil and action(actions, "Copy") ~= nil,
    "the same popup actions")
local buttons = local_host:chromeThoughtButtons(function() end, function() end)
expect(#buttons == 2 and buttons[2].text == "Save", "local thought: Cancel / Save")
local weread_host = host(false)
action(weread_host:chromeSelectionActions(hl, "一段文字"), "Underline").callback()
expect(synced == 1, "WeRead highlight is synced")
expect(#weread_host:chromeThoughtButtons(function() end, function() end) == 3, "WeRead thought: private / publish")

-- 读完 of a local book is KOReader's own status (the 本机书籍 folder shows it as ✓).
doc_status = "reading"
local_host:chromeToggleFinished()
expect(doc_status == "complete" and synced == 1, "marked complete locally, nothing sent")
expect(local_host:chromeLocalFinished() == true, "finished")
local_host:chromeToggleFinished()
expect(doc_status == "reading", "unmarked")

-- The toolbar has no 书友互动 for local books.
local function ids(list)
    local result = {}
    for _i, cell in ipairs(list) do result[#result + 1] = cell.id end
    return table.concat(result, ",")
end
expect(ids(ToolbarModel.cells(true)) == "exit,toc,progress,typeset,device", "local toolbar")
expect(ids(ToolbarModel.cells(false)) == "exit,toc,discover,progress,typeset,device", "WeRead toolbar")
print(("reader_local_chrome_spec: %d checks"):format(checks))
