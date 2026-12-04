-- The top bar's room is reserved before the first render. Shown only once the book was ready,
-- the crengine header changed the page height after the layout: every open laid the book out
-- twice, and the layout KOReader cached on close (with the header) never matched the next
-- open's first layout (without it): "cached rendering is invalid (page height mismatch)".
-- Run from the repo root with:
--   luajit spec/reader_topbar_layout_cache_spec.lua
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
    return { tr = function(text) return text end, T = function(text) return text end, thought_perf = function() end }
end
package.preload["airead.ui.app.theme"] = function()
    return { px = function(units) return math.ceil(units * 1.8) end }
end
package.preload["airead.lib.annotations"] = function() return {} end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function() return { warn = function() end } end
package.preload["airead.lib.thought_db"] = function() return {} end
package.preload["airead.ui.thought_popup"] = function() return {} end
package.preload["airead.ui.thought_popup.popup_config"] = function() return {} end
package.preload["ui/time"] = function() return {} end

local Chrome = require("airead.ui.reader_chrome")
local Controller = require("airead.ui.annotations_controller")

------------------------------------------------------------------------------
-- reader_chrome: reserve early, then the ready book only adds the painter.

local stored = {}
local events, header_font = {}, 20
local function new_host()
    events = {}
    header_font = 20
    return setmetatable({
        settings = {
            get = function(_self, key, default) if stored[key] ~= nil then return stored[key] end return default end,
            set = function(_self, key, value) stored[key] = value end,
            flush = function() end,
        },
        ui = {
            rolling = {},
            document = {
                configurable = { status_line = 1 },
                _document = {
                    getIntProperty = function() return header_font end,
                    setIntProperty = function(_self, key, value)
                        if key == "crengine.page.header.font.size" then header_font = value end
                    end,
                },
            },
            handleEvent = function(_self, event) events[#events + 1] = event end,
        },
        view = { view_modules = {} },
    }, { __index = Chrome })
end

local function status_lines()
    local out = {}
    for _i, event in ipairs(events) do
        if event.name == "SetStatusLine" then out[#out + 1] = event.arg end
    end
    return out
end

local host = new_host()
expect(host:reserveWeReadTopBarEarly() == true, "reserved")
expect(#status_lines() == 1 and status_lines()[1] == 0, "header shown before the first render")
expect(header_font ~= 20, "header at the top bar's height before the first render")
local reserved_font = header_font

-- The ready book: the painter, and no second relayout.
host:applyWeReadTopBar()
expect(#status_lines() == 1, "no SetStatusLine once the book is ready: it would lay the book out again")
expect(header_font == reserved_font, "header font left as reserved")
expect(host.view.view_modules.airead_topbar ~= nil, "top bar painter registered")

-- Switching the top bar off while reading gives the book its own header back.
host:removeWeReadTopBar()
local lines = status_lines()
expect(lines[#lines] == 1 and header_font == 20, "book's header setting and font restored")
expect(host.view.view_modules.airead_topbar == nil, "painter removed")
-- And on again: reserved anew.
host:applyWeReadTopBar()
lines = status_lines()
expect(lines[#lines] == 0 and header_font == reserved_font, "switched back on reserves the room again")

-- Closing keeps crengine as it is: the layout cached on close has the header, like the next open.
local before = #events
host:removeWeReadTopBar(true)
expect(#events == before and header_font == reserved_font, "closing sends nothing")

-- Nothing reserved when the top bar is off, the App interface is off, or the book is not paginated by crengine.
stored.reader_chrome = { status = { top_bar = false } }
host = new_host()
expect(not host:reserveWeReadTopBarEarly() and #events == 0 and header_font == 20, "top bar off")
stored.reader_chrome = { enabled = false }
host = new_host()
expect(not host:reserveWeReadTopBarEarly() and #events == 0, "App interface off")
stored.reader_chrome = nil
host = new_host()
host.ui.rolling = nil
expect(not host:reserveWeReadTopBarEarly() and #events == 0, "not a crengine document")

-- A book whose room was not reserved early (none of the above) still gets it when ready.
host = new_host()
host:applyWeReadTopBar()
expect(#status_lines() == 1 and status_lines()[1] == 0, "late reservation still works")

------------------------------------------------------------------------------
-- onReadSettings: WeRead books and 本机书籍 read with the App interface reserve the room.

local function settings_host(opts)
    local reserved = 0
    local plugin = {
        ui = {
            document = { file = opts.file, setStyleSheet = function() end },
            doc_settings = {},
            typeset = { css = "base.css" },
        },
        detectWeReadBook = function() return opts.book_id end,
        annotationsShown = function() return true end,
        localBookUsesAppChrome = function(_self, file) return opts.app_local == file end,
        reserveWeReadTopBarEarly = function() reserved = reserved + 1 return true end,
    }
    plugin.onReadSettings = Controller.onReadSettings
    plugin:onReadSettings()
    return reserved
end

expect(settings_host({ file = "/books/a.epub", book_id = "1001" }) == 1, "WeRead book")
expect(settings_host({ file = "/books/b.epub", app_local = "/books/b.epub" }) == 1, "本机书籍 with the App interface")
expect(settings_host({ file = "/books/c.epub" }) == 0, "other books untouched")

print(("reader_topbar_layout_cache_spec: %d checks"):format(checks))
