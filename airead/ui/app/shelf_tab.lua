--[[--
Bookshelf tab (书架) of the App-style UI: search bar (local filter), title row with
导入 / 选择 / 刷新, a paged cover grid mixing books, user groups and the
public-account folder, and the public/private reading counts. 选择 switches to
multi-select (全选 / 选择书籍 / 取消, check marks, "已选择 N 本") with 下载 at the bottom.
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local ShelfModel = require("airead.lib.app.shelf_model")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")
local B = require("airead.ui.app.book_widgets")
local T = require("ffi/util").template

local function _(text) return I18n.tr(text) end
local px = Theme.px

local ShelfTab = {}
ShelfTab.__index = ShelfTab

-- host: plugin instance (see airead/ui/app_controller.lua for the methods used here)
function ShelfTab:new(host)
    return setmetatable({ host = host, page = 1, folder_key = nil, keyword = nil }, self)
end

function ShelfTab:onShow(shell)
    self.shell = shell
    if not self.requested_initial_refresh and self.host:appShelfIsEmpty() then
        self.requested_initial_refresh = true
        self:refreshFromCloud()
    end
end

function ShelfTab:invalidate()
    self.model = nil
end

------------------------------------------------------------------------------
-- Multi-select (rules in ShelfModel: a group tile stands for its books, public
-- accounts are not downloadable).

function ShelfTab:startSelecting()
    self.selecting, self.selected = true, {}
    if self.shell then self.shell:refresh() end
end

function ShelfTab:stopSelecting()
    self.selecting, self.selected = false, nil
    if self.shell then self.shell:refresh() end
end

--- Selected books in shelf order.
function ShelfTab:selectedBooks()
    return ShelfModel.selected_books(self.selected or {}, self:data().tiles)
end

--- Tap on a tile while selecting: (de)select the book, or every book of a group.
function ShelfTab:toggleTile(tile)
    if tile.kind == "local" or tile.kind == "local_book" then
        return W.toast(_("Books on this device need no download"))
    end
    if #ShelfModel.tile_books(tile) == 0 then return W.toast(_("Public accounts can't be batch downloaded")) end
    ShelfModel.toggle_tiles(self.selected, { tile })
    if self.shell then self.shell:refresh("ui") end
end

--- 全选 / 取消全选 for every tile of the current level (all pages).
function ShelfTab:selectAll()
    ShelfModel.toggle_tiles(self.selected, (self:items()))
    if self.shell then self.shell:refresh("ui") end
end

--- Multi-select bar: 下载 / 移出书架 / 私密阅读 icons in the tab cells (closed-source layout).
-- 移出书架 goes through the e-ink protocol (after the 墨水屏客户端授权 and a confirmation);
-- 私密阅读 stays gray (read-only by the owner's choice).
function ShelfTab:bottomOverride(_width)
    if not self.selecting then return nil end
    local function cell(icon, callback, disabled)
        return W.tappable(CenterContainer:new{
            dimen = Geom:new{ w = px(Theme.nav_cell), h = px(Theme.nav_h) },
            W.icon(icon, Theme.nav_icon - 2, { dim = disabled }),
        }, callback)
    end
    local function unsupported() W.toast(_("Not supported yet")) end
    return HorizontalGroup:new{
        align = "center",
        cell("download", function()
            local books = self:selectedBooks()
            if #books == 0 then return W.toast(_("Select books to download first")) end
            self:stopSelecting()
            self.host:appDownloadBooks(books)
        end),
        W.hspace(Theme.nav_gap),
        cell("shelf-remove", function()
            local books = self:selectedBooks()
            if #books == 0 then return W.toast(_("Select books to remove first")) end
            self.host:appConfirmRemoveFromShelf(books, function()
                self:stopSelecting()
                self:invalidate()
                if self.shell then self.shell:refresh() end
            end)
        end),
        W.hspace(Theme.nav_gap),
        cell("mask-outline", unsupported, true),
    }
end

function ShelfTab:refreshFromCloud(show_toast)
    self.host:refreshAppShelf(function(ok)
        self:invalidate()
        if self.shell then self.shell:refresh() end
        if ok and show_toast then W.toast(_("Bookshelf updated")) end
    end)
end

local NO_LOCAL_BOOKS = {}

--- Tiles of the current shelf snapshot and of the 本机书籍 (rebuilt whenever either changed).
function ShelfTab:data()
    local snapshot = self.host:getAppShelfSnapshot()
    local local_books = self.host.getAppLocalBooks and self.host:getAppLocalBooks() or NO_LOCAL_BOOKS
    if not self.model or self.model_snapshot ~= snapshot or self.model_local ~= local_books then
        self.model_snapshot, self.model_local = snapshot, local_books
        self.model = ShelfModel.build(snapshot, {
            mp_label = _("WeChat official accounts"),
            local_books = local_books,
            local_label = _("Books on this device"),
        })
    end
    return self.model
end

local function book_tile(book)
    if book.local_path then return { kind = "local_book", key = "local:" .. book.local_path, book = book } end
    return { kind = "book", key = "book:" .. tostring(book.bookId or book.book_id), book = book }
end

local function matches(book, needle)
    for _i, value in ipairs({ book.title, book.author }) do
        if type(value) == "string" and value:lower():find(needle, 1, true) then return true end
    end
    return false
end

function ShelfTab:currentFolder()
    if not self.folder_key then return nil end
    for _i, tile in ipairs(self:data().tiles) do
        if tile.key == self.folder_key then return tile end
    end
end

--- Tiles shown at the current level (whole shelf, one folder, or search results).
function ShelfTab:items()
    local model = self:data()
    if self.keyword and self.keyword ~= "" then
        local needle, result = self.keyword:lower(), {}
        for _i, tile in ipairs(model.tiles) do
            if tile.kind == "book" then
                if matches(tile.book, needle) then result[#result + 1] = tile end
            else
                for _j, book in ipairs(tile.books) do
                    if matches(book, needle) then result[#result + 1] = book_tile(book) end
                end
            end
        end
        return result
    end
    local folder = self:currentFolder()
    if folder then
        local result = {}
        for _i, book in ipairs(folder.books) do result[#result + 1] = book_tile(book) end
        return result, folder
    end
    return model.tiles
end

function ShelfTab:pageCount()
    return self.page_count or 1
end

function ShelfTab:setPage(page)
    self.page = page
end

function ShelfTab:enterFolder(tile)
    self.folder_key = tile.key
    self.page = 1
    self.shell:refresh("flashui")
end

function ShelfTab:leaveFolder()
    self.folder_key = nil
    self.page = 1
    self.shell:refresh("flashui")
end

--- The 本机书籍 folder changed (imported, rescanned): rebuild the tiles.
function ShelfTab:localChanged()
    self:invalidate()
    if self.shell then self.shell:refresh("flashui") end
end

function ShelfTab:clearKeyword()
    self.keyword = nil
    self.page = 1
    self.shell:refresh("flashui")
end

function ShelfTab:editKeyword()
    self.host:showAppTextInput{
        title = _("Search bookshelf"),
        text = self.keyword or "",
        hint = _("Title or author"),
        clear_text = self.keyword and _("Clear") or nil,
        callback = function(text)
            text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            self.keyword = text ~= "" and text or nil
            self.folder_key = nil
            self.page = 1
            self.shell:refresh("flashui")
        end,
    }
end

-- Grid geometry for the content area, after the closed-source shelf (1072 px wide: columns
-- 255 px apart from the left margin, 191 x 275 covers at the left of their column, titles up
-- to ~216 px, rows sharing the grid height evenly).
function ShelfTab:geometry(width, grid_h)
    local inner = width - 2 * px(Theme.margin)
    local cols = inner >= px(400) and 4 or 3
    local cell_w = math.floor(inner / (cols - 0.13))
    local tile_w = math.floor(cell_w * 0.75)
    local cover_h = math.floor(tile_w * 1.44)
    local probe = W.text("书", Theme.font_body, { bold = true })
    local title_h = probe:getSize().h
    probe:free()
    local min_gap = px(8)
    local tile_body = cover_h + px(B.TITLE_GAP) + title_h
    local rows = math.max(1, math.floor((grid_h + min_gap) / (tile_body + min_gap)))
    local row_gap = math.min(px(56), math.max(min_gap, math.floor(grid_h / rows) - tile_body))
    return { inner = inner, cols = cols, rows = rows, col_gap = cell_w - tile_w, row_gap = row_gap,
        cell_w = cell_w, tile_w = tile_w, cover_h = cover_h, title_w = math.floor(cell_w * 0.85) }
end

function ShelfTab:buildTile(tile, g)
    local host = self.host
    local on_select = self.selecting and function() self:toggleTile(tile) end or nil
    local widget
    if tile.kind == "book" then
        local book = tile.book
        widget = B.coverTile{
            title = book.title or "",
            cover_path = host:appCoverPath(book),
            width = g.tile_w,
            cover_height = g.cover_h,
            title_width = g.title_w,
            mp = tostring(book.bookId or ""):sub(1, 7) == "MP_WXS_",
            private = book.secret == 1 or book.secret == true,
            finished = book.finishReading == 1 or book.finishReading == true,
            -- Downloaded books: where they were left (finished ones show their mark instead).
            progress = not on_select and not (book.finishReading == 1 or book.finishReading == true)
                and tonumber(book.localPercent) or nil,
            -- Tap: read (closed-source App); long press: the details page.
            callback = on_select or function() host:appReadBook(book) end,
            hold_callback = not on_select and function() host:appOpenBook(book) end or nil,
        }
    elseif tile.kind == "local_book" then
        local book = tile.book
        widget = B.coverTile{
            title = book.title or "",
            cover_path = host:appCoverPath(book),
            width = g.tile_w,
            cover_height = g.cover_h,
            title_width = g.title_w,
            finished = host:appLocalBookFinished(book),
            callback = on_select or function() host:appOpenLocalBook(book) end,
        }
    else
        widget = B.folderTile{
            title = tile.label ~= "" and tile.label or _("Unnamed group"),
            books = tile.books,
            cover_path_for = function(book) return host:appCoverPath(book) end,
            width = g.tile_w,
            cover_height = g.cover_h,
            title_width = g.title_w,
            mp = tile.kind == "mp",
            label = tile.kind == "mp" and ShelfModel.mp_has_updates(tile.books) and _("Updated") or nil,
            callback = on_select or function() self:enterFolder(tile) end,
        }
    end
    if not on_select or #ShelfModel.tile_books(tile) == 0 then return widget end
    -- Selecting: a check circle in the cover's bottom-right corner (covers are left-aligned).
    local size = widget:getSize()
    local mark = W.icon(ShelfModel.all_selected(self.selected, { tile }) and "check-filled" or "check-empty", 23.5)
    local ms = mark:getSize()
    mark.overlap_offset = { g.tile_w - ms.w - px(4), g.cover_h - ms.h - px(4) }
    return OverlapGroup:new{ dimen = Geom:new{ w = size.w, h = size.h }, allow_mirroring = false, widget, mark }
end

function ShelfTab:render(width, height)
    local margin = px(Theme.margin)
    local items, folder = self:items()
    local inner = width - 2 * margin
    -- Search bar on every level (also inside a group, as in the closed-source App).
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(5),
        W.searchBar(inner, self.keyword, function() self:editKeyword() end, {
            placeholder = _("Search"),
            on_clear = function() self:clearKeyword() end,
        }),
        W.vspace(4.5),
    }
    if self.selecting then
        -- 全选 (left) | 选择书籍 (centre) | 取消 (right, like the title actions)
        local row_h = W.titleRow(inner, _("Bookshelf"), {}):getSize().h
        local third = math.floor(inner / 3)
        local all = ShelfModel.all_selected(self.selected, items)
        header[#header + 1] = HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = third, h = row_h },
                W.tappable(W.text(all and _("Deselect all") or _("Select all"), Theme.font_action, { bold = true }),
                    function() self:selectAll() end) },
            CenterContainer:new{ dimen = Geom:new{ w = inner - 2 * third, h = row_h },
                W.text(_("Select books"), Theme.font_action, { bold = true }) },
            RightContainer:new{ dimen = Geom:new{ w = third, h = row_h },
                HorizontalGroup:new{
                    align = "center",
                    W.tappable(W.text(_("Cancel"), Theme.font_action, { bold = true }), function() self:stopSelecting() end),
                    W.hspace(11.9),
                } },
        }
    else
        local actions
        if folder and folder.kind == "local" then
            -- 本机书籍: 导入 changes the folder, 刷新 rescans it (nothing to select or download).
            actions = {
                W.iconText("plus-circle", _("Import"), function()
                    self.host:appChooseLocalFolder(function() self:localChanged() end)
                end),
                W.iconText("refresh", _("Refresh"), function()
                    local count = self.host:appRefreshLocalBooks()
                    self:localChanged()
                    W.toast(T(_("%1 local books"), count))
                end),
            }
        else
            actions = {
                W.iconText("plus-circle", _("Import"), function()
                    self.host:showAppImportSheet(function() self:localChanged() end)
                end),
                W.iconText("check-circle", _("Select"), function() self:startSelecting() end),
                W.iconText("refresh", _("Refresh"), function() self:refreshFromCloud(true) end),
            }
        end
        local title = folder and (folder.label ~= "" and folder.label or _("Unnamed group")) or _("Bookshelf")
        header[#header + 1] = W.titleRow(inner, title, actions, {
            back_callback = folder and function() self:leaveFolder() end or nil,
        })
    end
    header[#header + 1] = W.vspace(6.7)

    local model = self:data()
    -- The whole shelf's counts, also inside a group and for a search (closed-source App).
    local footer_text = self.selecting and T(_("%1 selected"), #self:selectedBooks())
        or folder and folder.kind == "local" and T(_("%1 local books"), #folder.books)
        or T(_("%1 public · %2 private"), model.public, model.private)
    local footer = VerticalGroup:new{
        align = "center",
        CenterContainer:new{ dimen = Geom:new{ w = width, h = px(25.1) }, W.text(footer_text, Theme.ref(25)) },
        W.vspace(7.2),
    }

    local grid_h = height - header:getSize().h - footer:getSize().h
    local g = self:geometry(width, grid_h)
    local slice, page, page_count = ShelfModel.page(items, self.page, g.cols * g.rows)
    self.page, self.page_count = page, page_count

    local grid = VerticalGroup:new{ align = "left" }
    local visible_books = {}
    for row_index = 1, g.rows do
        local row = HorizontalGroup:new{ align = "top" }
        for col = 1, g.cols do
            local tile = slice[(row_index - 1) * g.cols + col]
            if not tile then break end
            local cell = self:buildTile(tile, g)
            row[#row + 1] = cell
            if col < g.cols then
                -- Pad every cell to the column width (titles may be wider than covers).
                row[#row + 1] = HorizontalSpan:new{ width = math.max(0, g.cell_w - cell:getSize().w) }
            end
            if tile.book then
                visible_books[#visible_books + 1] = tile.book
            else
                for index = 1, math.min(4, #tile.books) do visible_books[#visible_books + 1] = tile.books[index] end
            end
        end
        if #row > 0 then
            grid[#grid + 1] = row
            grid[#grid + 1] = VerticalSpan:new{ width = g.row_gap }
        end
    end
    if #slice == 0 then
        grid[#grid + 1] = CenterContainer:new{
            dimen = Geom:new{ w = inner, h = math.floor(grid_h / 2) },
            W.text(self.host:appShelfIsEmpty() and _("Bookshelf is empty. Tap Refresh to load it.")
                or _("No matching books"), Theme.font_body, { color = Theme.gray }),
        }
    end
    self.host:loadAppCovers(visible_books, function()
        if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
    end)

    local used = header:getSize().h + grid:getSize().h + footer:getSize().h
    return VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{ W.hspace(Theme.margin), VerticalGroup:new{ align = "left", header, grid } },
        VerticalSpan:new{ width = math.max(0, height - used) },
        footer,
    }
end

return ShelfTab
