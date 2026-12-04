-- Leaving a book. Taps made while it closes (seconds on a Kindle) wait for KOReader and are read
-- afterwards:
-- * a second 退出 must not close the closed reader again: KOReader's onHome reads its document,
--   gone by then, and crashes;
-- * the other taps must not land on the screen that replaces the book. The toolbar's ← is where
--   the App's first tab (书城) is, and a restored details page has its ← there too.
-- Run from the repo root with:
--   luajit spec/reader_exit_spec.lua
package.path = "./?.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local after_paint = {}
local UIManager = {
    scheduleIn = function() end,
    nextTick = function() end,
    tickAfterNext = function(_self, action) after_paint[#after_paint + 1] = action end,
    setDirty = function() end, show = function() end, close = function() end,
}
package.preload["ui/uimanager"] = function() return UIManager end
local held = {}
local input = { inhibitInputUntil = function(_self, value) held[#held + 1] = value end }
package.preload["device"] = function() return { input = input } end
package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    local quiet = { info = function() end, warn = function() end, err = function() end, dbg = function() end }
    quiet.scoped = function() return quiet end
    return quiet
end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end, T = function(text) return text end, display_error = tostring,
        file_exists = function() return false end, log_error = tostring,
        reader_open_perf = function() return 0 end,
    }
end
package.preload["airead.ui.app.theme"] = function()
    return { px = function(units) return math.ceil(units * 1.8) end }
end

-- 退出 closes the reader once. The toolbar's ← runs on the next tick: two taps read together
-- (KOReader was busy when they were made) give two, and the second finds the book closed.
local Chrome = require("airead.ui.reader_chrome")
local homes = 0
local reader = setmetatable({
    stopWeReadAutoTurn = function() end,
    ui = {
        document = { file = "/books/a.epub" },
        onHome = function(ui)
            homes = homes + 1
            ui.document = nil -- ReaderUI:closeDocument
        end,
    },
}, { __index = Chrome })
reader:chromeExit()
expect(homes == 1, "the book closes")
local ok, err = pcall(reader.chromeExit, reader)
expect(ok, "a second 退出 does nothing: " .. tostring(err))
expect(homes == 1, "the book closed once: " .. homes)

-- Closing a book holds input off once the screen after it (the App, the file browser, the next
-- 章节版 file) has been painted: the taps made meanwhile are read then, and dropped.
local Lifecycle = require("airead.lib.reader_lifecycle")
local function closing_reader()
    return setmetatable({
        progress_sync = { on_close_document = function() end },
        downloader = { cancelPrefetch = function() end },
        read_report = { on_close_document = function() end },
        ui = {},
        _teardownThoughtInterception = function() end,
        _teardownXPointerOverlayPrototype = function() end,
        _removeReaderHighlightTapGuard = function() end,
    }, { __index = Lifecycle })
end
closing_reader():onCloseDocument()
expect(#held == 0, "not while the book closes: KOReader reads the taps only after the next paint")
expect(#after_paint == 1, "held off after the next screen's paint")
after_paint[1]()
expect(#held == 1 and held[1] == true, "for KOReader's usual moment after a new screen (true)")

-- KOReader before Input:inhibitInputUntil had UIManager:discardEvents.
after_paint, held = {}, {}
input.inhibitInputUntil = nil
local discarded = {}
UIManager.discardEvents = function(_self, value) discarded[#discarded + 1] = value end
closing_reader():onCloseDocument()
after_paint[1]()
expect(#discarded == 1 and discarded[1] == true and #held == 0, "older KOReader: discardEvents(true)")

-- Neither: nothing to do, and no error.
after_paint, discarded = {}, {}
UIManager.discardEvents = nil
closing_reader():onCloseDocument()
for _i, action in ipairs(after_paint) do action() end
expect(#held == 0 and #discarded == 0, "nothing held off")

print(("reader_exit_spec: %d checks"):format(checks))
