---
title: Common questions
description: Find a missing record, check why a collector stopped updating or help an assistant request a note.
---

## Do I need an account or an AI model?

You can write notes, import files, search originals and organize projects by hand without a PersonOS account or an AI model. Services such as Gmail require their own accounts. [Try a two-row sample file](../import/) to get started.

## I installed a collector. Why is the timeline empty?

1. Open it under **连接器 → 已安装**. If you still see **连接…**, choose an account, folder or list and approve collection.
2. Check **最近同步** (Last sync). If it hasn’t run yet, keep PersonOS open and unlocked. Click **立即同步** (Sync now) if available.
3. If it ran and found nothing new, [check what it reads](../../connect/catalog/). For example, Apple Calendar needs a selected calendar. A Chrome bookmark export only changes when you export it again.
4. If records were saved, switch the timeline to **全部类型** (All types) and search across dates for part of a title.

## Why isn’t today’s import under today’s date?

The timeline uses the date of the event when available. A spreadsheet from last week will appear under last week. Open **导入 → 导入记录** to find the batch or [search the timeline](../search/). Records with no reliable date show **时间待定**.

## Why can’t I find a WeChat message?

Check whether the message appears in WeFlow, then open [WeChat connection settings](../../connect/weflow/). Manual imports and automatic sync each have their own **查看消息** (View messages) button. Use the one for the method you chose.

## Why can I open a chat but not search its text?

The local session index keeps titles, sources and timestamps. PersonOS loads the conversation from the original file when you open it. To search the text, [import the session](../../connect/sessions/) or enable sync for that assistant.

## I synced my chats. Why can’t my assistant read my notes?

Saving conversations and sharing notes require separate permissions. Enable **允许本机 AI 申请读取**, then [ask for two notes](../../advanced/assistant/). Check the excerpts on the Mac before approving this request. If it expires, ask again.

## Does stopping collection delete earlier records?

No. Stopping a collector ends further reads from that source. Saved entries remain in your library. Revoking [AI access](../../connect/privacy/) cannot recall excerpts you’ve already sent. You can restore an accidentally deleted note from **最近删除** (Recently Deleted) for 30 days.

## Still need help?

[Report an issue](https://github.com/2049lab/PersonOS/issues/new/choose) with your macOS version, PersonOS version, steps, expected result and what you saw. Use fictional data. Remove email addresses, private paths, keys, pairing codes and message text. To report a possible privacy leak or unauthorized read, use the [private reporting instructions](https://github.com/2049lab/PersonOS/blob/main/SECURITY.md).
