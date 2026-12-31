---
title: Sync a local folder
description: Save new and edited documents, images and code automatically, or import a folder just once.
---

If you keep adding notes and photos to the same garden folder, connect it once. PersonOS copies supported files into its library on this Mac. As you add or edit files in the original folder, PersonOS updates its copies.

Only want what’s there today? In the timeline, choose **导入 → 文件夹** (Import → Folder). Select the folder, click **预览** (Preview), review the list and click **导入** (Import). After this [one-time import](../../guide/import/), PersonOS stops reading the folder.

## Try it with one file

1. In Documents on your Mac, create a folder called `Balcony garden`. Save a plain text file named `Tomato seeds.txt` in it with the line “I planted six seeds in a tray today.”
2. In **连接器** (Connectors), search for **本地文件夹** (Local Folders). Open **连接设置** (Connection Settings), click **添加文件夹…** (Add Folder) and choose `Balcony garden`.
3. Check the path in the dialog. **PersonOS includes subfolders.** Move any private files outside the folder first. Click **连接并同步** (Connect and Sync).
4. Once the panel says it checked one file, [search the timeline](../../guide/search/) for `Tomato seeds`. Open the result and check the file name and contents.

Add “Two seedlings sprouted” to the original file, save it and try searching for `sprouted`. While running, PersonOS watches for changes and checks the folder again every five minutes. You can also click **立即同步** (Sync Now) next to the folder.

## If a file is missing

- **Check the file itself.** It needs to be downloaded to your Mac and have some content. Automatic sync supports common documents, images and code, including TXT, Markdown, PDF, Word, JPEG, PNG and Python files. It skips hidden files, links, app bundles and some common password files. File names alone can’t identify all private content.
- **Check the size.** The limit is 64 MiB per file. If more than 10,000 files qualify, select a smaller subfolder. For a larger PDF, **导入 → 文件** (Import → File) accepts individual files up to 200 MiB.
- **Try the file name.** PersonOS saves the whole file, but search may only cover the beginning of a long text file or PDF.

## Pause or disconnect

In Local Folders, turn off **自动同步** (Auto Sync) for that folder to pause it. If the controls are disabled, check **文件与录音** (Files and Audio) under [Permissions](../privacy/).

To remove access to the folder, click **断开** (Disconnect) and confirm. Copies already in the library stay there even if you disconnect or delete the original files.
