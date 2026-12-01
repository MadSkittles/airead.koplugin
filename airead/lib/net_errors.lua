--[[--
Whether a failed request could have reached WeRead. Errors raised before anything was sent (no
connection, the name not resolved, our own refusal during a rate-limit cooldown or by the
safety guard) certainly left nothing there; others (a timeout, a closed connection) may have
been answered by a server whose answer got lost, so a write is checked before it is sent again.
]]

local NetErrors = {}

-- "write not sent": a write our own check held back before sending (airead.ui.note_sync).
local NEVER_LEFT = { "refused", "not known", "unreachable", "no route", "name resolution", "host not found",
    "rate limited", "safety guard", "write not sent" }

function NetErrors.never_left(err)
    local text = tostring(err or ""):lower()
    for _i, pattern in ipairs(NEVER_LEFT) do
        if text:find(pattern, 1, true) then return true end
    end
    return false
end

-- A child process (a background worker) found the web session expired: the renewal writes the
-- settings file, which belongs to KOReader's own process, so it is left to that process.
NetErrors.RENEWAL_NEEDED = "web session expired; the renewal is left to KOReader's own process"

function NetErrors.renewal_needed(err)
    return err ~= nil and tostring(err):find(NetErrors.RENEWAL_NEEDED, 1, true) ~= nil
end

return NetErrors
