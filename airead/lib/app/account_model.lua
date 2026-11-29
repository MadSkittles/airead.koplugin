--[[--
Pure model of the App's 账户 page (read-only): the 书币 balance, the 会员卡 and this week's
reading. Inputs are the responses of POST /web/pay/balance {pf}, GET /web/pay/memberCardSummary
and the gateway /readdata/detail (mode weekly); shapes verified with
scripts/verify_account_info.py. Nothing here buys or claims anything.
]]

local AccountModel = {}

local DAY = 86400

local function ok_response(response)
    return type(response) == "table" and response.errCode == nil and response.errcode == nil
end

--- Balance as shown on the card ("18.60"), or nil when the response has none.
function AccountModel.balance_text(response)
    local value = ok_response(response) and tonumber(response.balance) or nil
    return value and string.format("%.2f", value) or nil
end

--- { active, days, expires_at } for a running card (days = whole days left; expires_at is the
-- card's last second), { permanent = true }, { expired = true }, or nil without data.
function AccountModel.member_card(summary, now)
    if not ok_response(summary) then return nil end
    if tonumber(summary.permanent) == 1 then return { active = true, permanent = true } end
    local expires_at = tonumber(summary.expiredTime)
    now = now or os.time()
    if tonumber(summary.expired) == 1 or not expires_at or expires_at <= now then
        return { active = false, expired = true }
    end
    return { active = true, days = math.floor((expires_at - now) / DAY), expires_at = expires_at }
end

--- { minutes, days } read this week, or nil.
function AccountModel.weekly(detail)
    if type(detail) ~= "table" or tonumber(detail.totalReadTime) == nil then return nil end
    return {
        minutes = math.floor(tonumber(detail.totalReadTime) / 60),
        days = tonumber(detail.readDays) or 0,
    }
end

return AccountModel
