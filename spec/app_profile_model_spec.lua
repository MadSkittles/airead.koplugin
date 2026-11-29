package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Profile = require("airead.lib.app.profile_model")
expect(Profile.minutes(210985) == 3516 and Profile.minutes(59) == 0 and Profile.minutes(nil) == 0, "minutes")
local s = Profile.summary({ totalReadTime = 600, readDays = 43 }, { totalReadTime = 125 })
expect(s.total_minutes == 10 and s.week_minutes == 2 and s.read_days == 43, "summary")
local offline = Profile.summary(nil, nil)
expect(offline.total_minutes == nil and offline.week_minutes == nil, "offline summary has no numbers")
print(("app_profile_model_spec: %d checks"):format(checks))
