-- Scenario (MOCK profile): the book detail page with preset details (the book of the demo
-- video; no cover, so the placeholder shows, as in the video), for comparing against the
-- closed-source frame.
local dev = ...
assert(dev.plugin().settings.mock_endpoint, "mock-book-fidelity must run in the mock profile")

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("store")
        local page = require("airead.ui.app.book_page"):new(app, { bookId = "990201", title = "鲁迅全集（全20卷）",
            author = "鲁迅" })
        page.info = {
            title = "鲁迅全集（全20卷）", author = "鲁迅", newRating = 934, newRatingCount = 7095,
            newRatingDetail = { good = 6655, fair = 343, poor = 97 }, totalWords = 4562000, readingCount = 1,
        }
        app.app_shell:push(page)
    end},
    {2, function()
        dev.shot("book-fidelity")
        app.app_shell:close()
        dev.done()
    end},
}
