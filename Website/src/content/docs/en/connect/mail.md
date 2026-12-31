---
title: Save email
description: Import an email file to search the body of a message, or connect Gmail to keep track of new subject lines.
---

Looking for a notice that mentions the “upstairs reading room”? If the phrase is in the message body, import the email file. If it’s in the subject of a recent email, you can also find it by connecting Gmail.

## Keep the message text

1. Export one message as an `.eml` file in your mail app. Put just that file in a new folder called “Bookshelf notices”.
2. In **连接器 → PersonOS Hub**, search for **邮件导出文件** (Mail exports). [Install it](../hub/), click **连接…**, select the folder and approve access.
3. Leave PersonOS running. It checks the top level of the folder every minute. Search your timeline for `upstairs reading room`. Check the sender, recipients, subject, date and message body. Attachments are skipped.

Add more exported messages to the folder as needed. A regular `.mbox` file produces one record per message. Unzip archives first and keep each file at or below 20 MiB. For a single batch, use [Import](../../guide/import/) on the timeline instead of granting ongoing folder access.

## Keep only Gmail subject lines

This option is for people already signed in to the [Google Workspace CLI](https://github.com/googleworkspace/cli) on their Mac. If you don’t use this command-line tool, the file method above is simpler.

1. Install **Gmail** in Hub, click **连接…** and enter the primary email address of the account signed in on this Mac.
2. By default, PersonOS saves the subject and arrival time. To search by sender too, select **同时保存发件人**. Check the preview and click **允许采集**.
3. The first check covers the past seven days in your inbox. After that, PersonOS checks for new arrivals about every 15 minutes while running. Search for a recent subject such as `Bookshelf schedule`.

If a message is missing, check that it reached this account’s inbox. Words from the message body and attachment names won’t match. For other accounts, look up Microsoft 365 or Zoho in the [collector directory](../catalog/).

## Stop syncing

Go to **连接器 → 已安装**, open the collector and click **停止采集**. Saved records remain. To revoke the local tool’s Google account access, do so separately in your Google account.
