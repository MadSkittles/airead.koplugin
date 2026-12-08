local I18n = require("airead.lib.i18n")

local function _(text)
    return I18n.tr(text)
end

return {
    fullname = _("aiRead"),
    description = _([[Read WeRead books in KOReader, cache chapters, and sync reading progress.]]),
    version = "1.2.0-beta.11",
}
