<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/personos-dark.svg">
    <img src="docs/images/personos-light.svg" width="304" alt="PersonOS">
  </picture>
</p>

<p align="center">
  <strong>一条留在自己 Mac 上的时间线。</strong><br>
  把手记、录音、网页摘录和 AI 对话放回发生的那一天。
</p>

<p align="center">
  <a href="README.md">English</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.1">下载 Mac 版</a> &nbsp;·&nbsp;
  <a href="#从源码构建">从源码构建</a> &nbsp;·&nbsp;
  <a href="CONTRIBUTING.md">参与贡献</a> &nbsp;·&nbsp;
  <a href="LICENSE">MIT</a>
</p>

![PersonOS 的一天，同一条时间线上的田野录音、手记和对话。图中资料均为虚构。](docs/images/timeline.png)

你记得渡轮靠岸时的声音，却想不起录音叫什么。搜到在码头写的那篇手记，回到那一天，就能听到同一个下午的录音。

每条记录都能回到原文件或原对话。换一个助手，过去的记录还在。不用注册 PersonOS 账号，也不用配置模型，就可以在本机写手记、浏览和搜索。

## 体验 Mac 预览版

**需要 Apple 芯片、macOS 26 或更高版本，开启文件保险箱（FileVault）并录入触控 ID。** 当前界面为简体中文。

1. 下载 [DMG](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.1/PersonOS-0.2.0-7-macOS-arm64.dmg) 和 [SHA-256 校验文件](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.1/PersonOS-0.2.0-7-macOS-arm64.dmg.sha256)。把 PersonOS 拖到「应用程序」。
2. 打开应用，用触控 ID 解锁。点「进入时间线」，可以先跳过连接本机 Agent。
3. 按 **⌥ 空格** 写一句手记，加上 `#田野/海岸` 这样的标签。按 **⌘ Return** 保存，再回到主窗口按 **⌘ F** 搜索。

本版使用临时签名，**尚未通过 Apple 公证**。如果系统拦截，请先核对下载来源和校验值，确认可信后再参照 [Apple 的说明](https://support.apple.com/zh-cn/102445) 操作。已有开发版的用户请先备份资料、退出应用，再原位替换。两个版本共用资料目录。此版本提供小组件快捷入口，iCloud 和小组件共享数据需要单独签名的构建。

## 自己决定接入什么

| 操作 | 数据去向 |
| --- | --- |
| 记录或导入 | 手记和导入的文件保存在[本地资料库](docs/context-store.md)。只读会话索引可以指向原位置的文件。 |
| 连接本机 Agent | 开启同步后，所选来源的历史和新增对话都会被导入。断开连接会停止后续导入。 |
| 提问 | 按 **⌘ K** 提问。在「设置 → 模型与回复」切换模型或本机 Agent。相关资料摘录可能发给所选服务。[模型设置](docs/local-mac.md#浮窗与模型) |
| 供其他应用使用 | [MCP、A2A 和命令行客户端](Connectors/README.md) 通过 Mac 申请访问。你可以检查范围、限时授权、查看访问记录。 |

应用锁保护界面。有相同文件权限的其他进程仍能读取文件。尝试新连接器时，建议先用虚构资料。[安全说明](SECURITY.md)

## 从源码构建

在 macOS 26 上安装完整版 Xcode、Python 3.11、Go 1.27.3 或更高版本、Node.js 24 和 npm。首次构建会下载固定版本的依赖并准备本地 Python 环境。

```sh
git clone https://github.com/2049lab/PersonOS.git
cd PersonOS
Scripts/build.sh
open .build/PersonOS.app
```

运行 `Scripts/install.sh --app-only` 安装到当前用户的「应用程序」。要制作自带运行环境的独立安装包，先安装 `uv`，再运行 `Scripts/dmg.sh`。脚本会用临时资料库自测，并将 DMG 与校验文件写到 `.build/releases/`。

## 项目导航

- [Mac 客户端](Mac/App) · [iPhone 和小组件](iPhone/README.md) · [Chrome 和 Dia 扩展](Browser/README.md)
- [Kristal 资料库](docs/context-store.md) · [知识卡片](docs/kristal-local.md) · [时间线与 TiMem](docs/local-mac.md#本机主线)
- [设备授权](docs/access-and-devices.md) · [中继服务](Relay/README.md) · [云端](Cloud/README.md) · [Apple 同步](AppleSync/README.md)
- [设计](design.md) · [性能测试](docs/performance.md) · [参与贡献](CONTRIBUTING.md)

PersonOS 代码采用 [MIT 许可证](LICENSE)。第三方软件、字体和品牌素材各自保留原有条款，详见[来源和许可说明](docs/credits.md)。
