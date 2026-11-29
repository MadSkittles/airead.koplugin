-- 每周阅读奖励 (e-ink protocol /weekly/exchange): tiers, rows for the page, and claim bodies.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Rewards = require("airead.lib.app.rewards_model")

-- Reading never claims: isExchangeAward 0; a claim names the tier and the choice.
local query = Rewards.query_body()
expect(query.isExchangeAward == 0 and query.awardLevelId == 0 and query.awardChoiceType == 0 and query.pf ~= nil,
    "query body")
local claim = Rewards.claim_body(3, 2)
expect(claim.isExchangeAward == 1 and claim.awardLevelId == 3 and claim.awardChoiceType == 2 and claim.pf == query.pf,
    "claim body")

local function choice(kind, quantity, enabled)
    return { choiceType = kind, awardNum = quantity, canChoice = enabled == false and 0 or 1 }
end
local response = {
    readingTime = 10440, readingDay = 4,
    readtimeAwards = {
        { awardLevelId = 1, awardStatus = 2, awardChooseType = 1, awardLevelDesc = "读 5 分钟",
            awardChoicesDesc = "可得 1 天无限卡或 1 书币", awardStatusDesc = "已领取", awardChoices = { choice(1, 1), choice(2, 1) } },
        { awardLevelId = 3, awardStatus = 1, awardLevelDesc = "读 1 小时", awardChoicesDesc = "可得 1 天无限卡或 2 书币",
            awardChoices = { choice(1, 1), choice(2, 2) } },
        { awardLevelId = 4, awardStatus = 0, awardLevelDesc = "读 3 小时", awardChoicesDesc = "可得 2 天无限卡或 2 书币",
            awardStatusDesc = "差6分钟", awardChoices = { choice(1, 2), choice(2, 2) } },
    },
    readdayAwards = {
        { awardLevelId = 6, awardStatus = 1, awardLevelDesc = "读 2 天", awardChoicesDesc = "可得 2 天无限卡",
            awardChoices = { choice(1, 2, false) } },
        { awardLevelId = 8, awardStatus = 0, awardLevelDesc = "读 7 天", awardChoicesDesc = "可得 2 天无限卡",
            awardStatusDesc = "差3天", awardChoices = { choice(1, 2) } },
    },
}
local model = Rewards.parse(response)
expect(model and #model.tiers == 5 and model.minutes == 174 and model.days == 4, "parsed tiers and totals")
local rows = Rewards.rows(model)
expect(rows[1].state == "claimed" and rows[1].title == "读 5 分钟" and rows[1].detail == "可得 1 天无限卡或 1 书币",
    "claimed row")
expect(rows[2].state == "claimable" and #rows[2].choices == 2 and rows[2].choices[2].kind == 2
    and rows[2].choices[2].quantity == 2, "claimable row with its choices")
expect(rows[3].state == "pending" and rows[3].status == "差6分钟", "pending row shows how much is missing")
expect(rows[4].state == "unavailable" and #rows[4].choices == 0, "claimable without enabled choices")
expect(rows[5].state == "pending" and rows[5].status == "差3天", "reading-days tier")
expect(Rewards.claimable_count(model) == 1, "one tier can be claimed")
expect(Rewards.parse({ readingTime = 1 }) == nil and Rewards.parse(nil) == nil, "no reward lists: no model")

-- The real response also carries the rules (a list of sentences) for the 规则 button.
local with_rules = Rewards.parse({ readtimeAwards = {}, rewardRules = { "1. 第一条。", "", 7, "2. 第二条。" } })
expect(#with_rules.rules == 2 and with_rules.rules[2] == "2. 第二条。", "rules: non-empty strings only")
expect(#Rewards.parse({ readtimeAwards = {} }).rules == 0, "no rules")

-- After a claim the tier must read back as claimed with the chosen kind.
local after = Rewards.parse({ readtimeAwards = { { awardLevelId = 3, awardStatus = 2, awardChooseType = 2,
    awardLevelDesc = "读 1 小时", awardChoices = {} } } })
expect(Rewards.claim_state(after, 3, 2) == "received", "claim confirmed")
expect(Rewards.claim_state(after, 3, 1) == "unconfirmed" and Rewards.claim_state(model, 3, 2) == "unconfirmed",
    "other choice or still claimable: not confirmed")
expect(Rewards.claim_state(nil, 3, 2) == "unconfirmed", "no read-back: not confirmed")
print(("app_rewards_model_spec: %d checks"):format(checks))
