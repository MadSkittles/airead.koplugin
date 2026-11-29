--[[--
Real-account safety guard for development and automated testing.

Active only when a safety file exists: `<KOReader data dir>/airead-safety.lua`
(or the path in the AIREAD_SAFETY_FILE environment variable). Release installs
never ship this file, so normal users are unaffected.

While active, `Client:request` asks `check()` before any bytes leave the device:
  * a request that mentions a blocked book (raw or `WeRead.e()`-encoded id) is refused;
  * with `readonly = true`, WeRead API traffic must be on the read-only allowlist
    below (unknown endpoints are refused: default deny), other hosts are GET/HEAD only;
  * update hosts are refused so the updater cannot overwrite a development checkout.
A safety file that fails to load blocks all WeRead traffic (fail closed).

Example `airead-safety.lua`:
    return {
        readonly = true,                      -- no progress / reading-time / notes / social writes
        blocked_titles = { "某本书" },       -- ids learned from shelf & search results
        blocked_book_ids = { "123456789" },
        -- Only with the account owner's approval for these books: progress uploads
        -- (/web/book/read without reading time). Blocked books are never allowed.
        allow_progress_book_ids = { "987654321" },
        -- Reading time for these books: web reports, and offline time over e-ink
        -- (/book/batchUploadProgress, time only).
        allow_reading_time_book_ids = { "987654321" },
        -- Claiming weekly reading rewards over the e-ink protocol (reading them is allowed).
        allow_reward_claims = false,
        -- 移出书架 over the e-ink protocol, for these books only.
        allow_shelf_remove_book_ids = { "987654321" },
    }
Requests to a mock endpoint never reach WeRead and are not checked by this guard.
]]

local WeRead = require("airead.lib.protocol")

local SafetyGuard = {}

local API_HOSTS = {
    ["weread.qq.com"] = true,
    ["i.weread.qq.com"] = true,
}
local GATEWAY_PATH = "/api/agent/gateway"

local UPDATE_HOSTS = {
    ["github.com"] = true,
    ["api.github.com"] = true,
    ["codeload.github.com"] = true,
    ["objects.githubusercontent.com"] = true,
    ["release-assets.githubusercontent.com"] = true,
}

-- Official gateway interfaces that only read account data
-- (docs/weread-api-reference.md section 2).
local GATEWAY_READ_APIS = {
    ["/shelf/sync"] = true,
    ["/store/search"] = true,
    ["/book/info"] = true,
    ["/book/chapterinfo"] = true,
    ["/book/getprogress"] = true,
    ["/book/readreviews"] = true,
    ["/book/underlines"] = true,
    ["/book/bestbookmarks"] = true,
    ["/book/bookmarklist"] = true,
    ["/book/recommend"] = true,
    ["/book/similar"] = true,
    ["/user/notebooks"] = true,
    ["/readdata/detail"] = true,
    ["/review/list"] = true,
    ["/review/list/mine"] = true,
    ["/review/single"] = true,
    ["/user"] = true,
    ["/album/info"] = true,
    ["/book/readinfo"] = true,
    ["/discover/interact/type3"] = true,
    ["/_list"] = true, -- gateway API catalogue (metadata only)
    -- NOT here on purpose: /page/submit (uploads a page = write)
}

-- Web paths that only read content or maintain the login session.
-- Entries ending in "/" are prefixes; others must match the path exactly.
-- NOT here on purpose: /web/book/read (progress + reading-time report).
local WEB_READ_PATHS = {
    "/web/book/chapter/e_0",
    "/web/book/chapter/e_1",
    "/web/book/chapter/e_2",
    "/web/book/chapter/e_3",
    "/web/book/chapter/t_0",
    "/web/book/chapter/t_1",
    "/web/book/chapterInfos",
    "/web/book/getProgress",
    "/web/book/bookmarklist", -- my highlights and page bookmarks
    "/web/book/info",
    "/web/mp/articles",
    "/web/mp/content",
    "/web/review/single",
    "/web/reader/",
    "/web/mp/reader/",
    -- Dictionary / encyclopedia lookup, AI 问书 (asks only; /web/ai/markShare stays blocked).
    "/web/dict/query",
    "/web/ai/proxy",
    -- 账户 page: the coin balance (the web client posts {pf}; it only reads) and the 会员卡
    -- summary. Every other /web/pay/* path (buying) stays blocked.
    "/web/pay/balance",
    "/web/pay/memberCardSummary",
    -- Bookstore (public, no login needed).
    "/web/categories",
    "/web/categoryinfo",
    "/web/bookListInCategory/",
    -- QR login (landing page for initial cookies), cookie renewal and account identity.
    "/r/weread-skills",
    "/web/confirm",
    "/web/login/renewal",
    "/api/auth/getLoginUid",
    "/api/auth/getLoginInfo",
    "/api/userInfo",
    "/api/skills/apikeyGet",
    -- 墨水屏客户端授权 (e-ink app protocol, i.weread.qq.com): the QR ticket and the login /
    -- token renewal. /weekly/exchange is checked separately (reading vs claiming).
    "/wxticket",
    "/login",
}

-- E-ink app protocol (i.weread.qq.com) paths that only read; GET only.
local EINK_HOST = "i.weread.qq.com"
local EINK_GET_PATHS = {
    ["/config"] = true,        -- account settings (微信文章: accountsets.mpBookGranted; token=1: upload key)
    ["/feature"] = true,       -- feature flags (the reading-time signature's guest token)
    ["/mp/list"] = true,       -- 文章收藏 / 微信浮窗文章 / 订阅的公众号 (listType 0 / 1 / 2)
    ["/mp/chapters"] = true,   -- one 公众号's articles
    ["/review/single"] = true, -- one article: mpInfo.doc_url
}

local config -- nil = not loaded yet, false = inactive, table = active
local logger_ok, logger = pcall(require, "airead.lib.logger")
if not logger_ok then logger = nil end

local function log(level, ...)
    if logger and logger[level] then logger[level](...) end
end

local function escape_pattern(text)
    return (text:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

-- Whole-token match for raw ids so "123" never matches inside "91234".
local function mentions_token(haystack, token)
    return haystack:find("%f[%w_]" .. escape_pattern(token) .. "%f[^%w_]") ~= nil
end

local function encode_id(id)
    if type(WeRead.e) ~= "function" then return nil end
    local ok, encoded = pcall(WeRead.e, id)
    return ok and encoded or nil
end

local function normalize(raw)
    local cfg = {
        readonly = raw.readonly ~= false,
        blocked_titles = {},
        ids = {},       -- raw id -> true
        encoded = {},   -- encoded id -> raw id
        block_all = raw.block_all == true,
    }
    for _i, title in ipairs(type(raw.blocked_titles) == "table" and raw.blocked_titles or {}) do
        if type(title) == "string" and title ~= "" then
            table.insert(cfg.blocked_titles, title)
        end
    end
    for _i, id in ipairs(type(raw.blocked_book_ids) == "table" and raw.blocked_book_ids or {}) do
        SafetyGuard._add_id(cfg, id)
    end
    -- encoded id -> raw id of books whose progress (or reading time) the owner approved writing
    local function approved(list)
        local result = {}
        for _i, id in ipairs(type(list) == "table" and list or {}) do
            id = id ~= nil and tostring(id) or ""
            local encoded = id ~= "" and encode_id(id)
            if encoded then result[encoded] = id end
        end
        return result
    end
    cfg.progress_books = approved(raw.allow_progress_book_ids)
    cfg.reading_time_books = approved(raw.allow_reading_time_book_ids)
    cfg.write_books = approved(raw.allow_write_book_ids)
    cfg.reviews = {} -- thought ids approved at runtime (see approve_review)
    -- Claiming weekly reading rewards (each claim changes the account) needs the owner's approval.
    cfg.reward_claims = raw.allow_reward_claims == true
    -- 移出书架 (e-ink /shelf/delete) for these books only (raw ids).
    cfg.shelf_removals = {}
    for _i, id in ipairs(type(raw.allow_shelf_remove_book_ids) == "table" and raw.allow_shelf_remove_book_ids or {}) do
        if id ~= nil and tostring(id) ~= "" then cfg.shelf_removals[tostring(id)] = true end
    end
    return cfg
end

-- An approved 移出书架: POST /shelf/delete whose body names only books (no albums or groups),
-- at least one, all approved. Returns the ids, or nil.
local function approved_shelf_removal(cfg, method, path, body)
    if method ~= "POST" or path ~= "/shelf/delete" or type(body) ~= "string" then return nil end
    if body:find('"albumIds"', 1, true) or body:find('"archiveIds"', 1, true) then return nil end
    local list = body:match('"bookIds"%s*:%s*%[(.-)%]')
    if not list then return nil end
    local ids = {}
    for id in list:gmatch('"?([%w_]+)"?') do
        if not cfg.shelf_removals[id] then return nil end
        ids[#ids + 1] = id
    end
    return #ids > 0 and table.concat(ids, ",") or nil
end

-- Offline reading time over e-ink (POST /book/batchUploadProgress): every book of the batch
-- approved for reading time, at least one, and no chapter position (time only). Returns the ids.
local function approved_reading_time_upload(cfg, method, path, body)
    if method ~= "POST" or path ~= "/book/batchUploadProgress" or type(body) ~= "string" then return nil end
    if body:find('"chapterUid"', 1, true) or body:find('"chapterOffset"', 1, true) then return nil end
    local approved = {}
    for _encoded, id in pairs(cfg.reading_time_books) do approved[id] = true end
    local ids = {}
    for id in body:gmatch('"bookId"%s*:%s*"([^"]*)"') do
        if not approved[id] then return nil end
        ids[#ids + 1] = id
    end
    return #ids > 0 and table.concat(ids, ",") or nil
end

-- /weekly/exchange (e-ink protocol): "isExchangeAward":0 only reads the rewards; anything else
-- claims one and needs allow_reward_claims. Returns "read", "claim" or nil (not this request).
local function reward_request(cfg, method, path, body)
    if method ~= "POST" or path ~= "/weekly/exchange" then return nil end
    if type(body) == "string" and body:match('"isExchangeAward"%s*:%s*(%-?%d+)') == "0" then return "read" end
    return cfg.reward_claims and "claim" or nil
end

-- Note and interaction writes that an approval in allow_write_book_ids can open. 读完
-- (/web/book/markStatus) is not among them: it can show up in friends' feeds.
local BOOK_WRITE_PATHS = {
    ["/web/book/addBookmark"] = true,
    ["/web/book/removeBookmark"] = true,
    ["/web/review/add"] = true,
    ["/web/review/edit"] = true,
    ["/mp/shelf/addToShelf"] = true,
}
local REVIEW_WRITE_PATHS = {
    ["/web/review/like"] = true,
    ["/web/review/comment"] = true,
    ["/web/review/delete"] = true,
}

-- The approved book a note/interaction write is for, or nil. Book writes must name the
-- book (as a whole id, or as the "<bookId>_" prefix of a highlight id); likes, comments and
-- deletions must be about a thought approved at runtime.
local function approved_book_write(cfg, method, path, body)
    if method ~= "POST" or type(body) ~= "string" or next(cfg.write_books) == nil then return nil end
    if BOOK_WRITE_PATHS[path] then
        for _encoded, id in pairs(cfg.write_books) do
            if mentions_token(body, id) or body:find('"' .. id .. "_", 1, true) then return id end
        end
    elseif REVIEW_WRITE_PATHS[path] then
        local review = body:match('"reviewId"%s*:%s*"([^"]*)"')
        if review and cfg.reviews[review] then return "review " .. review end
    end
    return nil
end

-- The approved book a /web/book/read body reports for, or nil: its "b" must be a book
-- approved for progress, and reading time ("rt" other than 0) needs the book approved for
-- reading time as well.
local function approved_progress_write(cfg, method, path, body)
    if method ~= "POST" or path ~= "/web/book/read" or type(body) ~= "string" then return nil end
    local encoded = body:match('"b"%s*:%s*"([^"]*)"')
    local id = encoded and (cfg.progress_books[encoded] or cfg.reading_time_books[encoded])
    if not id then return nil end
    local rt = body:match('"rt"%s*:%s*(%-?[%d%.]+)')
    if rt and tonumber(rt) ~= 0 and not cfg.reading_time_books[encoded] then return nil end
    return id
end

function SafetyGuard._add_id(cfg, id)
    id = id ~= nil and tostring(id) or ""
    if id == "" or cfg.ids[id] then return false end
    cfg.ids[id] = true
    local encoded = encode_id(id)
    if encoded then cfg.encoded[encoded] = id end
    return true
end

local function default_path()
    local env_path = os.getenv("AIREAD_SAFETY_FILE") or os.getenv("WEREAD_SAFETY_FILE")
    if env_path and env_path ~= "" then return env_path end
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or type(DataStorage) ~= "table" or not DataStorage.getDataDir then return nil end
    local ok_dir, dir = pcall(DataStorage.getDataDir, DataStorage)
    if not ok_dir or type(dir) ~= "string" then return nil end
    -- The earlier name keeps an existing development profile protected after the rename.
    local path = dir .. "/airead-safety.lua"
    local legacy = dir .. "/weread-safety.lua"
    local file = io.open(path, "rb")
    if file then file:close() return path end
    file = io.open(legacy, "rb")
    if file then file:close() return legacy end
    return path
end

--- Load (or reload) the safety file. Returns the active config or false.
function SafetyGuard.load(path)
    path = path or default_path()
    local file = path and io.open(path, "rb")
    if not file then
        config = false
        return config
    end
    file:close()
    local ok, raw = pcall(dofile, path)
    if ok and type(raw) == "table" then
        config = normalize(raw)
    else
        config = normalize({ block_all = true })
        log("err", "SAFETY GUARD: cannot load", path, "- blocking all WeRead traffic:", tostring(raw))
    end
    local id_count = 0
    for _id in pairs(config.ids) do id_count = id_count + 1 end
    log("warn", "SAFETY GUARD active:", "readonly=", tostring(config.readonly),
        "blocked_ids=", id_count, "blocked_titles=", #config.blocked_titles)
    return config
end

--- Inject a config table directly (tests). Pass nil to deactivate.
function SafetyGuard.configure(raw)
    config = raw and normalize(raw) or false
    return config
end

local function current()
    if config == nil then SafetyGuard.load() end
    return config or nil
end

--- Allow likes, comments and deletion of one thought for this session: a test calls it for
-- the thoughts it wrote on a book in allow_write_book_ids. false when no book is approved.
function SafetyGuard.approve_review(review_id)
    local cfg = current()
    if not cfg or next(cfg.write_books or {}) == nil or review_id == nil or tostring(review_id) == "" then
        return false
    end
    cfg.reviews[tostring(review_id)] = true
    log("warn", "SAFETY GUARD: thought approved for this session:", tostring(review_id))
    return true
end

function SafetyGuard.is_active()
    return current() ~= nil
end

--- Sorted list of blocked raw book ids (configured + learned), for diagnostics.
function SafetyGuard.blocked_ids()
    local cfg = current()
    local ids = {}
    for id in pairs(cfg and cfg.ids or {}) do table.insert(ids, id) end
    table.sort(ids)
    return ids
end

function SafetyGuard.is_book_blocked(book_id)
    local cfg = current()
    return cfg ~= nil and book_id ~= nil and cfg.ids[tostring(book_id)] == true
end

--- Learn blocked ids from book lists (shelf, search) by title match.
function SafetyGuard.observe_books(books)
    local cfg = current()
    if not cfg or #cfg.blocked_titles == 0 or type(books) ~= "table" then return 0 end
    local learned = 0
    for _i, entry in ipairs(books) do
        local book = type(entry) == "table" and (type(entry.bookInfo) == "table" and entry.bookInfo
            or type(entry.book) == "table" and entry.book or entry) or nil
        local title = book and (book.title or entry.title)
        local id = book and (book.bookId or entry.bookId)
        if type(title) == "string" and id ~= nil then
            for _j, blocked in ipairs(cfg.blocked_titles) do
                if title:find(blocked, 1, true) and SafetyGuard._add_id(cfg, id) then
                    learned = learned + 1
                    log("warn", "SAFETY GUARD: blocking book", tostring(id), "matched title", blocked)
                end
            end
        end
    end
    return learned
end

local function split_url(url)
    local host, path = tostring(url or ""):match("^[Hh][Tt][Tt][Pp][Ss]?://([^/:?#]+)[^/?#]*([^?#]*)")
    if not host then return nil, nil end
    host = host:lower()
    if path == "" then path = "/" end
    return host, path
end

local function web_path_allowed(path)
    for _i, allowed in ipairs(WEB_READ_PATHS) do
        if allowed:sub(-1) == "/" then
            if path:sub(1, #allowed) == allowed then return true end
        elseif path == allowed then
            return true
        end
    end
    return false
end

local function gateway_api_name(body)
    if type(body) ~= "string" then return nil end
    local name = body:match('"api_name"%s*:%s*"([^"]*)"')
    return name and name:gsub("\\/", "/") or nil
end

--- Return nil if the request may be sent, or a refusal message.
function SafetyGuard.check(method, url, body)
    local cfg = current()
    if not cfg then return nil end
    method = tostring(method or (body and "POST" or "GET")):upper()
    local host, path = split_url(url)
    if not host then return "SAFETY GUARD: refused unparsable URL" end
    local where = method .. " " .. host .. path

    local refusal
    local is_weread = host == "weread.qq.com" or host:sub(-#".weread.qq.com") == ".weread.qq.com"
    if cfg.block_all and is_weread then
        refusal = "safety file failed to load"
    elseif UPDATE_HOSTS[host] then
        refusal = "plugin update host"
    else
        local text = tostring(url) .. "\n" .. (type(body) == "string" and body or "")
        for encoded, id in pairs(cfg.encoded) do
            if text:find(encoded, 1, true) then refusal = "blocked book " .. id break end
        end
        if not refusal then
            for id in pairs(cfg.ids) do
                if mentions_token(text, id) then refusal = "blocked book " .. id break end
            end
        end
    end

    if not refusal and cfg.readonly then
        if API_HOSTS[host] then
            if path == GATEWAY_PATH then
                local api = gateway_api_name(body)
                if not (api and GATEWAY_READ_APIS[api]) then
                    refusal = "gateway API not on read-only allowlist: " .. tostring(api)
                end
            elseif reward_request(cfg, method, path, body) then
                log("warn", "SAFETY GUARD: allowed weekly reward", reward_request(cfg, method, path, body))
            elseif approved_shelf_removal(cfg, method, path, body) then
                log("warn", "SAFETY GUARD: approved shelf removal", approved_shelf_removal(cfg, method, path, body))
            elseif host == EINK_HOST and EINK_GET_PATHS[path] and method == "GET" then -- luacheck: ignore 542
                -- e-ink read
            elseif host == EINK_HOST and approved_reading_time_upload(cfg, method, path, body) then
                log("warn", "SAFETY GUARD: approved offline reading time for",
                    approved_reading_time_upload(cfg, method, path, body))
            elseif not web_path_allowed(path) then
                local approved = approved_progress_write(cfg, method, path, body)
                local write = not approved and approved_book_write(cfg, method, path, body)
                if approved then
                    log("warn", "SAFETY GUARD: approved progress upload for book", approved)
                elseif write then
                    log("warn", "SAFETY GUARD: approved write", path, "for", write)
                else
                    refusal = "endpoint not on read-only allowlist"
                end
            end
        elseif method ~= "GET" and method ~= "HEAD" then
            refusal = "non-GET request in read-only mode"
        end
    end

    if refusal then
        local message = "SAFETY GUARD blocked " .. where .. " (" .. refusal .. ")"
        log("warn", message)
        return message
    end
    return nil
end

return SafetyGuard
