---
title: 配对 iPhone
description: 从源码构建 iPhone 和 Mac 客户端，在局域网内配对，确认同步了哪些手记和附件。
---

iPhone 可以单独写手记。与 Mac 配对后，新手记的文字默认双向同步。局域网直连无需 PersonOS 账号或 iCloud。

## 准备两个客户端

[预览版 4](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) 提供 Mac 应用和 Chrome 扩展。以下步骤使用从当前主分支构建的 Mac 和 iPhone 应用。

先[构建 Mac 应用](../../develop/build/)。配对时使用常规开发版，独立资料库体验版不支持跨设备同步。iPhone 端需要 iOS 18 或更新版本。准备 Xcode 27 和 XcodeGen 2.45，在仓库根目录运行以下命令。

```sh
bash Scripts/prepare-hub.sh
cd iPhone
xcodegen generate
open PersonOS.xcodeproj
```

按 [iPhone 构建指南](https://github.com/2049lab/PersonOS/blob/main/iPhone/README.md#真机签名)在本机配置签名团队，选择自己的 iPhone 运行应用。

## 在局域网配对

1. 让两台设备接入同一局域网。Mac 打开「设置 → AI 与设备 → 配对 iPhone」，完成身份验证。
2. 在 iPhone 的「记录」页点左上角的筛选按钮，打开「设备与设置 → 连接 Mac」。允许使用相机和本地网络。
3. 在两分钟内扫描 Mac 上的二维码。仅用自己的手机扫码。二维码过期后，在 Mac 上重新开始配对。
4. 在 iPhone 写下「旧渡口，上午七点退潮」，保存后在 Mac 时间线搜索 `退潮`，确认能打开原文。

## 哪些内容会同步

文字同步不含附件。想保留一条仅自己在手机上能看到的手记，在发送前选「＋ → 仅存到此 iPhone」。也可以在「设备与设置」关闭「自动同步手记」。暂停期间新建的本机手记不会自动补传。

应用锁定时，手记文字仍可能同步。浏览 Mac 上的其他记录或[审批读取申请](../privacy/)时，请先解锁 Mac 上的 PersonOS。

已同步手记的删除和恢复会传到另一端。若要停止连接，请在 Mac 的「AI 与设备」中选「解除配对」。只在离线手机上解除配对时，还需在 Mac 上撤销连接。
