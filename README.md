# AIRead：微信读书 KOReader 插件（App 界面版）

> **免责声明**：本项目仅供个人学习和技术研究使用，不得用于商业用途。使用本项目所产生的一切后果（包括但不限于账号封禁、数据丢失等）由使用者自行承担，项目作者概不负责。请遵守微信读书的用户协议和相关法律法规。

在 KOReader 上用微信读书墨水屏 App 风格的界面读微信读书：书城、书架、我的三个页签，阅读时的工具栏、划线与想法同步、书友想法、AI 问书、联网百科，还能把 Kindle 上的本机书籍放进书架。

本项目基于开源的 [finlater/weread.koplugin](https://github.com/finlater/weread.koplugin)（AGPL-3.0），原插件的全部功能都保留在「工具 → AIRead 微信读书」菜单里。App 界面和新增功能参照原作者闭源版的公开演示独立实现，不包含闭源版的代码。

## 截图

截图来自测试用的模拟数据，不是真实账号。

| 书城 | 书架 | 我的 |
|:---:|:---:|:---:|
| ![书城](screenshots/app-store.png) | ![书架](screenshots/app-shelf.png) | ![我的](screenshots/app-profile.png) |

| 阅读工具栏 | 选文 | 书友互动 |
|:---:|:---:|:---:|
| ![阅读工具栏](screenshots/app-reader-toolbar.png) | ![选文弹窗](screenshots/app-select.png) | ![书友互动](screenshots/app-community.png) |

| 账户 | 本周阅读奖励 |
|:---:|:---:|
| ![账户](screenshots/app-account.png) | ![本周阅读奖励](screenshots/app-rewards.png) |

## 功能

### App 界面

- **书城**：搜索书名或作者，最近阅读，猜你喜欢（换一批），榜单和分类；分类页可以只在本分类里搜索。
- **书架**：分组和公众号文件夹（点开公众号是它的文章列表）、私密与读完标记、搜索、多选下载或移出书架；「导入」可以选择本机书籍文件夹，或查看从手机、电脑导入的方法。
- **我的**：累计和本周阅读时长、账户、同步阅读数据、微信文章（文章收藏和微信浮窗文章）、设置，以及返回 KOReader。
- 翻页用底部的 ∧∨、左右滑动或翻页键，所有列表分页显示，不滚动。

### 阅读

- 点页面中部打开工具栏：退出、目录（可搜索、可折叠）、书友互动、进度（含自动翻页）、排版、设备控制（亮度、色温、Wi-Fi、夜间模式）。
- 顶栏显示章节名、书签和电量；页脚显示时间和页码；跳转后可以「返回原进度」；四个角长按可以设置成加书签或全屏刷新。
- 选中文字后：划线、查询（微信读书联网词典和百科，查询结果页里可以接着 AI 问书）、写想法、复制。
- 划线、想法、页书签和读完状态会同步到微信读书；也可以给书友的想法点赞、评论。断网时先存在本机，联网后补发。
- 书友互动：本书笔记、本章书友想法、热门划线、书评和书籍详情。
- 阅读进度和手机端互相对得上：上传时按章节原文算出准确位置，打开时跳回手机读到的那一页。
- 阅读时长自动上报；断网时也会记录，联网后补报。授权墨水屏客户端后，每本书一次补报完，不用按真实时间一分钟一分钟地补。

### 本机书籍

- 在书架「导入 → 本机书籍」选择一个文件夹（例如 Kindle 的 documents），书架上会多一个「本机书籍」文件夹，书名、作者、封面取自 KOReader。
- 从这里打开的书使用同样的阅读界面；划线、想法和读完状态只保存在本机，不会发给微信读书。

### 账户与墨水屏客户端功能

- 账户页显示书币余额和会员卡剩余天数，只读，不会产生购买。
- 下面这些要先授权墨水屏客户端（见「登录」）：
  - **每周阅读奖励**：在「本周阅读」查看和领取（体验卡或书币）。
  - **移出书架**：书架「选择」后点底栏的「移出书架」，确认后移出。
  - **微信文章**：「我的 → 微信文章」里的文章收藏和微信浮窗文章，点开下载后阅读。
  - **公众号文章**：书架「微信公众号」文件夹里是你关注的公众号（包括在微信里关注的），点开是它的文章列表。
  - **离线阅读时长一次补报**：见上面「阅读」。

### 原插件功能

单章、多选章节、全书下载和章节预下载，阅读时长上报与阅读统计，本地书匹配微信读书的划线和想法，公众号书籍，SimpleUI / Zen_UI 集成等，都可以在「工具 → AIRead 微信读书」菜单里使用。

## 安装

> ⚠️ 建议使用 **KOReader 2026.03 或更高版本**。旧版本可能无法正常加载插件，例如「工具」菜单中找不到「AIRead 微信读书」。

1. 从 [Releases](https://github.com/MadSkittles/airead.koplugin/releases) 下载 `airead.koplugin-vX.Y.Z.zip`，解压后把 `airead.koplugin` 文件夹放到 KOReader 的插件目录（里面直接是 `main.lua` 和 `_meta.lua`）：

   ```
   koreader/plugins/airead.koplugin/
   ```

   也可以用本仓库的源码：运行 `scripts/package_release.sh` 生成同样的安装包 `dist/airead.koplugin-vX.Y.Z.zip`。
2. 重启 KOReader，在文件管理器的 **工具 → AIRead 微信读书 → 微信读书 App** 打开 App 界面。也可以给手势或按键绑定动作「AIRead · App 界面」。

### 更新

插件从本项目的 [GitHub Releases](https://github.com/MadSkittles/airead.koplugin/releases) 获取新版本：在 App 的「我的 → 设置 → 版本更新」，或 **工具 → AIRead 微信读书 → 设置 → 关于 → 检查更新**，看到新版本后可以直接更新，重启 KOReader 生效。安装包先校验 SHA-256；也可以打开「每小时自动检查一次」。

## 登录

插件使用微信扫码登录，扫码前需要先为账号开通微信读书 Skill：

1. 手机打开**微信读书 App**。
2. 进入 **我 → 设置 → 微信读书 Skill**。
3. 点击 **获取 API Key**，确认已经生成个人官方 API Key。
4. 在 KOReader 打开 **工具 → AIRead 微信读书 → 微信扫码登录**，或在 App 的「我的 → 账户」登录。
5. 使用微信扫码并在手机端确认；若手机显示四位验证码，请在 KOReader 中输入。

### 墨水屏客户端授权（可选）

每周阅读奖励、移出书架、微信文章、公众号文章和离线阅读时长一次补报，都要用微信读书墨水屏 App 的接口，网页版没有。在 **我的 → 账户 → 墨水屏客户端授权**（或第一次用到这些功能时），用当前登录的微信账号再扫一次码即可。

- 授权后，微信读书的登录设备里会多一台墨水屏设备（BOOX）；网页登录不受影响。
- 在同一处可以取消授权；清除账号数据时也会一起清除。

## 菜单结构

App 界面之外，原插件的菜单仍然可用：

```
AIRead 微信读书
├── 微信读书 App        （文件管理器中显示：书城 / 书架 / 我的）
├── 微信扫码登录 / 已经登录 · 账号名
├── 立即同步进度        （阅读微信读书缓存书籍时显示）
├── 书籍详情            （阅读微信读书缓存书籍时显示）
├── 显示划线和想法      （阅读书籍时显示，开关）
├── 划线和想法管理      （本地书与微信下载书共用；不修改 EPUB/KOReader 笔记）
│   ├── 匹配微信读书书目 / 已关联微信书籍：书名（下载书自动关联）
│   ├── 继续匹配（手动续传、定位；开书仅显示已保存结果）
│   ├── 选择章节匹配（完整本地目录，可手动对应；勾选章节获取最新想法）
│   └── 清理划线和想法（再次匹配时下载最新数据）
├── 书架                单行顶栏：内容与分组 / 搜索 / 获取最新 / 菜单
├── AIRead 收藏夹       已下载书籍（不包含单章）的本地入口
├── 搜索                搜索微信读书
├── 阅读时间上报        后台上报阅读时长
│   ├── 启用阅读时间上报
│   ├── 仅在阅读时上报
│   ├── 上报间隔（30 秒 / 60 秒）
│   ├── 选择目标书籍（自动关联 / 手动设置）
│   └── 上报状态
├── 阅读统计            阅读时长/天数/排行/偏好可视化（周/月/年/总，可翻阅历史周期）
└── 设置
    ├── 书架视图（列表 / 封面；分页 / 连续滚动）
    ├── 缓存管理（扫描并关联本地书籍 / 缓存清理 / 缓存目录）
    ├── 进度管理（打开时拉取进度 / 关闭时上传进度）
    ├── 下载设置（书籍图片 / 公众号文章图片 / 隐藏脚注文本 / 章节预下载）
    ├── 划线设置（划线边缘防误触 / 想法弹窗设置）
    ├── 账号管理（账号状态 / 立即续期 Cookie / 清除账号数据）
    ├── 高级选项
    │   └── Mock 服务（测试用，数据独立保存）
    └── 关于
        ├── 版本 x.y.z
        ├── 作者：MadSkittles
        └── 检查更新 / 每小时自动检查一次 / 更新时优先使用代理
```

## SimpleUI / Zen_UI 集成

插件提供统一的“微信读书书架”入口并支持集成到 SimpleUI 和 ZenUI 的快捷按钮中（需要安装最新版 [SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin) 和 [ZenUI](https://github.com/AnthonyGress/zen_ui.koplugin) 插件）。

- **SimpleUI**：进入 `快捷操作` 新建操作，类型选择 `插件 → AIRead 微信读书`，再把该操作加入底部栏即可。如需使用本项目图标，将 `icons/weread-w-book.svg` 或 `icons/weread-ink.png` 复制到 SimpleUI 的自定义图标目录 `koreader/setting/simpleui/sui_icons` 后，在快捷操作中选中它。
- **Zen_UI 底栏**：进入 `控件 → 按钮 → ➕ → 插件 → AIRead 微信读书`，点击后直接打开微信读书书架。注册时会把 `weread-w-book.svg` 同步到 KOReader 用户图标目录，供 ZenUI 自动匹配或手动选择；不会自动修改、添加或启用 Tab。
- **Zen_UI 首页**：进入 `主页 → 小组件`，启用“AIRead 微信读书”组件。组件默认关闭，可由用户自行排序。

## 开发

- 单元测试：`scripts/run_lua_specs.sh`（LuaJIT）。
- Mock 服务：`python3 scripts/mock_weread.py --port 8765`，配合「设置 → 高级选项 → Mock 服务」使用合成账号和书籍；`python3 scripts/test_mock_weread.py` 检查 Mock 本身。
- 模拟器调试：见 [tools/emulator/README.md](tools/emulator/README.md)。
- 未公开的接口先用 `scripts/` 里的只读脚本在真实数据上验证，再在插件里实现；接口记录见 `docs/`。

## 致谢

- [finlater/weread.koplugin](https://github.com/finlater/weread.koplugin)（AGPL-3.0）：本项目的基础。
- [觅阅 MiuRead](https://github.com/miumiupy98-art/miuread-koreader)（AGPL-3.0）：本机书籍、精确进度的设计参考，以及墨水屏客户端协议的实现参考。
- [weread-omni](https://github.com/teng-lin/weread-omni)（MIT）：墨水屏客户端接口资料。
- [moon](https://github.com/AnkioTomas/moon)（GPL-3.0）：离线阅读时长补报用的签名算法改自它的实现，许可证见 `licenses/` 和 NOTICE。

## 许可证

本项目代码采用 [GNU Affero General Public License v3.0](LICENSE)，SPDX 标识为 `AGPL-3.0-only`，与 KOReader 使用的许可证保持一致。

修改、整合或再分发本项目时，必须遵守 AGPL-3.0，保留版权和许可证声明，并按许可证要求将本项目代码或其衍生作品开源。

`fonts/NotoEmoji-Regular.ttf` 是第三方字体，采用 [SIL Open Font License 1.1](fonts/LICENSE)，不适用本项目的 AGPL-3.0。

`airead/lib/eink_readtime.lua` 里的签名算法改自 [moon](https://github.com/AnkioTomas/moon)，这部分保留 GPL-3.0（[licenses/moon-GPL-3.0.txt](licenses/moon-GPL-3.0.txt)），按两种许可证第 13 条与本项目一起以 AGPL-3.0 发布。

Copyright © 2026 MadSkittles and contributors.
基于 [finlater/weread.koplugin](https://github.com/finlater/weread.koplugin)，Copyright © 2026 finlater and contributors.
