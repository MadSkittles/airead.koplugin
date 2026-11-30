--[[--
One cooldown for every WeRead request when the service says we are going too fast: HTTP 429,
or errcode -10102 / -2014 in an answer (as 觅阅 does). It lasts the Retry-After the service
gives, else 5 minutes, kept between 30 seconds and 30 minutes, and lives in a small file next to
the plugin's data so subprocess workers (forked) see it too. airead.lib.client refuses WeRead
requests meanwhile with RateLimit.ERROR. -2041 is not a cooldown: it asks for a verification.
]]

local RateLimit = {
    ERROR = "WeRead asked to slow down (rate limited)",
    now = os.time,
}

local DEFAULT_SECONDS, MIN_SECONDS, MAX_SECONDS = 300, 30, 1800
-- The file is read again at most this often (requests can come in quick succession).
local REREAD_SECONDS = 2
local RATE_CODES = { [-10102] = true, [-2014] = true }

local path, known_until, known_at

--- Where the cooldown is kept (the plugin's data folder); nil keeps it in this process only.
function RateLimit.configure(data_dir)
    path = data_dir and (data_dir .. "/weread-rate-limit") or nil
    known_until, known_at = nil, nil
end

--- The service said to slow down: start (or extend) the cooldown. Returns when it ends.
function RateLimit.hit(retry_after, now)
    now = now or RateLimit.now()
    local seconds = math.max(MIN_SECONDS, math.min(MAX_SECONDS, tonumber(retry_after) or DEFAULT_SECONDS))
    local ends = now + seconds
    known_until, known_at = ends, now
    if path then
        local file = io.open(path, "w")
        if file then
            file:write(tostring(ends))
            file:close()
        end
    end
    return ends
end

--- When the cooldown ends (0 or a past time when there is none).
function RateLimit.until_time(now)
    now = now or RateLimit.now()
    if known_at and now - known_at < REREAD_SECONDS then return known_until or 0 end
    local value = 0
    if path then
        local file = io.open(path, "r")
        if file then
            value = tonumber(file:read("*l")) or 0
            file:close()
        end
    end
    -- What this process learned last stays if the file is older (or missing).
    if not path and known_until then value = known_until end
    known_until, known_at = value, now
    return value
end

function RateLimit.active(now)
    now = now or RateLimit.now()
    return RateLimit.until_time(now) > now
end

--- Whether an errcode means "too fast".
function RateLimit.code(errcode)
    return RATE_CODES[tonumber(errcode)] == true
end

--- Whether an error is the client's refusal during a cooldown.
function RateLimit.is_error(err)
    return tostring(err or ""):find(RateLimit.ERROR, 1, true) ~= nil
end

return RateLimit
