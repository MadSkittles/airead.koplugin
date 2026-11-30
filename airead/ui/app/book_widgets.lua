--[[--
Book widgets of the App-style UI: cropped covers, title placeholders, the
private-reading badge, public-account cards, shelf cover tiles, group/public-account
folder tiles and the two-column recommendation row. Sizes on the shelf follow the
closed-source shelf screenshot (1072 px wide).
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local CoverLayout = require("airead.lib.cover_layout")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local px = Theme.px
local B = {}

local TITLE_GAP = 3.9 -- cover -> title (design units; 7 px on a 1072 px screen)
B.TITLE_GAP = TITLE_GAP

local function render_scaled(path, width, height, contain)
    local ok, bb = pcall(function()
        local RenderImage = require("ui/renderimage")
        local source = RenderImage:renderImageFile(path, false)
        if not source then return nil end
        local sw, sh = source:getWidth(), source:getHeight()
        if sw < 1 or sh < 1 then
            source:free()
            return nil
        end
        local out
        if contain then
            -- Square avatars: keep proportions, center on white.
            local factor = math.min(width / sw, height / sh)
            local tw = math.max(1, math.floor(sw * factor + 0.5))
            local th = math.max(1, math.floor(sh * factor + 0.5))
            local scaled = RenderImage:scaleBlitBuffer(source, tw, th, true)
            out = Blitbuffer.new(width, height, scaled:getType())
            out:paintRect(0, 0, width, height, Blitbuffer.COLOR_WHITE)
            out:blitFrom(scaled, math.floor((width - tw) / 2), math.floor((height - th) / 2), 0, 0, tw, th)
            scaled:free()
        else
            local crop = CoverLayout.centerCrop(sw, sh, width, height)
            local filled = RenderImage:scaleBlitBuffer(source, crop.width, crop.height, true)
            out = Blitbuffer.new(width, height, filled:getType())
            out:blitFrom(filled, 0, 0, crop.offset_x, crop.offset_y, width, height)
            filled:free()
        end
        return out
    end)
    return ok and bb or nil
end

--- Cover image from a cached file, cropped to fill (or contained for avatars).
function B.coverImage(path, width, height, contain)
    if type(path) ~= "string" then return nil end
    local bb = render_scaled(path, width, height, contain)
    if not bb then return nil end
    return ImageWidget:new{ image = bb, width = width, height = height, image_disposable = true }
end

--- White card with a thin border and the title near the top (no cover available).
-- opts (store lists, closed-source 1.0.0): { color (border), bold, line_height,
-- pad_x / pad_top (design units) }
function B.placeholderCover(title, width, height, font_size, opts)
    opts = opts or {}
    local stroke = Theme.hairline()
    local inner_w = width - 2 * stroke
    local pad_top = px(opts.pad_top or 3.9)
    local text = TextBoxWidget:new{
        text = title or "",
        face = Theme.face(font_size or 15),
        bold = opts.bold,
        line_height = opts.line_height,
        width = inner_w - (opts.pad_x and 2 * px(opts.pad_x) or px(14)),
        alignment = "center",
        height = math.max(px(20), opts.pad_top and height - pad_top - px(5) or height - px(24)),
        height_overflow_show_ellipsis = true,
    }
    return FrameContainer:new{
        bordersize = stroke,
        color = opts.color,
        padding = 0,
        margin = 0,
        background = Theme.white,
        width = width,
        height = height,
        VerticalGroup:new{
            align = "center",
            VerticalSpan:new{ width = pad_top },
            CenterContainer:new{ dimen = Geom:new{ w = inner_w, h = text:getSize().h }, text },
        },
    }
end

-- Lower-left black pennant with a white mask: private reading.
local PrivateBadge = Widget:extend{ size = 0 }

function PrivateBadge:getSize()
    return Geom:new{ w = self.size, h = self.size }
end

function PrivateBadge:paintTo(bb, x, y)
    local s = self.size
    for row = 0, s - 1 do
        bb:paintRect(x, y + row, row + 1, 1, Theme.black)
    end
    if not self.mask then
        -- Face mask (24 x 26 design), 0.29 of the pennant, 0.12 / 0.14 of it from the corner.
        local mask_w = math.max(4, math.floor(s * 0.29 + 0.5))
        self.mask = IconWidget:new{
            file = Theme.icon("mask"), alpha = true,
            width = mask_w, height = math.floor(mask_w * 26 / 24 + 0.5),
        }
    end
    local m = self.mask:getSize()
    self.mask:paintTo(bb, x + math.floor(s * 0.12 + 0.5), y + s - m.h - math.floor(s * 0.14 + 0.5))
end

function PrivateBadge:free()
    if self.mask then self.mask:free() end
end

-- Reading progress in a cover's bottom-right corner: white text on a small black pill.
local function progress_badge(percent)
    return FrameContainer:new{
        background = Theme.black,
        bordersize = 0,
        radius = px(4),
        padding = 0,
        padding_left = px(4),
        padding_right = px(4),
        W.text(tostring(math.floor(percent)) .. "%", Theme.font_status - 1, { bold = true, color = Theme.white }),
    }
end

local function overlay(width, height, base, extras)
    local group = OverlapGroup:new{ dimen = Geom:new{ w = width, h = height }, allow_mirroring = false, base }
    for _i, extra in ipairs(extras or {}) do group[#group + 1] = extra end
    return group
end

-- "更新" label in a folder's top-right corner: white box, 1 px border (54 x 40 px).
local function corner_label(text)
    local line = Theme.hairline()
    return FrameContainer:new{
        bordersize = line,
        background = Theme.white,
        padding = 0,
        margin = 0,
        CenterContainer:new{
            dimen = Geom:new{ w = px(30) - 2 * line, h = px(22.3) - 2 * line },
            W.text(text, Theme.ref(22), { bold = true }),
        },
    }
end

-- Public-account card (closed-source shelf): white card with a thin border, a gray panel
-- whose top edge the account avatar overlaps, and the title in white on the panel (up to
-- four lines). Proportions measured on an 84 x 126 px card of the reference screenshot.
local MP_GRAY = Blitbuffer.Color8(0x69)
local MpCard = Widget:extend{ width = 0, height = 0, title = "", avatar_path = nil }

function MpCard:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function MpCard:layout()
    local w, h = self.width, self.height
    local l = {}
    l.panel_x = math.max(2, math.floor(w * 0.06 + 0.5))
    l.panel_y = math.floor(h * 0.159 + 0.5)
    l.step = math.max(1, math.floor(h * 0.024 + 0.5)) -- the panel's stepped bottom corners
    l.panel_w = w - 2 * l.panel_x
    l.panel_h = h - l.step - l.panel_y
    local side = math.floor(w * 0.345 + 0.5)
    l.avatar = B.coverImage(self.avatar_path, side, side)
    l.avatar_x, l.avatar_y = math.floor(w * 0.179 + 0.5), math.floor(h * 0.04 + 0.5)
    local pad = math.max(2, math.floor(w * 0.048 + 0.5))
    -- 14 px on the 84 px folder minis; at most 25 px on full-size tiles.
    local font_px = math.max(8, math.min(math.floor(w * 0.167 + 0.5), px(Theme.ref(25))))
    local face = Theme.face(Theme.unitsFor(font_px))
    local line_h = math.floor(face.size * 1.3 + 0.5)
    l.text_x = l.panel_x + pad
    l.text_y = l.avatar and math.floor(h * 0.3 + 0.5) or l.panel_y + pad
    local lines = math.max(1, math.min(4, math.floor((l.panel_y + l.panel_h - pad - l.text_y) / line_h)))
    l.text = TextBoxWidget:new{
        text = self.title or "",
        face = face,
        width = l.panel_w - 2 * pad,
        height = lines * line_h,
        height_overflow_show_ellipsis = true,
        bold = true,
        fgcolor = Theme.white,
        bgcolor = MP_GRAY,
    }
    self.parts = l
end

function MpCard:paintTo(bb, x, y)
    if not self.parts then self:layout() end
    local w, h, l = self.width, self.height, self.parts
    bb:paintRect(x, y, w, h, Theme.white)
    bb:paintBorder(x, y, w, h, Theme.hairline(), Theme.black)
    bb:paintRect(x + l.panel_x, y + l.panel_y, l.panel_w, l.panel_h - l.step, MP_GRAY)
    bb:paintRect(x + l.panel_x + l.step, y + l.panel_y + l.panel_h - l.step,
        l.panel_w - 2 * l.step, l.step, MP_GRAY)
    l.text:paintTo(bb, x + l.text_x, y + l.text_y)
    if l.avatar then l.avatar:paintTo(bb, x + l.avatar_x, y + l.avatar_y) end
end

function MpCard:free()
    if self.parts then
        if self.parts.avatar then self.parts.avatar:free() end
        self.parts.text:free()
        self.parts = nil
    end
end

--- opts: { title, avatar_path, width, height }
function B.mpCover(opts)
    return MpCard:new{ title = opts.title, avatar_path = opts.avatar_path, width = opts.width, height = opts.height }
end

--- One bookshelf cell: cover (or placeholder), badges, one-line bold title.
-- opts: { title, cover_path, width, cover_height, private, finished, selected, progress (percent),
--         contain, mp (public account: card with its avatar), callback, hold_callback }
function B.coverTile(opts)
    local w, h = opts.width, opts.cover_height
    local cover = opts.mp and B.mpCover{ title = opts.title, avatar_path = opts.cover_path, width = w, height = h }
        or B.coverImage(opts.cover_path, w, h, opts.contain)
        or B.placeholderCover(opts.title, w, h)
    local extras = {}
    if opts.private then
        local badge = PrivateBadge:new{ size = math.floor(w * 0.22) }
        badge.overlap_offset = { 0, h - badge.size }
        extras[#extras + 1] = badge
    end
    if opts.progress and opts.selected == nil then
        local badge = progress_badge(opts.progress)
        local size = badge:getSize()
        badge.overlap_offset = { w - size.w - px(3), h - size.h - px(3) }
        extras[#extras + 1] = badge
    end
    if opts.selected ~= nil then
        local mark = W.icon(opts.selected and "check-badge" or "check-circle", 26)
        local ms = mark:getSize()
        mark.overlap_offset = { w - ms.w - px(4), h - ms.h - px(4) }
        extras[#extras + 1] = mark
    end
    local title_row = HorizontalGroup:new{ align = "center" }
    local title_w = opts.title_width or (w + px(16))
    if opts.finished then
        title_row[#title_row + 1] = W.icon("check-badge", 13.4)
        title_row[#title_row + 1] = W.hspace(3)
        title_w = title_w - px(16.5)
    end
    title_row[#title_row + 1] = W.text(opts.title, Theme.font_body, { bold = true, max_width = title_w })
    local tile = VerticalGroup:new{
        align = "left",
        overlay(w, h, cover, extras),
        W.vspace(TITLE_GAP),
        title_row,
    }
    return W.tappable(tile, opts.callback, opts.hold_callback)
end

--- Folder cell: framed box with up to four mini covers, optional corner label, title.
-- opts: { title, books, cover_path_for(book) -> path, width, cover_height, label, contain,
--         mp (public accounts: cards with avatars), callback }
function B.folderTile(opts)
    local w, h = opts.width, opts.cover_height
    local stroke = Theme.hairline()
    local pad, gap = px(3.3), px(6.7) -- 6 / 12 px around and between the 84 x 126 px minis
    local mini_w = math.floor((w - 2 * pad - gap) / 2 + 0.5)
    local mini_h = math.floor((h - 2 * pad - gap) / 2 + 0.5)
    local rows = VerticalGroup:new{ align = "left", VerticalSpan:new{ width = pad - stroke } }
    local row
    local count = math.min(4, #(opts.books or {}))
    for index = 1, count do
        local book = opts.books[index]
        if index % 2 == 1 then
            row = HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = pad - stroke } }
            rows[#rows + 1] = row
        end
        local path = opts.cover_path_for and opts.cover_path_for(book) or nil
        row[#row + 1] = opts.mp and B.mpCover{ title = book.title, avatar_path = path, width = mini_w, height = mini_h }
            or B.coverImage(path, mini_w, mini_h, opts.contain)
            or B.placeholderCover(book.title, mini_w, mini_h, 11)
        if index % 2 == 1 then row[#row + 1] = HorizontalSpan:new{ width = gap } end
        if index % 2 == 0 and index < count then rows[#rows + 1] = VerticalSpan:new{ width = gap } end
    end
    local frame = FrameContainer:new{
        bordersize = stroke,
        padding = 0,
        margin = 0,
        background = Theme.white,
        width = w,
        height = h,
        rows,
    }
    local extras = {}
    if opts.label then
        local label = corner_label(opts.label)
        local ls = label:getSize()
        label.overlap_offset = { w - ls.w, 0 }
        extras[#extras + 1] = label
    end
    local tile = VerticalGroup:new{
        align = "left",
        overlay(w, h, frame, extras),
        W.vspace(TITLE_GAP),
        W.text(opts.title, Theme.font_body, { bold = true, max_width = opts.title_width or (w + px(16)) }),
    }
    return W.tappable(tile, opts.callback)
end

-- Horizontal proportion bar (outline + filled part).
local RatioBar = Widget:extend{ width = 0, height = 0, ratio = 0 }

function RatioBar:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function RatioBar:paintTo(bb, x, y)
    bb:paintRect(x, y, self.width, self.height, Theme.light)
    local fill = math.floor(self.width * math.max(0, math.min(1, self.ratio)) + 0.5)
    if fill > 0 then bb:paintRect(x, y, fill, self.height, Theme.black) end
end

--- "推荐 / 一般 / 不行" bars. counts = { { label, count }, ... }. Closed-source 1.0.0: 24 px
-- labels, rows 41 px apart, 8 px bars starting 78 px after the label, a little below the
-- label's middle.
function B.ratingBars(width, counts)
    local total = 0
    for _i, entry in ipairs(counts) do total = total + (tonumber(entry[2]) or 0) end
    local label_w = px(Theme.ref(78))
    local row_h = px(Theme.ref(41))
    local group = VerticalGroup:new{ align = "left" }
    for _i, entry in ipairs(counts) do
        group[#group + 1] = HorizontalGroup:new{
            align = "top",
            LeftContainer:new{
                dimen = Geom:new{ w = label_w, h = row_h },
                W.text(entry[1], Theme.ref(24)),
            },
            VerticalGroup:new{
                VerticalSpan:new{ width = px(Theme.ref(21)) },
                RatioBar:new{
                    width = width - label_w, height = px(Theme.ref(8)),
                    ratio = total > 0 and (tonumber(entry[2]) or 0) / total or 0,
                },
            },
        }
    end
    return group
end

--- Store cover: the image inside a 2 px light frame (the shelf shows covers bare).
-- placeholder_opts: see B.placeholderCover.
function B.framedCover(path, width, height, title, font_size, placeholder_opts)
    local line = px(1)
    local image = B.coverImage(path, width - 2 * line, height - 2 * line)
    if not image then return B.placeholderCover(title, width, height, font_size, placeholder_opts) end
    return FrameContainer:new{ bordersize = line, color = Theme.light, padding = 0, margin = 0, image }
end

--- Recommendation row: framed cover on the left, bold title (2 lines) and the author.
-- opts: { title, author, cover_path, width, cover_width, cover_height, callback }
function B.bookRow(opts)
    local cw, ch = opts.cover_width, opts.cover_height
    local cover = B.framedCover(opts.cover_path, cw, ch, opts.title, 11)
    local text_gap = px(Theme.ref(21))
    local text_w = math.max(px(40), opts.width - cw - text_gap)
    local face = Theme.face(Theme.ref(38)) -- 38 px titles on the closed-source store
    local title = TextBoxWidget:new{ text = opts.title or "", face = face, bold = true, width = text_w }
    -- At most two lines (TextBoxWidget line height = size * (1 + 0.3)); shorter titles keep
    -- their natural height so title and author stay together, centered next to the cover.
    local two_lines = math.ceil(face.size * 1.3 * 2)
    if title:getSize().h > two_lines then
        title:free()
        title = TextBoxWidget:new{
            text = opts.title or "", face = face, bold = true, width = text_w,
            height = two_lines, height_overflow_show_ellipsis = true,
        }
    end
    local texts = VerticalGroup:new{
        align = "left",
        title,
        W.vspace(1.2),
        W.text(opts.author or "", Theme.font_sub + 2, { max_width = text_w }),
    }
    local row = HorizontalGroup:new{
        align = "center",
        cover,
        HorizontalSpan:new{ width = text_gap },
        LeftContainer:new{ dimen = Geom:new{ w = text_w, h = ch }, texts },
    }
    return W.tappable(row, opts.callback)
end

return B
