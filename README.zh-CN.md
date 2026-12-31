<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/personos-dark.svg">
    <img src="docs/images/personos-light.svg" width="304" alt="PersonOS">
  </picture>
</p>

<p align="center">
  <strong>个人记忆，留在自己的 Mac 上。</strong><br>
  在同一条时间线上查看手记、录音、网页剪藏和 AI 对话。
</p>

<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp;
  <a href="https://2049lab.github.io/PersonOS/zh/">使用与开发文档</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4">下载 Mac 应用与 Chrome 扩展</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4">短片</a> &nbsp;·&nbsp;
  <a href="#从源码构建">从源码构建</a> &nbsp;·&nbsp;
  <a href="#第一次贡献">参与贡献</a> &nbsp;·&nbsp;
  <a href="LICENSE">MIT</a>
</p>

<p align="center">
  <code>brew install 2049lab/tap/personos</code>
</p>

<p align="center">
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4"><img src="docs/images/stargazing.jpg" alt="母女在夜空下看星星" width="49%"></a>
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4"><img src="docs/images/classroom.jpg" alt="举手的孩子和教室里的星光" width="49%"></a>
</p>

<p align="center">
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4"><strong>▶ 迟到的光 &nbsp;·&nbsp; 1 分 20 秒</strong></a> &nbsp;·&nbsp; <a href="docs/film.md">关于短片</a>
</p>

“老师，星星也会迟到吗？”

老师把班级群里的这句提问记在了手记里。备课时，她又翻出一篇收藏的天文文章和陪女儿看星星时拍的照片。她只让课堂应用读取了一句开场白，照片留给自己。

在 PersonOS 里搜到一段原文，就能回看那天还记了什么。其他应用能读哪些摘录，由你逐条决定。换了 AI 助手，原来的记录还在。写手记、浏览和搜索都不需要账号或模型。

![同一天的观鸟手记、网页剪藏和对话。图中资料均为虚构。](docs/images/timeline.png)

## 体验 Mac 预览版

**适用于搭载 Apple 芯片的 Mac。需要 macOS 26 或更高版本，并已设置触控 ID。** 文件保险箱（FileVault）可选。当前界面为简体中文。

预览版 4 已签名并通过 Apple 公证。开发版和预览版共用资料库。升级前请先备份资料库，退出应用后再替换旧版。

1. 下载 [DMG](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg) 和 [SHA-256 校验文件](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg.sha256)。核对后把 PersonOS 拖到「应用程序」。
2. 打开应用，用触控 ID 解锁。跟着周末出游的示例写手记、找攻略，看看多台 Mac 如何共用资料库。点应用图标可查看接入方式。可随时「跳过介绍」或直接「进入时间线」，无需连接账号。
3. 在主窗口按 **⌘ N** 写一句手记，加上 `#田野/海岸` 这样的标签。按 **⌘ Return** 保存，再回到时间线按 **⌘ F** 搜索这个标签。

从此分支构建的版本默认按 **⌥ 空格** 直接搜索。想先写手记，可在「设置 → 通用 → 快捷浮窗」开启「在快捷浮窗中显示记录」。也可在这里更换快捷键。

在两个下载文件所在的目录运行以下命令校验安装包。

```sh
shasum -a 256 -c PersonOS-0.2.0-preview.4-arm64.dmg.sha256
```

**Chrome 扩展 0.5.3** 需要 Chrome 116 或更高版本，请搭配上述 Mac 应用（构建号 24）使用。发布页的源码包未包含签名版对连接器和同步功能的部分改动。

在 Mac 上打开「连接器 → 浏览器剪藏 → 连接设置」，允许访问后点「安装到 Chrome」注册本机连接器。若商店页面打不开，可关闭该标签页。

手动安装时，从[发布页](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4)下载扩展 ZIP，解压到固定目录。在 `chrome://extensions` 开启「开发者模式」，点「加载已解压的扩展程序」，选择包含 `manifest.json` 的文件夹。

预览版提供小组件快捷入口。要使用 iCloud 或与小组件共享数据，需另行构建并签名。

<details>
<summary>通过 Homebrew 安装和更新</summary>

[2049lab 的 Homebrew 仓库](https://github.com/2049lab/homebrew-tap)提供同一份已公证的预览版 DMG。已手动安装的用户无需重装。只用一种方式更新，避免在两个「应用程序」目录中装上不同版本。

首次安装用 `brew install 2049lab/tap/personos`。以后用 `brew upgrade personos` 更新。

</details>

### 有多台 Mac？

每台 Mac 都安装 PersonOS。预览版 4 打开「授权 → AI 与设备 → 个人主机」，从此分支构建的版本从「设置」进入。保存资料库的 Mac 选「使用这台 Mac 托管」，其他 Mac 选「连接已有主机」。在主机上分别授权「浏览与搜索资料」和「同步 AI 会话」。[查看配对步骤](https://2049lab.github.io/PersonOS/zh/connect/devices/)

预览版 4 的 Chrome 剪藏保存在当前 Mac。从此分支构建的版本支持在两台 Mac 分别开启[手动剪藏同步](docs/personal-host.md#手动剪藏)。新构建已内置 [Node 后台同步](docs/personal-host.md#后台同步)，[终端工具](docs/node.md#install-and-pair-the-optional-terminal-tools)按需安装。同一来源只在一处开启。

单台 Mac 可以离线使用。设备直连无需 PersonOS 账号、手机或 iCloud。在线连接器、远程模型与软件更新各自需要网络。预览版 4 需要先手动安装一次后续提供的[可升级版本](docs/releases/mac-updates.md)。

## 当时想做什么？

这周要和小满为候鸟相册挑出第一组照片。切到年视图，能看到这本相册同时关联了「给河口写一部四季观察手册」和「每个月一起完成一件作品」两个目标。

![同一个月目标关联两个年目标和一项周目标，图中资料均为虚构。](docs/images/memory.png)

按 **⌘ 2** 打开「记忆」，选择「项目与目标」。点时间轴上的日期，查看当天结束前保存的最后一个版本。点「最新」回到当前。[按时间回看记忆](https://2049lab.github.io/PersonOS/zh/guide/memory/)

在「记忆」右上角选择「… → 主题洞察」。查找反复出现的主题无需模型。支持中文的系统模型可在本机解读摘录。使用外部模型时，勾选摘录并确认后才会发送。

## 自己决定接入什么

| 操作 | 数据去向 |
| --- | --- |
| 记录或导入 | 手记和导入的文件保存在[本地资料库](docs/context-store.md)。会话文件可以留在原处，通过只读索引查找。 |
| 连接本机应用 | 打开「[连接器](docs/local-mac.md#插件市场)」，选择「备忘录」中的一个私人文件夹或 Things 中的一个项目。在「日历与提醒事项」中勾选要同步的日历和清单。 |
| 同步邮件或通讯录 | 从此分支构建的版本可保存所选邮箱的邮件主题和收件时间，或所选联系人的姓名和组织。先[预览范围和字段](docs/connector-preferences.md#邮件与通讯录)，再确认同步。 |
| 查找 1Password 登录项目 | 从此分支构建的版本可在 [1Password 采集器](docs/cloud-connectors.md#1password)中跨保险库勾选登录项目，在采集器内搜索已保存的标题，回到 1Password 打开原项目。 |
| 连接本机 Agent | 在「连接器 → [Agent 会话](docs/local-mac.md#本机-ai-会话)」查找本机应用，逐个授权。支持 8 个内置来源和 3 个按需安装的插件。Cursor 和 TRAE 只记录授权后的新对话。 |
| 查找原件 | 在时间线按 **⌘ F**，按标题、正文、来源或标签搜索本机原件。可按类型筛选，按回车打开选中的记录。无需模型或 API Key。[搜索快捷键](docs/local-mac.md#记录与搜索) |
| 供其他应用使用 | [MCP、A2A 或命令行客户端](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/README.md)申请读取时，核对请求方和[待发送内容](docs/access-and-devices.md#一次读取)。Mac 授权窗自动启动触控 ID，触碰感应器即可确认，也可直接点「拒绝」。事后可查看[授权记录](docs/access-and-devices.md#查看审计)。 |

默认构建不带账号凭据。[GitHub](docs/cloud-connectors.md#github) 使用本机可信的 GitHub CLI（`gh`）中已登录的账号。1Password 采集器仅在本机钥匙串保存所选项目的标题和定位标识，不读取密码、验证码或备注。

撤销授权可阻止后续访问，已分享的副本无法收回。应用锁只保护 PersonOS 界面。拥有相同文件权限的其他进程仍能读取文件。尝试新连接器时，建议先用虚构资料。[安全说明](SECURITY.md)

## 第一次贡献

在 Linux 或 macOS 上用虚构数据就能开始。无需安装应用、登录账号或准备签名证书。

| 想改什么 | 从哪里开始 |
| --- | --- |
| 客户端或宿主协议 | 用 Git 克隆 PersonOS，准备 Python 3.11+ 和 Node.js 22+，在仓库根目录运行 `python3.11 -IB Tests/checks.py`。[查看测试指南](CONTRIBUTING.md#test-your-change) |
| 采集器 | 在 PersonOS Hub [创建示例](https://github.com/2049lab/personos-hub/blob/main/docs/develop.md#first-collector)或[改进官方采集器](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md#your-first-change)。 |
| 记忆或检索算法 | 到 TiMem 仓库[运行源码示例和测试](https://github.com/2049lab/timem#development)。 |

## 从源码构建

在 macOS 26 上安装完整版 Xcode、Python 3.11、Go 1.27.3 或更高版本、Node.js 24 和 npm。首次构建需要联网访问 GitHub、npm、PyPI 和 Go 模块源。请确认终端能找到 `python3.11`、`go`、`node` 和 `npm`。脚本会自动获取 AgentsView。默认使用公开的 Python 包，支持本机文本检索。[向量检索](docs/shared-retrieval.md)需要兼容的扩展。

```sh
git clone --recurse-submodules https://github.com/2049lab/PersonOS.git
cd PersonOS
Scripts/build.sh
open .build/PersonOS.app
```

运行 `Scripts/install.sh --app-only` 安装到当前用户的「应用程序」。要制作自带运行环境的独立安装包，先安装 `uv`，再运行 `Scripts/dmg.sh`。脚本会用临时资料库自测，并将 DMG 与校验文件写到 `.build/releases/`。

开发版构建完成后，运行 `Scripts/build-separate.sh "$HOME/Applications/PersonOS 体验版.app"` 即可并行体验首次启动。请选择未占用的路径。每次构建会在 `~/Library/Application Support/PersonOS Libraries/<uuid>` 创建独立资料库，重开应用会继续使用该库。体验版支持写手记和手动导入，停用全局快捷键、Agent 自动发现、浏览器注册、客户端接入和跨设备同步。两个应用使用同一 macOS 账户，资料库隔离不提供系统沙箱。移除应用后资料库仍会保留。

### 安装采集器

「连接器」默认打开公开的 PersonOS Hub。点左上角的市场名称可切换市场，或添加 Git 仓库和本地文件夹。也可以拖入 ZIP 离线安装。安装后再授权。见[使用指南](docs/local-mac.md#插件市场)和[开发指南](https://github.com/2049lab/personos-hub/blob/main/docs/develop.md)。

### 从另一台 Mac 采集会话

用 `Scripts/build-node.sh` 构建[轻量节点](docs/node.md#install-and-pair-the-optional-terminal-tools)，运行 `.build/Node/personos` 打开终端面板，也可通过 SSH 使用。Codex、Claude Code、DeepSeek Harness、Hermes、OpenClaw、OpenCode、Gemini CLI 和 Kimi CLI 可分别选择历史会话范围。上传文件夹里的文件或已有本机连接中的文字需单独授权。采集进程每轮结束后自动退出。[查看面板动图](docs/images/node-terminal.gif)。

## 项目导航

- [会话记忆](docs/session-memory.md) · [导入资料](docs/import-center.md) · [账号连接与管理](docs/cloud-connectors.md)
- [PersonOS Hub](https://github.com/2049lab/personos-hub) · [连接器规范](docs/connector-protocol.md) · [当前构建的连接器源码](Hub)
- [Mac 客户端](Mac/App) · [iPhone 和小组件](iPhone/README.md) · [Chrome 和 Dia 扩展](https://github.com/2049lab/personos-hub/blob/main/connectors/browser/README.md)
- [Kristal 资料库](docs/context-store.md) · [知识卡片](docs/kristal-local.md) · [时间线与 TiMem](docs/local-mac.md#本机主线)
- [个人主机与轻量节点](docs/personal-host.md) · [设备授权](docs/access-and-devices.md) · [中继服务](Relay/README.md) · [可选自建资料库客户端](Cloud/README.md) · [Apple 同步](AppleSync/README.md)
- [设计](design.md) · [性能测试](docs/performance.md) · [参与贡献](CONTRIBUTING.md)

PersonOS 代码采用 [MIT 许可证](LICENSE)。第三方软件、字体和品牌素材各自保留原有条款，详见[来源和许可说明](docs/credits.md)。
