--[[--
What is waiting to be sent belongs to the account that made it ("data_owner_vid" in settings):
queued writes (划线、想法、书签、点赞、评论、读完) and, per book, the unsent reading position and
the progress-sync baselines (what this account's cloud last agreed with). Logging in again with
the same account keeps all of it; logging in with another account drops it, so nothing of one
account is ever sent with another account's login. Senders check matches() as well.

Offline reading time and the cloud-notes cache live in the per-account library database
(airead.lib.library_db) and need nothing here.
]]

local logger = require("airead.lib.logger")

local AccountData = {}

-- Book fields that describe the previous account's cloud or its login session.
local ACCOUNT_FIELDS = {
    "pending_upload_position", "pending_upload_reason", "pending_upload_failures",
    "agreed_position", "last_uploaded_position", "last_remote_position",
    "verified_at", "verified_source", "local_changed_at", "last_pull_at", "last_upload_at",
    "last_sync_error", "read_session_entered_at", "read_session_id", "read_context_updated_at",
    "psvts", "psvts_at", "pclts", "token",
}

--- The account logged in: its id from the login, else from the web login cookie.
local function current_vid(settings)
    local account = settings:get("account", {})
    local vid = type(account) == "table" and account.user_vid or nil
    if vid == nil or tostring(vid) == "" then
        local cookies = settings:get("cookies", {})
        vid = type(cookies) == "table" and cookies.wr_vid or nil
    end
    vid = vid ~= nil and tostring(vid) or ""
    return vid ~= "" and vid or nil
end

function AccountData.owner(settings)
    local owner = settings:get("data_owner_vid", nil)
    return owner ~= nil and owner ~= "" and tostring(owner) or nil
end

--- Whether what is waiting may be sent with the login in use: not when it is known to belong
--- to another account. (Unknown on either side, as on installs from before owners were kept:
--- as before.)
function AccountData.matches(settings)
    local current, owner = current_vid(settings), AccountData.owner(settings)
    return not (current and owner and current ~= owner)
end

--- Installs from before owners were kept: the account logged in at start owns what waits.
function AccountData.adopt(settings)
    if AccountData.owner(settings) then return end
    local current = current_vid(settings)
    if current then
        settings:set("data_owner_vid", current)
        settings:flush()
    end
end

--- Drop what waits for the previous account: its queued writes and its per-book sync state.
--- opts.store: the annotation store holding the write queues (airead.lib.annotation_store).
function AccountData.drop(settings, opts)
    opts = opts or {}
    local store = opts.store or require("airead.lib.annotation_store"):new(settings)
    local book_ids = {}
    for book_id in pairs(settings:get("pending_write_books", {}) or {}) do book_ids[tostring(book_id)] = true end
    local books = settings:get("books", {}) or {}
    for book_id in pairs(books) do book_ids[tostring(book_id)] = true end
    for book_id in pairs(book_ids) do
        local ok, err = pcall(store.clearKinds, store, book_id, { "write" })
        if not ok then logger.warn("account change: queued writes not cleared:", book_id, tostring(err)) end
    end
    settings:set("pending_write_books", {})
    for _id, book in pairs(books) do
        if type(book) == "table" then
            for _i, key in ipairs(ACCOUNT_FIELDS) do book[key] = nil end
        end
    end
    settings:set("books", books)
end

--- After a login with vid: "new" (nobody owned the data), "same" (kept), "switched" (the
--- previous account's data dropped) or "unknown" (no account id: nothing changes).
function AccountData.claim(settings, vid, opts)
    vid = vid ~= nil and tostring(vid) or ""
    if vid == "" then return "unknown" end
    local owner = AccountData.owner(settings)
    if owner == vid then return "same" end
    local outcome = "new"
    if owner then
        AccountData.drop(settings, opts)
        outcome = "switched"
        logger.info("account changed: the previous account's unsent data was dropped")
    end
    settings:set("data_owner_vid", vid)
    settings:flush()
    return outcome
end

return AccountData
