---
title: Clip web pages
description: "Save a passage with its source, a full article, or a screenshot to PersonOS on this Mac. You can clip a page you already have open while offline. You don’t need an account or another device."
---

Save a passage with its source, a full article, or a screenshot to PersonOS on this Mac. You can clip a page you already have open while offline. You don’t need an account or another device.

## Install the Chrome extension

Use [PersonOS Preview 4 for Mac, build 24](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) with Chrome 116 or later. The Mac app is in Simplified Chinese. The extension follows Chrome’s language.

1. Open PersonOS from Applications and unlock it. Go to **连接器 → 浏览器剪藏 → 连接设置** (Connectors → Browser clips → Connection settings). Allow browser access and click **安装到 Chrome**. This registers the local connector. You can close the store tab if it fails to load.
2. Download [Chrome extension 0.5.3](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-Chrome-Extension-0.5.3.zip) and unzip it into a folder you’ll keep.
3. Open `chrome://extensions`, turn on **Developer mode**, and click **Load unpacked**. Select the folder containing `manifest.json`. You’ll need to update this copy manually.

## Save a passage

1. Select text on a regular web page and click PersonOS in the Chrome toolbar. If the side panel is already open, refresh the preview.
2. Open **More** and check for **Connected**. Choose **Save selection only**. By default, the extension saves the full page.
3. Add a note such as “Check the estuary at low tide.” Click **Save** or press <kbd>⌘ Return</kbd>, then click **View in PersonOS** to check the passage and its source.

For a chart, use **More → Capture visible area**. Check the screenshot for private details before saving. Article previews can load images from their original sites. If you decline temporary access to save images offline, the clip keeps available links.

## Find a clip or reconnect

**Clip history** searches your last 50 clips. To find older ones, press <kbd>⌘ F</kbd> in the Mac timeline and search for the article title. Pairing two Macs in Preview 4 leaves browser clips on the Mac where you saved them.

If the panel can’t connect, check [browser access](../privacy/) on the Mac. Reload the extension in Chrome, then close and reopen the panel. Version 0.5.3 doesn’t log ordinary browsing. Automatic saving for new bookmarks and conversations on supported sites requires separate permission.
