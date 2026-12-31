---
title: Import existing records
description: "You can keep a birding log as a single file or import one sighting per row. Separate records make it easier to look up how many egrets you saw on a particular day."
---

You can keep a birding log as a single file or import one sighting per row. Separate records make it easier to look up how many egrets you saw on a particular day.

## Try a two-row CSV

Copy this fictional log into a plain text editor. Save it as `estuary.csv` using UTF-8. The first line contains column names.

```csv
title,time,location,count
Egrets feeding,2025-12-06 07:20:00,Old ferry landing at the estuary,3
Egrets roosting,2025-12-08 17:10:00,Estuary reed beds,5
```

1. Click **导入** (Import) on the timeline or press <kbd>⌘ I</kbd>.
2. Under **资料与记录**, choose **表格** (Table). Click **选择导出资料…**, select the CSV and click **预览** (Preview).
3. On the first import, look for **新增 2** and the titles “Egrets feeding” and “Egrets roosting.” Click **导入 2 项** to save both records.
4. Click “Egrets roosting” in the results. Check that the count is five. You can reopen this batch from **导入 → 导入记录**.

PersonOS keeps every column. Before importing your own log, remove any columns you want to keep out of the library. If the preview shows just the filename, go back and choose **表格**. Dragging the CSV into the window saves the whole file.

## Choose an import method

| What you have | What to select | What gets saved |
| --- | --- | --- |
| A spreadsheet or PDF | 文件 | A copy of the original file |
| A photo library | 相册 → 从照片图库选取 | Only the photos and videos you select |
| Markdown journals | 资料与记录 → 笔记 | One text entry per file |
| An unzipped ChatGPT export | 聊天与通信 → ChatGPT | Text and available voice transcripts from the current branch of each personal chat |

## Find older entries

Look on **December 6 and 8, 2025**, the dates in the sample. You can also press <kbd>⌘ F</kbd> to [search for “egrets”](../search/) across dates. A record with no known date is marked **时间待定**.

Import the same table again and unchanged rows count as **已存在** (Already present). PersonOS doesn’t watch the source file after a one-time import. An edited row can become a new record next time.
