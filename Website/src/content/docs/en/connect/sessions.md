---
title: Connect AI sessions
description: "To revisit last week’s conversation about a birding route, start with the read-only index. To search for a phrase in the conversation or keep a copy after deleting the logs, import the text once or turn on sync."
---

To revisit last week’s conversation about a birding route, start with the read-only index. To search for a phrase in the conversation or keep a copy after deleting the logs, import the text once or turn on sync.

## Browse sessions in place

Go to **设置 → 数据与存储** (Settings → Data and storage). Turn on **本机会话索引** (Local session index) and click **立即更新** (Update now).

Find the session by title or source in the timeline. The index stores details such as the title, source, and time. PersonOS reads the conversation from the original file when you open it. Moving the file can break the preview. Turning off the index removes previews and leaves imported copies and sync settings in place.

## Import once

Open **文件 → 导入资料…** (File → Import) and choose a source. Check the export for sensitive information first.

- **ChatGPT** — Select the unzipped folder containing `conversations.json` or its numbered parts. PersonOS imports visible text and available voice transcripts from the current branch of personal chats. Attachments and other branches stay in the export.
- **Codex, Claude Code, DeepSeek Harness, or OpenClaw** — Select a JSONL session file or directory. Importing the same session again updates the existing record.

A one-time import leaves the folder unmonitored and installs no plugins.

## Sync past and future sessions

1. Choose the local assistant under **连接器 → AI 对话** (Connectors → AI conversations). If you see **重新查找** (Scan again), check that the assistant has saved a session on this Mac, then rescan.
2. Check the destination. Sessions stay on this Mac by default. If you’ve selected this source for [another Mac](../devices/), the text goes to that host.
3. Click **开启同步** (Start sync) or **安装插件并同步** (Install plugin and sync). During first-run setup, you can clear **同时安装插件** to sync Codex or Claude Code without installing the plugin.
4. Wait for **上次同步** (Last sync) to update or click **立即同步** (Sync now). On the Mac where you saved the session, press <kbd>⌘ F</kbd> in the timeline and search for a phrase from the conversation.

PersonOS checks every five minutes by default while running. It catches up when reopened. **断开连接** (Disconnect) stops new imports and keeps saved conversations.

If all three options are unavailable, check **本地 AI 会话** under **访问权限**. An assistant needs [separate permission](../privacy/) to read your library.
