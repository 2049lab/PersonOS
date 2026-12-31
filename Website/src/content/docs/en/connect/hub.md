---
title: Add a connector from Hub
sidebar:
  label: Add a connector
description: "Open 连接器 (Connectors) in the Mac sidebar to browse PersonOS Hub. To try a connector without linking an online account, start with a file of bookmarks exported from Chrome."
---

Open **连接器** (Connectors) in the Mac sidebar to browse PersonOS Hub. To try a connector without linking an online account, start with a file of bookmarks exported from Chrome.

![PersonOS Hub shows the Discover tab, a search field, a category menu, and an Installed tab](../../../../../../docs/images/plugin-market.png)

## Choose how to connect

Compare [what each collector reads and saves](../catalog/) before installing it on your Mac.

In **发现** (Discover), press <kbd>⌘ F</kbd> and search for an app or a term below. One app may offer several options. For example, you can keep up with a Slack channel through your account and import older messages from a file.

| Search term | Use it for | How updates work |
| --- | --- | --- |
| 文件导入 | An export of bookmarks or chats | Export again to include new records. |
| 本地直连 | Local apps such as Apple Notes or Obsidian | The connector checks the folders or vault you allow. |
| 账号直连 | Online calendars, tasks, and other services | The connector queries the service within the scope you grant. |

## Import Chrome bookmarks

1. In Chrome’s bookmark manager, open the menu and choose **Export bookmarks**. Save the HTML file and review which bookmarks it contains.
2. Search Hub for `Chrome` and open **Chrome 导入** under **文件导入**. Expand **版本与来源** (Version and source) to check the source and permissions. Python plugins run with your macOS user permissions. Only install plugins you trust.
3. Click **安装** (Install), then **连接… → 选择导出文件…** (Connect → Choose export). Select the HTML file and click **允许采集** (Allow collection).
4. Check **最近同步** (Last sync) in the connector details. Look for a bookmark’s title and URL on the date you added it.

The connector checks the selected file every minute. Export to the same path to add new bookmarks. It imports dated HTTP and HTTPS bookmarks and strips query strings and fragments from links. To save the contents of a page, [clip it in Chrome](../browser/).

## Manage installed connectors

Open **已安装** (Installed). If records haven’t appeared, check whether the connector still needs you to click **连接…**, then review the last sync message. For file imports, make sure **文件与录音** (Files and recordings) is on in [Permissions](../privacy/).

Most account connectors check every 15 minutes while PersonOS is running. How far back they can look varies by service.

**停止采集** (Stop collection) keeps saved records. After changing plugin versions, grant access again. To revoke access at the service itself, use that service’s account settings.
