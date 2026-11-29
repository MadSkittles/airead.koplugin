-- The book version from the Web Reader's page state (sent with highlights and page bookmarks as
-- bookVersion, like the Web reader does).
-- Run from the repo root with:
--   luajit spec/reader_state_version_spec.lua
package.path = "./?.lua;" .. package.path
local ReaderState = require("airead.lib.reader_state")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local html = '<script>window.__INITIAL_STATE__={"reader":{}};(function(){})();</script>'
local state = ReaderState.extract(html, function()
    return { reader = { bookInfo = { bookId = "900001", version = 1700000123 }, psvts = "ps" } }
end)
expect(state.version == 1700000123, "book version from bookInfo")
state = ReaderState.extract(html, function() return { reader = { bookInfo = { bookId = "1" } } } end)
expect(state.version == nil, "no version: nil")
print(("reader_state_version_spec: %d checks"):format(checks))
