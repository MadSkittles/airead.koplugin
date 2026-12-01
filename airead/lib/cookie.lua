local Cookie = {}

function Cookie.to_header(cookies)
    local parts = {}
    for key, value in pairs(cookies or {}) do
        table.insert(parts, key .. "=" .. value)
    end
    table.sort(parts)
    return table.concat(parts, "; ")
end

function Cookie.merge(cookies, updates)
    local merged = {}
    for key, value in pairs(cookies or {}) do
        merged[key] = value
    end
    for key, value in pairs(updates or {}) do
        merged[key] = value
    end
    return merged
end

-- Non-WeRead cookies kept with the login.
local ALLOWED = { ptcz = true, RK = true, pgv_pvid = true }
-- The web login itself: an answer never deletes it (only logging out does), so an unrelated
-- reply with an empty value or an expiry in the past cannot log the plugin out (as 觅阅 does).
local LOGIN = { wr_skey = true, wr_vid = true, wr_rt = true }

local function trim(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end

--- One Set-Cookie header as single cookies ("name=value; attr=..."). Several headers arrive
--- joined with ", "; a comma inside "Expires=Thu, 01 Jan ..." is not followed by "name=".
local function split(text)
    local out, start = {}, 1
    for index in text:gmatch("(),") do
        if text:find("^%s*[^=;,%s]+=", index + 1) then
            out[#out + 1] = text:sub(start, index - 1)
            start = index + 1
        end
    end
    out[#out + 1] = text:sub(start)
    return out
end

--- An empty value, Max-Age <= 0 or an expiry before 2000 (servers delete with 1970).
local function is_deletion(value, attributes)
    if value == "" then return true end
    local max_age = attributes:match("max%-age%s*=%s*(%-?%d+)")
    if max_age and tonumber(max_age) <= 0 then return true end
    local year = attributes:match("expires%s*=[^;]-(%d%d%d%d)")
    return year ~= nil and tonumber(year) < 2000
end

function Cookie.merge_set_cookie(cookies, set_cookie)
    if not set_cookie or set_cookie == "" then
        return cookies
    end
    cookies = cookies or {}
    if type(set_cookie) == "table" then
        for _, value in pairs(set_cookie) do
            Cookie.merge_set_cookie(cookies, value)
        end
        return cookies
    end
    for line in tostring(set_cookie):gmatch("[^\r\n]+") do
        for _i, cookie in ipairs(split(line)) do
            local name, value = cookie:match("^%s*([%w_]+)=([^;]*)")
            if name and (name:match("^wr_") or ALLOWED[name]) then
                value = trim(value)
                if is_deletion(value, (cookie:match("^[^;]*;(.*)$") or ""):lower()) then
                    if not LOGIN[name] then cookies[name] = nil end
                else
                    cookies[name] = value
                end
            end
        end
    end
    return cookies
end

function Cookie.has_login_cookie(cookies)
    -- Modern WeRead uses wr_gid instead of wr_skey; fall back to wr_gid as the login credential.
    if cookies and type(cookies.wr_skey) == "string" and #cookies.wr_skey >= 8 then
        return true
    end
    return cookies and type(cookies.wr_gid) == "string" and #cookies.wr_gid >= 5
end

return Cookie
