---
title: Connect your notes
description: "Bring recent notes from an Obsidian vault, an Apple Notes folder, or a Bear tag into your timeline. Check what gets saved and how to stop collection."
---

Write “Three egrets landed at the old ferry after low tide” in Obsidian and find it in that day’s timeline. You can also connect one Apple Notes folder or Bear tag.

## Try a small Obsidian vault

1. In an empty Obsidian vault, save the sentence above as `Birding/Old ferry.md`. **Access covers all visible Markdown notes in the vault**, including folders excluded from Obsidian search. Keep private notes in a separate vault.
2. In [PersonOS Hub](../hub/), open **连接器 → 发现** (Connectors → Discover) and search for `Obsidian`. Check the source and permissions, click **安装** (Install), then **连接…** (Connect).
3. Click **选择目录…** (Choose Folder). Select the vault’s top-level folder, which contains the hidden `.obsidian` directory. Click **允许采集** (Allow Collection).
4. Once **最近同步** (Last sync) reports new items, press <kbd>⌘ F</kbd> in the timeline and search for `egrets`. Look for **Birding/Old ferry** on the file’s modification date. Tags, tasks, and internal links are preserved. Attachment files stay in the vault.

While running, PersonOS checks about once a minute and takes up to 100 of the most recently modified notes. If a note is missing, make sure it’s downloaded to this Mac, encoded as UTF-8, and no larger than 256 KiB. Editing in place updates the record. Renaming or moving the file can create another one.

## Connect Apple Notes or Bear

Find the app in Hub, install its connector, and click **连接…**. Enter the scope below and click **允许采集**. Both connectors check about every 15 minutes and use each note’s modification time. They save up to 32 KiB of text per note and skip attachment files.

| App | Try this | What gets saved |
| --- | --- | --- |
| Apple Notes (Apple 备忘录) | Write a note in a private folder named `Estuary log`. Enter the exact folder name and allow Automation. | Up to 50 recent notes in plain text, titled by their first line. Subfolders, shared notes, and locked notes are skipped. |
| Bear | Add `#estuary` to a note and enter that tag in PersonOS. | Titles and Markdown from private notes matching that exact tag in the first 30 results. The subtag `#estuary/egrets` alone won’t match. |

macOS grants Automation access to the entire Notes app. Duplicate folder names or more than 2,000 notes in a folder stop the check. Recreating a folder under the same name directs future checks to the new folder.

Bear requires version 2.8 or later at `/Applications/Bear.app`.

## Check permissions or stop collection

If none of the plugins can save notes, check **访问权限 → 文件与录音** (Permissions → Files and Audio). Open [Permissions](../privacy/) from **授权** in Preview 4 or **Settings** in builds from the current source.

Under **连接器 → 已安装** (Connectors → Installed), open the plugin and click **停止采集**. Stopping collection or deleting a source note leaves saved copies in PersonOS. To revoke Automation for Apple Notes, open **System Settings → Privacy & Security → Automation**.

See the [connector catalog](../catalog/) for other note apps and file imports.
