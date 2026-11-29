-- Scenario (any profile): screenshot of the open book (friend-thought underlines, highlights).
local dev = ...
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        local ui = ReaderUI.instance
        dev.log("READER open:", tostring(ui ~= nil), "page:", tostring(ui and ui:getCurrentPage()))
        require("ui/uimanager"):setDirty(nil, "full")
    end},
    {1, function() dev.shot("reader-page") dev.done() end},
}
