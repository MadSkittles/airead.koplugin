-- Update channels, named like GitHub's: Release offers releases only (GitHub's latest release),
-- Pre-release the newest of the releases and pre-releases (1.2.0-beta.1). A version with a label
-- comes before its release, so whoever runs a pre-release is offered the release in the end.
-- Run from the repo root with:
--   luajit spec/updater_channel_spec.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload.device = function() return { unpackArchive = function() return true end } end
package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end }
end
-- GitHub's answers, by the URL asked (the stand-in download returns the URL as the body).
local responses = {}
package.preload["json"] = function()
    return { decode = function(body) return assert(responses[body], "no answer for " .. tostring(body)) end }
end

local Updater = require("airead.lib.updater")

-- Versions: X.Y.Z, and X.Y.Z-label for a pre-release, compared as semantic versions.
local function cmp(a, b) return Updater.compare_versions(a, b) end
expect(cmp("1.2.0-beta.1", "1.2.0") == -1 and cmp("1.2.0", "1.2.0-beta.1") == 1, "a pre-release comes before its release")
expect(cmp("1.2.0-beta.1", "1.1.0") == 1, "and after the release before it")
expect(cmp("1.2.0-beta.2", "1.2.0-beta.10") == -1, "numbers compare as numbers")
expect(cmp("1.2.0-alpha", "1.2.0-beta") == -1, "words as text")
expect(cmp("1.2.0-beta", "1.2.0-beta.1") == -1, "a longer label comes after")
expect(cmp("1.2.0-1", "1.2.0-beta") == -1, "a number before a word")
expect(cmp("v1.2.0-beta.1", "1.2.0-beta.1") == 0, "the same, with or without v")
for _i, bad in ipairs({ "1.2.0-", "1.2.0-beta..1", "1.2.0-beta.", "1.2.0 beta", "1.2", "1.2.0-测试" }) do
    expect(cmp(bad, "1.2.0") == nil, "not a version: " .. bad)
end
expect(Updater.is_prerelease("1.2.0-beta.1") and not Updater.is_prerelease("1.2.0"), "a label makes a pre-release")

-- A GitHub release, or pre-release.
local function release_data(tag, prerelease)
    local name = "airead.koplugin-" .. tag .. ".zip"
    local prefix = Updater.RELEASE_PREFIX .. tag .. "/"
    return {
        tag_name = tag, draft = false, prerelease = prerelease, body = "notes " .. tag,
        html_url = "https://github.com/MadSkittles/airead.koplugin/releases/tag/" .. tag,
        assets = {
            { name = name, browser_download_url = prefix .. name, size = 100 },
            { name = name .. ".sha256", browser_download_url = prefix .. name .. ".sha256" },
        },
    }
end
expect(Updater.parse_release(release_data("v1.2.0-beta.1", true)) == nil, "the release channel never takes a pre-release")
local parsed = Updater.parse_release(release_data("v1.2.0-beta.1", true), true)
expect(parsed and parsed.version == "1.2.0-beta.1"
    and parsed.archive_url:find("/v1.2.0-beta.1/airead.koplugin-v1.2.0-beta.1.zip", 1, true),
    "the pre-release channel does, with its package")
expect(Updater.parse_release(release_data("v1.2.0-beta.1", false)) == nil,
    "a version with a label is a pre-release, however it is marked")
expect(Updater.parse_release(release_data("v1.2.0", false)).version == "1.2.0", "a release on either channel")

-- The channel: the one chosen, else the kind of version running.
local state = {}
local function updater_for(version)
    return Updater:new{
        settings = {
            get = function() return state end,
            set = function(_self, _key, value) state = value end,
            flush = function() end,
        },
        current_version = version,
        plugin_dir = "/tmp/airead.koplugin",
    }
end
expect(updater_for("1.1.0"):channel() == "release", "a release follows releases")
expect(updater_for("1.2.0-beta.1"):channel() == "pre-release", "a pre-release follows pre-releases")
state.available_version = "1.2.0-beta.2"
updater_for("1.2.0-beta.1"):set_channel("release")
expect(updater_for("1.2.0-beta.1"):channel() == "release", "a chosen channel stays")
expect(state.available_version == "", "a version found on the other channel is forgotten")
updater_for("1.1.0"):set_channel("pre-release")
expect(updater_for("1.1.0"):channel() == "pre-release", "a release may follow pre-releases too")

-- Checks. Release asks for GitHub's latest release; Pre-release lists the releases and takes the
-- newest version (the list goes by date, not by version).
local asked = {}
local function serve(updater)
    updater._http_get_with_mirrors = function(_self, url)
        asked[#asked + 1] = url
        return url
    end
    return updater
end
responses[Updater.API_URL] = release_data("v1.1.0", false)
responses[Updater.LIST_URL] = {
    release_data("v1.2.0-beta.2", true), release_data("v1.2.0", false), release_data("v1.2.0-beta.1", true),
    { tag_name = "v9.0.0", draft = true },
}
state = { channel = "release" }
local found = serve(updater_for("1.2.0-beta.1")):fetch_release()
expect(asked[#asked] == Updater.API_URL and found and found.version == "1.1.0", "release: GitHub's latest release")
state = { channel = "pre-release" }
local on_pre = serve(updater_for("1.2.0-beta.1"))
found = on_pre:fetch_release()
expect(asked[#asked] == Updater.LIST_URL and found and found.version == "1.2.0", "pre-release: the newest of them all")
responses[Updater.LIST_URL] = { release_data("v1.2.0-beta.2", true), release_data("v1.1.0", false) }
found = on_pre:fetch_release()
expect(found and found.version == "1.2.0-beta.2", "a newer pre-release")
on_pre:cache_release(found)
expect(on_pre:has_update() and on_pre:available_version() == "1.2.0-beta.2", "offered over 1.2.0-beta.1")
responses[Updater.LIST_URL] = { { tag_name = "v9.0.0", draft = true } }
local none, none_err = on_pre:fetch_release()
expect(none == nil and none_err, "nothing to offer: an error, as for the latest release")

-- Whoever runs a pre-release on the release channel is offered the release, never an older one.
state = { channel = "release" }
local on_release = updater_for("1.2.0-beta.1")
on_release:cache_release(Updater.parse_release(release_data("v1.1.0", false)))
expect(not on_release:has_update(), "1.1.0 is older than 1.2.0-beta.1")
on_release:cache_release(Updater.parse_release(release_data("v1.2.0", false)))
expect(on_release:has_update(), "1.2.0 comes after 1.2.0-beta.1")

-- The list comes through the mirrors too.
expect(#Updater.candidate_urls(Updater.LIST_URL, false) == 4, "the list through the mirrors as well")

print(("updater_channel_spec: %d checks"):format(checks))
