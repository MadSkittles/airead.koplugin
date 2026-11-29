--[[--
Pure profile-page model: reading-time numbers from /readdata/detail responses.
]]

local ProfileModel = {}

--- Whole minutes in `seconds` (rounded down; nil/invalid counts as 0).
function ProfileModel.minutes(seconds)
    return math.floor((tonumber(seconds) or 0) / 60)
end

--- Header numbers from /readdata/detail (mode=overall and mode=weekly).
-- Either response may be nil (offline); missing numbers stay nil.
function ProfileModel.summary(overall, weekly)
    local total = type(overall) == "table" and tonumber(overall.totalReadTime) or nil
    local week = type(weekly) == "table" and tonumber(weekly.totalReadTime) or nil
    return {
        total_minutes = total and ProfileModel.minutes(total) or nil,
        week_minutes = week and ProfileModel.minutes(week) or nil,
        read_days = type(overall) == "table" and tonumber(overall.readDays) or nil,
    }
end

return ProfileModel
