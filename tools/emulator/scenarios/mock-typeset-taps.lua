-- Scenario (MOCK profile): 字号 +/− taps in quick succession make one relayout. Three taps on +
-- leave the book as it is for a moment (the row shows the new size), then the size changes
-- once; three taps on − put it back.
local dev = ...
local ReaderUI = require("apps/reader/readerui")
local Content = require("airead.lib.content")
assert(dev.plugin().settings.mock_endpoint, "mock-typeset-taps must run in the mock profile")

local before, renders
local function size_row(app)
    for _i, row in ipairs(app:chromeTypesetRows()) do
        if row.key == "font_size" then return row.value_text end
    end
end
dev.run{
    {0.5, function()
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2, function()
        local app = dev.plugin()
        local record = app.settings:get("books", {})["900001"]
        local chapters = Content.fetch_catalog(app.client, { book_id = "900001" })
        app:appOpenChapterNow(record or { book_id = "900001", bookId = "900001" }, chapters[1])
    end},
    {8, function()
        local app = dev.plugin()
        local ui = ReaderUI.instance
        before = ui.document.configurable.font_size
        renders = 0
        local original = ui.document.setFontSize
        ui.document.setFontSize = function(doc, ...) renders = renders + 1 return original(doc, ...) end
        for _i = 1, 3 do app:chromeAdjustTypeset("font_size", 1) end
        dev.log("TAPS right after three taps: size", tostring(ui.document.configurable.font_size),
            "row shows", tostring(size_row(app)), "relayouts", renders)
    end},
    {1.2, function()
        local app = dev.plugin()
        local ui = ReaderUI.instance
        dev.log("TAPS a moment later: size", tostring(ui.document.configurable.font_size), "was", tostring(before),
            "relayouts", renders)
        for _i = 1, 3 do app:chromeAdjustTypeset("font_size", -1) end
    end},
    {1.2, function()
        local ui = ReaderUI.instance
        dev.log("TAPS back: size", tostring(ui.document.configurable.font_size), "relayouts", renders)
        ui:onHome()
        dev.done()
    end},
}
