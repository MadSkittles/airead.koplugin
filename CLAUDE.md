# aiRead KOReader Plugin

## Project Overview

aiRead (`airead.koplugin`): KOReader plugin for reading WeRead (微信读书) books and MP articles on e-ink devices. Lua codebase running inside KOReader's plugin system.

## Language

- Code, variable names, commit messages: English
- User-facing strings: wrapped in `_()` for i18n, Chinese translations in `airead/lib/i18n.lua`
- Communication with user: Simplified Chinese (简体中文)

## Architecture

```
main.lua                       Plugin entry, dependency construction, and module composition
airead/lib/mixin.lua          Collision-safe composition of feature methods into the plugin class
airead/lib/migrations.lua     Settings and per-book storage migrations
airead/lib/plugin_util.lua    Shared translation, logging, error, timing, and file helpers
airead/lib/reader_lifecycle.lua KOReader lifecycle and reader-state orchestration
airead/lib/client.lua         HTTP client (cookie-auth Web API + Bearer-auth gateway API)
airead/lib/book_store.lua     Per-book metadata, reading-state, and article-list persistence
airead/lib/content.lua        Content decoding (e_0/e_1/e_2/e_3), EPUB/HTML generation
airead/lib/footnotes.lua      Network-free book-footnote scanning, indexing, conversion, and validation
airead/lib/cookie.lua         Cookie header parsing and merging
airead/lib/crypto.lua         SHA-256, MD5 (pure Lua)
airead/lib/downloader.lua     Book/chapter download engine (state machine + standby guard)
airead/lib/range_plan.lua     章节版 files: which chapters go into which file (pure)
airead/lib/range_worker.lua   章节版 download in a background process (fetch into the workspace, pack)
airead/lib/range_files.lua    章节版 files in place; a new version of the open file waits for the reader
airead/lib/i18n.lua           Chinese translations (zh table, _() wrapper)
airead/lib/position_mapper.lua Pure KOReader ↔ WeRead chapter/offset mapping
airead/lib/external_annotations_db.lua Per-local-book SQLite annotation storage and migration
airead/lib/progress_sync.lua  Automatic progress-sync state machine and safety gate
airead/lib/read_report.lua    Reading-report state machine, context refresh, retries
airead/lib/reader_state.lua   Web Reader session and position extraction
airead/lib/settings.lua       Settings persistence via KOReader LuaSettings
airead/lib/protocol.lua       WeRead protocol utilities (encoding, signing, URL helpers)
airead/ui/menu.lua            Main menu and settings menu composition
airead/ui/common.lua          Shared dialog, network-task, and account UI helpers
airead/ui/cache.lua           Cache settings, directory selection, scan, and cleanup flows
airead/ui/library.lua         Bookshelf, book, chapter, public-account, and search flows
airead/ui/range_reader.lua    Reading 章节版 files: open a chapter, read on, read ahead, 下载章节范围
airead/ui/read_report.lua     Reading-report settings, target picker, and statistics flow
airead/ui/annotations_controller.lua Annotation visibility and thought-link interaction
airead/ui/reader_navigation.lua End-of-book navigation integration
airead/ui/download_dialog.lua Custom download progress dialog with cancel button
airead/ui/updater.lua        Update dialogs and background-task progress presentation
airead/ui/progress_sync_dialog.lua Progress conflict and sync-result dialogs
airead/ui/thought_popup.lua   Native thought popup entry; rendering in airead/ui/thought_popup/ (bitmap viewport)
```

## Key Conventions

### README Changes

Do not modify `README.md` without explicit user confirmation of the specific change. A direct user request for that README edit counts as confirmation; feature work, menu changes, releases, and general documentation maintenance do not. This rule takes precedence over automatic README synchronization instructions.

### Branches and Pull Requests

Two protected branches: `beta` for pre-releases and `main` (the default branch) for releases. Every change goes into `beta` first, through a pull request; `main` only takes `beta`.

- "Protect main" applies to everyone, admins included: no direct or force pushes and no deleting `main`. Changes land through a pull request whose CI "Basic checks" job passed on a branch that is up to date with `main` (`gh pr update-branch` when it is behind). History stays linear.
- "Protect beta" is the same for `beta`, except that it also takes merge commits: they bring `main` back into `beta` after a release, nothing else.
- "Outside pull requests need the owner's approval" covers both branches: pull requests from anyone but the owner need the owner's approval, given again after new pushes. The owner (repository admin) bypasses it: Claude may merge the owner's pull requests once CI passes, and other people's only after the owner approved them.
- Branch from `beta`, push, and open a pull request into it: `gh pr create -R MadSkittles/airead.koplugin --base beta`. Always name the repository: a clone may have other remotes, and `gh` could pick one of them.
- Merge with squash only, with the noreply author: `gh pr merge <n> --admin --squash --author-email 7587356+MadSkittles@users.noreply.github.com --subject "<title> (#<n>)"`. For the owner's pull requests `--admin` only skips the owner-approval ruleset; CI is still required. A rebase merge on GitHub records the merger's primary email as committer, so it is not allowed.
- A release takes `beta` into `main`: a pull request from `beta`, squash-merged the same way. Then bring `main` back into `beta`, so that the next one shows only what is new: branch `sync/main` from `beta`, `git merge origin/main`, open a pull request into `beta` and merge it with a merge commit (`gh pr merge <n> --admin --merge --author-email 7587356+MadSkittles@users.noreply.github.com`).
- After merging, update the local branch with `git pull --ff-only` and delete the work branch.
- CI runs on pull requests and on pushes to both branches. The KOReader integration test runs on pushes to `beta` and `main` (only when plugin files changed) and gates the Release workflow: a version `X.Y.Z-label` on `beta` becomes a GitHub pre-release, `X.Y.Z` on `main` a release.
- CI uses Ubuntu's LuaJIT, built with Lua 5.2 compatibility: there `os.execute` returns `true`/`nil`, while KOReader's LuaJIT returns the exit status. Spec helpers must accept both.

### Module Namespace

- Keep every project-owned Lua module under the `airead/` namespace directory.
- Put non-UI modules in `airead/lib/` and load them with `require("airead.lib.<module>")`.
- Put UI and presentation modules in `airead/ui/` and load them with `require("airead.ui.<module>")`.
- Optional integrations with other KOReader plugins live in `airead/integrations/`.
- Do not add project-owned modules under root-level `lib/` or `ui/`, and do not use bare `lib.*` or `ui.*` module keys. KOReader-owned imports such as `require("ui/widget/menu")` are not affected.
- Keep only KOReader plugin entry files such as `main.lua` and `_meta.lua` at the plugin root.

### KOReader Plugin API

- Plugin extends `WidgetContainer`, registered via `self.ui.menu:registerToMainMenu(self)`
- UI widgets: `Menu`, `InfoMessage`, `ConfirmBox`, `InputDialog`, `ButtonDialog`
- Event loop: `UIManager:show()`, `UIManager:close()`, `UIManager:scheduleIn()`
- Events: `onReaderReady` (book opened), `onCloseDocument` (book closed), `onFlushSettings`
- **`scheduleIn(0)` blocks the event loop** — use `scheduleIn(0.1)` minimum for cooperative multitasking
- Menu items support: `text`, `mandatory` (right-aligned), `post_text`, `callback`, `checked_func`, `enabled_func`, `sub_item_table_func`, `separator`, `keep_menu_open`
- Menu has built-in pagination (swipe, page indicators, search via page indicator tap)

### Settings Pattern

`settings/airead.lua` is reserved for small, bounded configuration and critical
state only. Never store downloaded content, annotations, thoughts, catalogs,
history, or other user-data collections there. Persist growing/queryable data
in dedicated SQLite databases under the plugin data directory instead, and
migrate legacy settings data before deleting its old key.

```lua
local val = self.settings:get("key")  -- reads with default from defaults table
self.settings:set("key", val)
self.settings:flush()                  -- must call to persist
```

### Network Pattern

```lua
self:runNetworkAction(label, function()
    -- runs inside NetworkMgr:runWhenOnline
    -- return string → shown as info; error → shown as error
end)
```

### Translation Pattern

```lua
local PluginUtil = require("airead.lib.plugin_util")
local _ = PluginUtil.tr
_("English key")                    -- simple
T(_("Template %1"), value)          -- with substitution (ffi/util.template)

-- In airead/lib/i18n.lua, add to zh table:
["English key"] = "中文翻译",
```

### Loop Variable

Use `_i` (not `_`) in `for _i, item in ipairs(...)` to avoid shadowing the `_()` translation function.

### Menu Maintenance

Whenever a menu item is added, removed, renamed, or moved:

- Update the menu definition in `airead/ui/menu.lua` (or the owning feature UI module)
- Add, rename, or remove the corresponding translation entry in `airead/lib/i18n.lua`; do not leave unused menu translation keys behind
- If the menu tree in `README.md` needs updating, propose the specific change and obtain user confirmation before editing it
- Search all three files for the old and new labels before considering the change complete

## Two API Systems

1. **Gateway API** (official, `Bearer` auth with `api_key`): shelf, search, progress, book info
2. **Web API** (cookie auth): chapter content (`e_0`/`e_1`/`e_2`/`e_3`), reading time report, cookie renewal, MP articles

## WeRead API Integration Rules

**For any feature that calls WeRead APIs — especially undocumented/non-public Web APIs (anything NOT in the official gateway/skill):**

1. **Script-first validation**: Write a Python script in `scripts/` to prototype and validate the API interaction
2. **Verify on real data**: Run the script against actual WeRead responses to confirm correctness
3. **Then implement in Lua**: Only after the script validates successfully, implement the equivalent logic in the plugin

This applies to: content decoding, chapter downloading, image/resource packaging, reading time report payloads, cookie renewal, MP article fetching, and any new undocumented endpoint.

Existing reference scripts:
- `scripts/fetch_weread_epub.py` — content decoding + EPUB generation reference
- `scripts/verify_qr_login.py` — QR login, OTP, Cookie, user-info, API-key, and renewal-header verification
- `scripts/verify_mp_articles.py` — MP article API verification

Gateway (official skill) APIs can be called directly without script validation since they have stable, documented behavior.

## Privacy / Security

Never commit or log:
- KOReader `settings/airead.lua`
- Real API keys (`wrk-...`), cookie values (`wr_skey`, `wr_rt`, `wr_vid`, etc.)
- Anti-abuse headers (`x-wrpa-*`)
- Generated EPUB/cache files

Pre-commit scan:
```bash
rg -n "wrk-|wr_skey[=]|wr_rt[=]|wr_vid[=]|ptcz[=]|x-wrpa|thirdwx" -S .
```

## Release Workflow

There are two kinds of versions, named like GitHub's and like the updater's channels: a pre-release (`X.Y.Z-beta.N`), published from `beta`, and a release (`X.Y.Z`), published from `main` once `beta` is taken into it.

When the user asks to publish a new version:

1. Pull the latest remote `beta` and `main` with fast-forward-only updates and verify the worktree is clean.
2. Compare the latest release or pre-release tag with `beta`, then write a concise, user-facing Chinese Changelog. Avoid implementation jargon. Add no acknowledgements or thanks, to contributors or anyone, in the Changelog, the release notes or a poster. Read the tags from `origin` (`git ls-remote --tags origin`): tags fetched from another remote may share names.
3. Once the user has asked to publish, carry the release through to the end without stopping to confirm anything, the Changelog included: it goes into the final report. Raise everything that needs the user (README wording, open decisions) before proposing or asking about a release, so the release itself never pauses. The README rule still holds: without confirmed wording, leave `README.md` as it is and say so in the report.
4. Add the matching version section (`## [X.Y.Z-beta.N]` or `## [X.Y.Z]`) to `CHANGELOG.md` and update both `_meta.lua` and `main.lua` to the same version.
5. Run the repository's release checks: Lua specs, namespace checks, Luacheck, Python compilation, release-note extraction, package verification, and sensitive-information scanning.
   Before opening the release pull request, also complete `docs/macos-release-testing.md`: all core cases, applicable extended cases and Kindle checks, with a candidate-package result record. Do not treat the PluginLoader CI or mocked specs as UI acceptance, and report missing fixtures or unexecuted required cases as BLOCKED. Revalidate affected cases after code changes.
6. Commit the release changes on a release branch from `beta`, open a pull request into `beta`, and merge it (squash, noreply author) once CI passes. For a release, then take `beta` into `main` and bring `main` back into `beta` (see Branches and Pull Requests). Do not create the release tag manually; let GitHub Actions create the tag and the GitHub Release or pre-release.
7. Wait for normal CI, the pinned KOReader integration test, and the Release workflow on the publishing branch (`beta` for a pre-release, `main` for a release). Verify the tag, release URL, package, and checksum before reporting success.
8. Make a release poster only when the user asks for one, for a release or a pre-release alike; otherwise skip it, and do not offer or ask about one. When asked, generate a vertical poster in the established warm ivory, forest-green, minimalist editorial style. Give the main feature the strongest visual emphasis and summarize other improvements in smaller cards.

## Unimplemented Features (WIP)

These are placeholder menu items shown when a WeRead book is open, currently greyed out:
- Book details — current-book WeRead metadata display
- Notes — read-only WeRead highlights/thoughts

## Reference Docs

- `docs/macos-release-testing.md` — required pre-release macOS UI cases, execution flow, evidence, and Kindle coverage
- `docs/weread-api-reference.md` — full API endpoint reference (gateway + Web)
- `docs/weread-content-research.md` — content decoding and image packaging research
- `docs/weread-annotations-flow.md` — underline/thought download → embed → tap-to-display flow
- `docs/weread-progress-sync-plan.md` — progress protocol research, mapping, and safety design
