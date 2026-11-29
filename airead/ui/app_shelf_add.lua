--[[--
加入书架 (plugin mixin) for the App's book detail page: one immediate write
(/mp/shelf/addToShelf), a toast, then the shelf snapshot is refreshed so the page shows
已在书架. Not queued: it is an online action while browsing the store.
]]

local WriteModel = require("airead.lib.app.write_model")
local PluginUtil = require("airead.lib.plugin_util")
local logger = require("airead.lib.logger")

local _ = PluginUtil.tr

local M = {}

local function failure_text(verdict)
    if verdict == "shelf_full" then return _("Your bookshelf is full") end
    if verdict == "captcha" then return _("WeRead asks for a verification. Please try again later.") end
    return _("Could not add to bookshelf")
end

function M:appBookOnShelf(book_id)
    local snapshot = self:getAppShelfSnapshot() or {}
    for _i, book in ipairs(type(snapshot.books) == "table" and snapshot.books or {}) do
        if tostring(book.bookId or book.book_id) == tostring(book_id) then return true end
    end
    return false
end

--- on_done(ok, reason): reason is a WriteModel verdict, "network" or "offline".
function M:appAddToShelf(book, on_done)
    local book_id = book and (book.bookId or book.book_id)
    if not book_id then return end
    local function finish(ok, reason)
        if on_done then on_done(ok, reason) end
    end
    local started = self:runOnlineTask(_("Add to bookshelf"), function()
        local toast = require("airead.ui.app.widgets").toast
        local ok, response = pcall(self.client.web_write, self.client, WriteModel.path("add_to_shelf"),
            WriteModel.shelf_add_payload(book_id))
        local verdict = "network"
        if ok then verdict = WriteModel.classify(response) end -- nil = success
        if verdict == nil then
            toast(_("Added to bookshelf"))
            finish(true)
            -- Fetch the shelf again so the 书架 tab shows the book (a refresh already running
            -- is enough: it returns the new shelf too).
            return self:refreshAppShelf()
        end
        logger.warn("add to shelf failed:", verdict, ok and "" or PluginUtil.log_error(response))
        toast(failure_text(verdict))
        finish(false, verdict)
    end)
    if started == false then finish(false, "offline") end
end

return M
