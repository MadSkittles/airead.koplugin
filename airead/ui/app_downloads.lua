--[[--
书架多选 → 下载 (plugin mixin): download the selected books one after another (the
downloader runs one job at a time), without offering to read each one, then report.
]]

local PluginUtil = require("airead.lib.plugin_util")

local _ = PluginUtil.tr
local T = PluginUtil.T

local M = {}

--- books: shelf book entries; on_done({ done, failed }) after the last one.
function M:appDownloadBooks(books, on_done)
    local queue = {}
    for _i, book in ipairs(books or {}) do queue[#queue + 1] = book end
    local total, done, failed = #queue, 0, 0
    local next_book
    local function finish()
        require("airead.ui.app.widgets").toast(T(_("Downloaded %1 of %2 books"), done, total))
        if on_done then on_done({ done = done, failed = failed }) end
    end
    next_book = function()
        local book = table.remove(queue, 1)
        if not book then return finish() end
        local record = self:prepareBookRecord(book) or book
        self:loadChapters(record, function(chapters)
            local started = self.downloader:start(record, chapters or {}, "full", {
                offer_read = false,
                silent_completion = true,
                on_complete = function(ok)
                    if ok then done = done + 1 else failed = failed + 1 end
                    -- The downloader reports completion before it releases the job, so a
                    -- start from inside this callback would be refused as "in progress".
                    require("ui/uimanager"):scheduleIn(0.1, next_book)
                end,
            })
            if not started then
                failed = failed + 1
                next_book()
            end
        end)
    end
    next_book()
end

return M
