-- 排版设置 additions: 段间距 and 首行缩进 as WeRead CSS appended to KOReader's style tweaks,
-- per book with a default for new books; fonts list for "Noto Serif ›".
package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
local scheduled, events = {}, {}
-- Run what is waiting (the pause after the last tap).
local function settle()
    local list = scheduled
    scheduled = {}
    for _i, item in ipairs(list) do item.fn() end
    return #list
end
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn } end,
        unschedule = function(_self, fn)
            for index = #scheduled, 1, -1 do if scheduled[index].fn == fn then table.remove(scheduled, index) end end
        end,
        setDirty = function() end, show = function() end, close = function() end,
    }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end

local Chrome = require("airead.ui.reader_chrome")

local stored, doc = {}, {}
local applied = 0
local styletweak = { getCssText = function() return "base-tweaks" end }
local function new_host()
    return setmetatable({
        settings = {
            get = function(_self, key, default) if stored[key] ~= nil then return stored[key] end return default end,
            set = function(_self, key, value) stored[key] = value end,
            flush = function() end,
        },
        ui = {
            styletweak = styletweak,
            doc_settings = {
                readSetting = function(_self, key) return doc[key] end,
                saveSetting = function(_self, key, value) doc[key] = value end,
            },
            document = { configurable = { font_size = 22 } },
            handleEvent = function(_self, event) events[#events + 1] = event end,
        },
        applyAnnotationVisibility = function() applied = applied + 1 end,
    }, { __index = Chrome })
end
local host = new_host()

-- Defaults: two-character first-line indent, the book's own paragraph spacing.
local css = host:chromeTypesetCss()
expect(css:find("text-indent: 2em", 1, true) and not css:find("margin-top", 1, true), "default css: " .. css)
expect(host:chromeIndentOn(), "indent on by default")

-- The CSS rides on KOReader's style tweaks (so every stylesheet rebuild keeps it).
host:installWeReadTypesetCss()
expect(styletweak:getCssText() == "base-tweaks" .. css, "tweaks + WeRead css")

-- 段间距 row, adjusted per book.
local spacing
for _i, row in ipairs(host:chromeTypesetRows()) do
    if row.key == "paragraph_spacing" then spacing = row end
end
expect(spacing and spacing.label == "Paragraph spacing" and spacing.value_text == "0.25", "spacing row default")
host:chromeAdjustTypeset("paragraph_spacing", 1)
-- Applied (and saved) a moment after the last tap; meanwhile the row shows the new value.
expect(doc.airead_typeset == nil and applied == 0, "not applied at once")
for _i, row in ipairs(host:chromeTypesetRows()) do
    if row.key == "paragraph_spacing" then spacing = row end
end
expect(spacing.value_text == "0.5", "the row shows it: " .. spacing.value_text)
expect(settle() == 1, "one apply waiting")
expect(doc.airead_typeset.paragraph_spacing == 0.5 and applied == 1, "spacing saved and applied")
expect(styletweak:getCssText():find("p + p { margin-top: 0.5em !important; }", 1, true), "spacing css")
expect(stored.reader_chrome.typeset_defaults.paragraph_spacing == 0.5, "new books follow")

-- 字号 +/−: taps in quick succession make one relayout with the last value (as 觅阅 does).
for _i = 1, 3 do host:chromeAdjustTypeset("font_size", 1) end
expect(#events == 0 and #scheduled == 1, "nothing laid out yet, one apply waiting")
local size_row
for _i, row in ipairs(host:chromeTypesetRows()) do
    if row.key == "font_size" then size_row = row end
end
expect(size_row.value_text == "25", "the row counts the taps: " .. size_row.value_text)
expect(scheduled[1].delay >= 0.3 and scheduled[1].delay <= 0.6, "about half a second after the last tap")
settle()
expect(#events == 1 and events[1].name == "SetFontSize" and events[1].arg == 25, "one relayout, the last value")
-- Gone before it was applied (the book closed): nothing is sent to a closed reader.
host:chromeAdjustTypeset("font_size", -1)
local document = host.ui.document
host.ui.document = nil
settle()
host.ui.document = document
expect(#events == 1, "nothing applied after the book closed")

-- 首行缩进 switch.
host:chromeToggleIndent()
expect(doc.airead_typeset.indent == false and not host:chromeIndentOn() and applied == 2, "indent off")
expect(styletweak:getCssText():find("text-indent: 0", 1, true), "no indent css")

-- Another book uses the defaults (for new books) until changed.
doc = {}
local other = new_host()
expect(not other:chromeIndentOn() and other:chromeTypesetCss():find("margin-top: 0.5em", 1, true),
    "new book uses the saved defaults")

-- Uninstall gives KOReader its method back.
host:uninstallWeReadTypesetCss()
expect(styletweak.getCssText == nil, "override removed")
print(("reader_typeset_spec: %d checks"):format(checks))
