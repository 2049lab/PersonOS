---
title: Sync Apple Calendar and Reminders
sidebar:
  label: Calendar and Reminders
description: "Choose calendars and reminder lists on your Mac, check how events and completed tasks appear in PersonOS, and stop syncing individual sources."
---

To see a birding trip alongside that day’s notes, connect just one calendar. Reminders has its own permission. Both are built into the Mac app and start turned off.

## Choose a calendar or list

1. In Calendar on your Mac, create a private calendar called `Birding`. Add an event called “Egrets at the old ferry” for yesterday from 7 to 8 am. To try Reminders, create a test list and add “Count the egrets” with a due date of today.
2. In PersonOS, open **连接器 → 日程与任务** (Connectors → Calendar & Tasks). Choose **Apple 日历与提醒事项** (Calendar & Reminders) and click **连接设置** (Connection Settings). You can also search [Hub](../hub/) for the connector.
3. Click **授权…** (Allow access) beside **日历** (Calendar) or **提醒事项** (Reminders). macOS asks for full access to each separately. PersonOS reads items from your selected calendars and lists and leaves the originals unchanged.
4. **Check the box beside your test calendar or list.** PersonOS checks it immediately. Look for **新增或更新** (Added or updated) or **已检查** (Checked). With no boxes checked, nothing is collected.

## Check the timeline

Press <kbd>⌘ F</kbd> and search for `egrets`. If you added a reminder, mark it complete in Reminders. Return to the connector and click **立即同步** (Sync now) to see the same record change.

| Source | Where to look | What you’ll see |
| --- | --- | --- |
| Apple Calendar | When the event starts | “Egrets at the old ferry” and its start and end times. All-day events are marked **全天**. |
| Apple Reminders | At the due time while open, then the completion time | “Count the egrets” with **待完成** (Open) or **已完成** (Completed) and the corresponding time. |

PersonOS keeps up to 256 characters of each title. It skips notes, participants, and locations. Titles on shared calendars can still contain private details.

## If an item is missing

Keep your Mac and PersonOS unlocked. While running, PersonOS checks about every 15 minutes. It uses your Mac’s local dates for the previous seven days, today, and the next 14 days.

- Events must overlap those dates. Cancelled events are skipped.
- Open reminders need a due date in that range. Completed reminders count from midnight seven days ago through now.
- Each check takes up to 500 events and 500 reminders closest to the current time.

If the buttons are unavailable, turn on **文件与录音** (Files and Audio) under **授权 → 访问权限** in Preview 4. In builds from the current source, open **Settings → [Permissions](../privacy/)**. Check the individual macOS permissions in **System Settings → Privacy & Security**.

## Stop syncing

Uncheck a calendar or list, or click **停止同步** (Stop sync) beside either category. Stopping sync, revoking access, or deleting the original leaves previously saved records in PersonOS.

See the [connector catalog](../catalog/) for other calendars and task apps.
