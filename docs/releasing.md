# Releasing / 发布

The release package contains only files needed by KOReader:

- `_meta.lua` and `main.lua`;
- `airead/` runtime modules (including `airead/integrations/`);
- `fonts/`, `icons/` and `licenses/`;
- `README.md`, `LICENSE`, and `NOTICE`.

Development-only directories such as `.github/`, `docs/`, `scripts/`, and
`spec/` are not shipped. The archive has a single top-level
`airead.koplugin/` directory, so users can extract it directly into KOReader's
`plugins/` directory.

## Pre-release validation / 发布前验收

Before the next and every subsequent release, complete the
[macOS simulator release checklist](macos-release-testing.md): run the existing
checks, test the candidate package in an isolated KOReader profile, execute all
core cases and applicable extended cases, and retain screenshots, logs, and a
result record. Complete the applicable Kindle checks as well. Do this before
pushing the release commit; a version bump on `beta` or `main` can trigger publication.

从下一次发版开始，先执行 [macOS 模拟器发版前测试](macos-release-testing.md)，
再推送发布提交。核心用例和适用扩展项必须有实际结果；FAIL/BLOCKED 不能当作通过。
现有 PluginLoader CI 不代表这份 UI 清单已执行，macOS 通过也不代替适用的 Kindle
验证。代码或候选包变化后，按清单规定复测并更新证据。

## Local package / 本地打包

```bash
bash scripts/package_release.sh
```

The default output is `dist/airead.koplugin-v<version>.zip`, where the version comes
from `_meta.lua`. A custom output path may be passed as the first argument.

## Manual GitHub package / 手动打包

Open **Actions → Release → Run workflow**. The optional `package_label` input
controls the filename:

- leave it empty to use the first eight characters of the selected commit ID;
- enter a label such as `preview-1` to create
  `airead.koplugin-preview-1.zip`.

A manual run validates the current version, builds the zip and SHA-256
checksum, and uploads them as two separate workflow artifacts retained for 14
days. It does not create a tag or GitHub Release.

## Automatic release / 自动发布

Two kinds of versions are published, named like GitHub's and like the
updater's channels:

- a **pre-release**, `X.Y.Z-label` (for example `1.2.0-beta.1`), published
  from `beta` as a GitHub pre-release; it is never marked as the latest
  release;
- a **release**, `X.Y.Z`, published from `main` once `beta` is taken into it.

Every change goes into `beta` first, through a pull request; `main` only takes
`beta` (see `CLAUDE.md`, Branches and Pull Requests).

To publish one:

1. Update `_meta.lua` and `main.lua` to the same new version.
2. Add a non-empty `## [<version>]` section to `CHANGELOG.md`. Write only the
   curated content below that heading; the workflow adds the
   `## 新功能与改进` heading automatically.
3. Complete the pre-release validation above, then merge the change into
   `beta` through a pull request. For a release, take `beta` into `main`
   through a pull request as well.
4. The normal `CI` and pinned KOReader integration workflows run on the push.
5. After the KOReader integration succeeds, the `Release` workflow confirms
   that normal CI also passed for the same commit.
6. If `v<version>` does not already exist, it creates the package, checksum,
   tag, and the GitHub Release (from `main`) or pre-release (from `beta`). A
   release version on `beta`, or a pre-release version on `main`, publishes
   nothing.

Pushes that keep an existing version do not publish anything. Reusing an
existing release tag fails deliberately; bump to a new version instead.
Automatic packages use the versioned filename
`airead.koplugin-v<version>.zip`. The zip and its `.sha256` checksum are
separate workflow artifacts and separate GitHub Release assets.

The workflow extracts the matching version section from `CHANGELOG.md`, adds
the `## 新功能与改进` heading, and passes it to `gh release create --notes`.
GitHub prepends that text to the English notes generated from merged pull
requests. The generated part still includes **What's Changed**, **New
Contributors** when applicable, and a **Full Changelog** comparison link.
CI and the release workflow both fail if the current version has no non-empty
changelog section.
