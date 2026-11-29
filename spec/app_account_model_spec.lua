-- 账户 page numbers (read-only): 书币 balance, 会员卡 days and expiry, this week's reading.
-- Response shapes verified on the real service (scripts/verify_account_info.py, 2026-11-28).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Account = require("airead.lib.app.account_model")

-- POST /web/pay/balance {pf = "android_html"}: the coins shared with the Android app.
expect(Account.balance_text({ balance = 18.6, giftBalance = 18.6, peerBalance = 0 }) == "18.60", "balance")
expect(Account.balance_text({ balance = 0 }) == "0.00", "zero balance")
expect(Account.balance_text({ errCode = -2012 }) == nil and Account.balance_text(nil) == nil, "no balance")

-- GET /web/pay/memberCardSummary?pf=ios: expiredTime is the last second of the last day.
local now = 1795800000
local card = Account.member_card({ expiredTime = 1797609599, remainTime = 1809599, expired = 0, isPaying = 1,
    permanent = 0 }, now)
expect(card.active and card.days == 20, "days left: " .. tostring(card.days))
expect(card.expires_at == 1797609599, "expiry time")
expect(Account.member_card({ expiredTime = now + 3600, remainTime = 3600, expired = 0 }, now).days == 0,
    "last day: 0 full days left")
local gone = Account.member_card({ expiredTime = now - 10, remainTime = 0, expired = 1 }, now)
expect(not gone.active and gone.expired, "expired card")
expect(Account.member_card({ permanent = 1, expired = 0 }, now).permanent, "permanent card")
expect(Account.member_card({ errCode = -2012 }, now) == nil and Account.member_card(nil, now) == nil, "no card")

-- Gateway /readdata/detail (mode weekly).
local week = Account.weekly({ totalReadTime = 13076, readDays = 5, readTimes = { ["1795363200"] = 4261 } })
expect(week.minutes == 217 and week.days == 5, "weekly minutes and days")
expect(Account.weekly(nil) == nil, "no weekly data")
print(("app_account_model_spec: %d checks"):format(checks))
