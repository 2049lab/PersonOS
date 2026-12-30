<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/personos-dark.svg">
    <img src="docs/images/personos-light.svg" width="304" alt="PersonOS">
  </picture>
</p>

<p align="center">
  <strong>个人记忆，留在自己的 Mac 上。</strong><br>
  把手记、录音、网页摘录和 AI 对话放回发生的那一天。
</p>

<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4">下载 Mac 应用与 Chrome 扩展</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4">短片</a> &nbsp;·&nbsp;
  <a href="#从源码构建">从源码构建</a> &nbsp;·&nbsp;
  <a href="CONTRIBUTING.md">参与贡献</a> &nbsp;·&nbsp;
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

为了回答这个问题，一位老师翻出一条群聊摘记、剪藏的天文文章和陪女儿看星星的照片。她把一句开场白交给课堂应用，照片留在自己手里。

PersonOS 把不同来源的记录按时间放在一起。你可以搜索原文、回到当天，也能逐条决定其他应用能读什么。换一个 AI 助手，原来的资料还在。写手记、浏览和搜索都不需要账号或模型。

![同一天的观鸟手记、网页剪藏和对话。图中资料均为虚构。](docs/images/timeline.png)

## 体验 Mac 预览版

**需要 Apple 芯片、macOS 26 或更高版本，并录入触控 ID。** 文件保险箱（FileVault）可选。当前界面为简体中文。

预览版 4 已通过 Apple 公证。开发版和预览版共用资料库。升级前请先备份，退出应用后再原位替换。

1. 下载 [DMG](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg) 和 [SHA-256 校验文件](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg.sha256)。核对后把 PersonOS 拖到「应用程序」。
2. 打开应用，用触控 ID 解锁。跟着周末出游的例子，写手记、找回攻略、了解多台 Mac 如何共用资料库，或点应用图标了解接入方式。可随时「跳过介绍」，也可以直接「进入时间线」，无需先连接账号。
3. 按 **⌥ 空格** 写一句手记，加上 `#田野/海岸` 这样的标签。按 **⌘ Return** 保存，再回到时间线按 **⌘ F** 搜索这个标签。

如果快捷键被占用，按 **⌘ N** 在主窗口记录，或在「设置 → 快捷键」查看当前组合。在下载目录运行以下命令校验安装包。

```sh
shasum -a 256 -c PersonOS-0.2.0-preview.4-arm64.dmg.sha256
```

**Chrome 扩展 0.5.3** 需要 Chrome 116 及以上版本。请使用[发布页中的扩展 ZIP 和安装说明](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4)，配合上述 Mac 应用（构建号 24）使用。手动安装需开启开发者模式。签名版包含额外的连接器与同步改动，标签源码包仅对应基础提交。

本版提供小组件快捷入口。iCloud 和小组件共享数据需要单独签名的构建。

<details>
<summary>通过 Homebrew 安装和更新</summary>

[2049lab 的 Homebrew 仓库](https://github.com/2049lab/homebrew-tap)使用同一份已公证的预览版 DMG。已手动安装的用户可继续使用现有副本。请选择一种方式更新，避免在两个应用程序目录中保留不同版本。

首次安装用 `brew install 2049lab/tap/personos`。以后用 `brew upgrade personos` 更新。

</details>

### 有多台 Mac？

每台都装同一个客户端。在「授权 → AI 与设备 → 个人主机」中，保存资料库的 Mac 选「使用这台 Mac 托管」，其他 Mac 选「连接已有主机」。主机分别批准浏览搜索和 AI 会话上传。[查看配对步骤](docs/personal-host.md#使用桌面-app)

预览版 4 的 Chrome 剪藏保存在当前 Mac。从此分支构建的版本支持在两台 Mac 分别开启[手动剪藏同步](docs/personal-host.md#手动剪藏)。新构建已内置 [Node 后台同步](docs/personal-host.md#后台同步)，[终端工具](docs/node.md#install-and-pair-the-optional-terminal-tools)按需安装。同一来源只在一处开启。

单台 Mac 可以离线使用。设备直连无需 PersonOS 账号、手机或 iCloud。在线连接器、远程模型与软件更新各自需要网络。预览版 4 需要先手动安装一次后续提供的[可升级版本](docs/releases/mac-updates.md)。

## 当时，我想做成什么？

和小满做一本候鸟相册，背后有两个约定。一个是认清河口的四季，另一个是每个月一起做成一件东西。放大到这一周，能看见挑过的照片。缩回一年，两个约定还在。

![同一个月目标关联两个年目标和一项周目标，图中资料均为虚构。](docs/images/memory.png)

在「记忆」的时间轴上双指缩放，或切换年、月、周、日。用「最新状态」看今天的进展，用「截至当时」看那时已经保存的判断。[时间与关联](docs/local-mac.md#沿时间查看记忆)

按 **⌘ 2** 打开「记忆 → 洞察」。本机能从不同来源找出反复出现的主题。支持中文的系统模型可在设备上解读。使用其他模型时，勾选摘录并确认后才会发送。

## 自己决定接入什么

| 操作 | 数据去向 |
| --- | --- |
| 记录或导入 | 手记和导入的文件保存在[本地资料库](docs/context-store.md)。只读会话索引可以指向原位置的文件。 |
| 连接账号 | 在 [PersonOS Hub](docs/local-mac.md#插件市场) 搜索「账号直连」，安装后选择账号和授权范围。应用运行期间每 15 分钟检查一次近期记录。「文件导入」只读取你提供的导出文件。 |
| 连接本机 Agent | 开启同步后，会导入所选来源的历史和新增对话。首次引导中，勾选「同时安装插件」可为 Codex 或 Claude Code 安装插件。断开连接会停止后续导入。 |
| 查找原件 | 在时间线按 **⌘ F**，按标题、正文、来源或标签搜索本机原件。可按类型筛选，按回车打开选中的记录。无需模型或 API Key。[搜索快捷键](docs/local-mac.md#记录与搜索) |
| 供其他应用使用 | [MCP、A2A 和命令行客户端](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/README.md) 通过 Mac 申请访问。你可以逐条勾选要交出的摘录，再从[授权审计](docs/access-and-devices.md#一次读取)核对决定。撤销会停止后续访问，已交付的副本无法收回。 |

应用锁保护界面。有相同文件权限的其他进程仍能读取文件。尝试新连接器时，建议先用虚构资料。[安全说明](SECURITY.md)

## 从源码构建

在 macOS 26 上安装完整版 Xcode、Python 3.11、Go 1.27.3 或更高版本、Node.js 24 和 npm。首次构建需要联网访问 GitHub、npm、PyPI 和 Go 模块源。请确认终端能找到 `python3.11`、`go`、`node` 和 `npm`。脚本会自动获取 AgentsView。默认使用公开的 Python 包，支持本机文本检索。[向量检索](docs/shared-retrieval.md)需要兼容的扩展。

```sh
git clone --recurse-submodules https://github.com/2049lab/PersonOS.git
cd PersonOS
Scripts/build.sh
open .build/PersonOS.app
```

运行 `Scripts/install.sh --app-only` 安装到当前用户的「应用程序」。要制作自带运行环境的独立安装包，先安装 `uv`，再运行 `Scripts/dmg.sh`。脚本会用临时资料库自测，并将 DMG 与校验文件写到 `.build/releases/`。

### 安装采集器

「连接器」默认打开公开的 PersonOS Hub。点左上角市场名切换市场或添加 Git 和本地来源，也可以拖入 ZIP。安装后再授权。见[使用指南](docs/local-mac.md#插件市场)和[开发指南](https://github.com/2049lab/personos-hub/blob/main/docs/develop.md)。

### 从另一台 Mac 采集会话

用 `Scripts/build-node.sh` 构建[轻量节点](docs/personal-host.md)，运行 `.build/Node/personos` 打开终端面板，也可通过 SSH 使用。Codex、Claude Code、DeepSeek Harness、Hermes、OpenClaw、OpenCode、Gemini CLI 和 Kimi CLI 可分别选择历史范围。文件夹和已有本地连接的文字需单独授权。每轮采集后进程退出。[查看面板动图](docs/images/node-terminal.gif)。

## 项目导航

- [会话记忆](docs/session-memory.md) · [Sayver 持续同步](docs/sayver-sync.md) · [云账号与定时同步](docs/cloud-connectors.md)
- [PersonOS Hub](https://github.com/2049lab/personos-hub) · [连接器规范](docs/connector-protocol.md) · [当前构建的连接器源码](Hub)
- [Mac 客户端](Mac/App) · [iPhone 和小组件](iPhone/README.md) · [Chrome 和 Dia 扩展](https://github.com/2049lab/personos-hub/blob/main/connectors/browser/README.md)
- [Kristal 资料库](docs/context-store.md) · [知识卡片](docs/kristal-local.md) · [时间线与 TiMem](docs/local-mac.md#本机主线)
- [个人主机与轻量节点](docs/personal-host.md) · [设备授权](docs/access-and-devices.md) · [中继服务](Relay/README.md) · [可选自建资料库客户端](Cloud/README.md) · [Apple 同步](AppleSync/README.md)
- [设计](design.md) · [性能测试](docs/performance.md) · [参与贡献](CONTRIBUTING.md)

PersonOS 代码采用 [MIT 许可证](LICENSE)。第三方软件、字体和品牌素材各自保留原有条款，详见[来源和许可说明](docs/credits.md)。
