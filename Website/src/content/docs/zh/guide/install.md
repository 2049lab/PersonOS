---
title: 安装与首次启动
description: "只用一台 Mac 就能写手记、导入文件和搜索原文。首次使用无需注册账号、连接手机或配置模型。"
---

只用一台 Mac 就能写手记、导入文件和搜索原文。首次使用无需注册账号、连接手机或配置模型。

## 确认 Mac 可以运行

点苹果菜单里的「关于本机」，查看芯片和系统版本。预览版适用于搭载 **Apple 芯片**、运行 **macOS 26 或更高版本** 的 Mac。

PersonOS 需要使用触控 ID 解锁。如果还没录入指纹，先到「系统设置 → [触控 ID 与密码](https://support.apple.com/zh-cn/guide/mac-help/mchl16fbf90a/mac)」添加指纹。

如果装过预览版或常规开发版，请先退出旧版并[备份资料库](../backup/)。这两个版本默认共用资料库。

## 安装 Mac 应用

下面以 [Mac 预览版 4](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) 为例。安装包已签名并通过 Apple 公证。

1. 下载 [Mac 安装包](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg) 和 [SHA-256 校验文件](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg.sha256)，放在同一文件夹。
2. 打开「终端」，进入这个文件夹。如果文件都在「下载」里，可先运行 `cd ~/Downloads`。再运行下面的命令校验安装包。

   ```sh
   shasum -a 256 -c PersonOS-0.2.0-preview.4-arm64.dmg.sha256
   ```

3. 看到文件名后显示 `OK`，打开 DMG，把 PersonOS 拖到「应用程序」。推出磁盘映像，再从「应用程序」打开 PersonOS。如果校验失败，请先从发布页重新下载两个文件。

习惯用 Homebrew 的话，也可以直接运行 `brew install 2049lab/tap/personos` 安装当前公开版本。两种方式选一种即可。

## 进入时间线

用触控 ID 解锁。首次介绍里的示例不会写入资料库。可以点「跳过介绍」，也可以看完后点「进入时间线」。以后从菜单「PersonOS → 重新体验 PersonOS」重看。

如果取消了验证，点「使用触控 ID 解锁」重试。若触控 ID 已锁定，先用密码解锁 Mac，再回到 PersonOS。

看到「时间线」后，按 <kbd>⌘ N</kbd>，就能[写下第一篇手记](../notes/)。
