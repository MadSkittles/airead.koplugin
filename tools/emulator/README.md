# KOReader 模拟器开发工具（WSL / Linux）

在 Windows 的 WSL（或任意 x86_64 Linux）里用 **官方预编译 KOReader** 当模拟器调试本插件，
无需编译 KOReader、无需 root。直接运行 `reader.lua`（不设 `KO_MULTIUSER`）时 KOReader 识别为
`Emulator` 设备，行为等同 `./kodev run`（模拟墨水屏、电池、前光、Wi-Fi 开关）。

## 一次性安装

```bash
export KOREADER_DEV_HOME=~/koreader-dev            # 运行时、配置、日志所在目录（不在仓库里）
mkdir -p $KOREADER_DEV_HOME/{dist,koreader,profile/patches,books,logs}
cd $KOREADER_DEV_HOME/dist
curl -LO https://github.com/koreader/koreader/releases/download/v2026.07.1/koreader-linux-x86_64-v2026.07.1.tar.xz
tar -xJf koreader-linux-x86_64-v2026.07.1.tar.xz -C ../koreader      # 自带 SDL3，WSLg 可直接开窗口

# 可选：原作者的 spec/koreader/*.lua 与 mock 冒烟需要 KOReader 的测试辅助文件（只取 spec/）
git clone -q --depth 1 --branch v2026.07.1 --filter=blob:none --sparse \
    https://github.com/koreader/koreader.git $KOREADER_DEV_HOME/koreader-src
git -C $KOREADER_DEV_HOME/koreader-src sparse-checkout set spec
mkdir -p $KOREADER_DEV_HOME/koreader/lib/koreader/spec/front
ln -s $KOREADER_DEV_HOME/koreader-src/spec/unit $KOREADER_DEV_HOME/koreader/lib/koreader/spec/front/unit

# 开发补丁（dev-inbox、定时截图）：链接到仓库版本，修改即生效
ln -sfn "$PWD_OF_REPO/tools/emulator/2-devtools.lua" $KOREADER_DEV_HOME/profile/patches/2-devtools.lua
printf 'return { language = "zh_CN", color_rendering = false }\n' > $KOREADER_DEV_HOME/profile/settings.reader.lua
```

`zip`/`unzip` 等工具可免 root 安装：`apt download zip unzip && dpkg -x <deb> $KOREADER_DEV_HOME/.local-tools`。

## 启动

```bash
bash tools/emulator/run-emu.sh -p /mnt/c/Users/<you>/Desktop/WeReader -n airead            # 600×800
bash tools/emulator/run-emu.sh -p ... -n airead -W 1072 -H 1448 -D 300                     # 与闭源截图同尺寸
```

- 插件以软链接方式挂到 `$KO_HOME/plugins/airead.koplugin`，改代码后在 KOReader 菜单「重启」
  或 `ko-run.sh restart` 即可重新加载（退出码 85 由脚本自动重启）。
- 日志：终端与 `$KOREADER_DEV_HOME/logs/emu-*.log`（默认 debug 级别）。

## 在运行中的实例里跑场景（dev-inbox）

```bash
bash tools/emulator/ko-run.sh restart            # 重新加载插件代码，等新实例就绪
bash tools/emulator/ko-run.sh guard-selftest     # 运行 scenarios/guard-selftest.lua，打印 DEVLOG 输出
```

场景脚本拿到 `dev` 对象：`dev.app()`（当前 FileManager/ReaderUI）、`dev.plugin()`（aiRead 插件实例）、
`dev.shot(name)`（截图到 `$KO_HOME/screenshots/<name>.png`）、`dev.select(text)`（点当前 TouchMenu 项）、
`dev.run{{秒, 函数}, ...}`（顺序异步步骤）、`dev.log(...)`、`dev.done()`（结束标记）、`dev.quit()`。

## 真实账号安全

安全配置（见 `airead/lib/safety_guard.lua` 顶部注释）放在 `$KOREADER_DEV_HOME/safety/airead-safety.lua`，不放在配置目录里：

- 自动测试（`run-emu.sh` 不带 `-m`）加载它：受保护的书按书名/ID 拦截，`readonly = true` 时还只允许只读接口，配置损坏则全部拦截。
- 人工测试（`run-emu.sh -m`）不加载，和普通安装一样；`ko-run.sh` 会拒绝在这种会话里跑场景（`restart` 除外）。
- 配置目录里如果还有 `airead-safety.lua` / `weread-safety.lua`，`run-emu.sh` 会提示先移走。

`scenarios/guard-selftest.lua` 用于在运行环境中自检。
