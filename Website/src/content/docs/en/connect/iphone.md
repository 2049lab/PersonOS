---
title: Pair an iPhone
description: Build both clients from source, pair them over a local network and check which notes and attachments sync.
---

You can write notes on an iPhone alone. Once paired with your Mac, the text of new notes syncs both ways by default. Local pairing requires neither iCloud nor a PersonOS account.

## Prepare both apps

[Preview 4](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) ships the Mac app and Chrome extension. This guide uses Mac and iPhone apps built from the current main branch.

[Build the regular Mac app](../../develop/build/). The separate-library test app disables device sync. For iPhone, use iOS 18 or later, Xcode 27 and XcodeGen 2.45. From the repository root, run these commands.

```sh
bash Scripts/prepare-hub.sh
cd iPhone
xcodegen generate
open PersonOS.xcodeproj
```

Follow the [device signing instructions](https://github.com/2049lab/PersonOS/blob/main/iPhone/README.md#真机签名) to configure a signing team locally. Select your iPhone in Xcode and run the app.

## Pair over the local network

1. Connect both devices to the same local network. On Mac, open **设置 → AI 与设备** (Settings → AI and devices), click **配对 iPhone** and authenticate.
2. On the iPhone **记录** (Records) screen, open the filter menu at the top left. Choose **设备与设置 → 连接 Mac** (Devices and settings → Connect Mac). Allow camera and local network access.
3. Use your own iPhone to scan the QR code on the Mac within two minutes. If it expires, restart pairing from the Mac.
4. Save “Low tide at the ferry at seven” on the phone. Search the Mac timeline for `low tide` and open the note.

## Control what syncs

Text sync excludes attachments. For a local note, select **＋ → 仅存到此 iPhone** (Only on this iPhone) before saving. You can pause **自动同步手记** (Automatic note sync) in **设备与设置**. Notes created on the phone during a pause stay local when sync resumes.

Text can sync while the apps are locked. Unlock PersonOS on your Mac to browse other records or [approve requests](../privacy/).

Deleting or restoring a synced note affects both devices. To unpair, select **解除配对** in the Mac’s **AI 与设备** settings. If you unpair on an offline phone, also revoke the connection on the Mac.
