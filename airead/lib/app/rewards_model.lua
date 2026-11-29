--[[--
每周阅读奖励 (weekly reading rewards) over the e-ink protocol: POST /weekly/exchange reads the
week's tiers with isExchangeAward 0 and claims one with isExchangeAward 1 (the tier and the
chosen kind: 1 体验卡 days, 2 书币). Request and response shapes follow 觅阅 MiuRead
(miuread/weekly_rewards.lua, AGPL-3.0) and were checked on the real service with
scripts/verify_eink_protocol.py. Pure: no network, no UI texts.
]]

local RewardsModel = {}

RewardsModel.PLATFORM = "weread_wx-2001-iap-2001-iphone"
local LISTS = { "readtimeAwards", "readdayAwards", "readgoalAwards" }
local CLAIMABLE, CLAIMED = 1, 2

local function integer(value)
    local number = tonumber(value)
    if number and number >= 0 and number < math.huge and number % 1 == 0 then return number end
    return nil
end

local function text(value)
    return type(value) == "string" and value or ""
end

function RewardsModel.query_body()
    return { awardLevelId = 0, awardChoiceType = 0, isExchangeAward = 0, pf = RewardsModel.PLATFORM }
end

function RewardsModel.claim_body(tier_id, kind)
    return { awardLevelId = tier_id, awardChoiceType = kind, isExchangeAward = 1, pf = RewardsModel.PLATFORM }
end

--- { minutes, days, rules, tiers = { { id, status, chosen, title, detail, status_text, choices } } },
-- or nil when the response holds no reward lists.
function RewardsModel.parse(response)
    if type(response) ~= "table" then return nil end
    local model = { tiers = {}, rules = {} }
    -- 规则: the service's own rule sentences (verified: rewardRules is a list of strings).
    for _i, line in ipairs(type(response.rewardRules) == "table" and response.rewardRules or {}) do
        if type(line) == "string" and line ~= "" then model.rules[#model.rules + 1] = line end
    end
    local seconds = integer(response.readingTime)
    model.minutes = seconds and math.floor(seconds / 60) or nil
    model.days = integer(response.readingDay)
    local found = false
    for _i, key in ipairs(LISTS) do
        local list = response[key]
        if type(list) == "table" then
            found = true
            for _j, row in ipairs(list) do
                local id, status = integer(row.awardLevelId), integer(row.awardStatus)
                if id and id > 0 and status and status <= CLAIMED then
                    local tier = {
                        id = id, status = status, chosen = integer(row.awardChooseType),
                        title = text(row.awardLevelDesc), detail = text(row.awardChoicesDesc),
                        status_text = text(row.awardStatusDesc), choices = {},
                    }
                    for _k, item in ipairs(type(row.awardChoices) == "table" and row.awardChoices or {}) do
                        local kind, quantity = integer(item.choiceType), integer(item.awardNum)
                        if (kind == 1 or kind == 2) and quantity and quantity > 0 then
                            tier.choices[#tier.choices + 1] = {
                                kind = kind, quantity = quantity,
                                enabled = item.canChoice ~= false and integer(item.canChoice) ~= 0,
                            }
                        end
                    end
                    model.tiers[#model.tiers + 1] = tier
                end
            end
        end
    end
    if not found then return nil end
    return model
end

--- Rows for the page: { id, title, detail, state, status, choices }. state is "claimed",
-- "claimable" (with the enabled choices), "unavailable" (claimable but nothing to choose) or
-- "pending" (status: what is still missing, as the server words it).
function RewardsModel.rows(model)
    local rows = {}
    for _i, tier in ipairs(model and model.tiers or {}) do
        local row = { id = tier.id, title = tier.title, detail = tier.detail, choices = {}, chosen = tier.chosen }
        if tier.status == CLAIMED then
            row.state = "claimed"
        elseif tier.status == CLAIMABLE then
            for _j, choice in ipairs(tier.choices) do
                if choice.enabled then row.choices[#row.choices + 1] = { kind = choice.kind, quantity = choice.quantity } end
            end
            row.state = #row.choices > 0 and "claimable" or "unavailable"
        else
            row.state = "pending"
            row.status = tier.status_text ~= "" and tier.status_text or nil
        end
        rows[#rows + 1] = row
    end
    return rows
end

function RewardsModel.claimable_count(model)
    local count = 0
    for _i, row in ipairs(RewardsModel.rows(model)) do
        if row.state == "claimable" then count = count + 1 end
    end
    return count
end

function RewardsModel.find(model, tier_id)
    for _i, tier in ipairs(model and model.tiers or {}) do
        if tier.id == tier_id then return tier end
    end
    return nil
end

--- "received" when the read-back shows the tier claimed with this kind, else "unconfirmed".
function RewardsModel.claim_state(model, tier_id, kind)
    local tier = RewardsModel.find(model, tier_id)
    if tier and tier.status == CLAIMED and tier.chosen == kind then return "received" end
    return "unconfirmed"
end

return RewardsModel
