---
title: Privacy and access
description: "You can save an AI conversation without giving the assistant access to your notes. When you do want help, you can share just one entry, such as a note about three egrets at the estuary."
---

You can save an AI conversation without giving the assistant access to your notes. When you do want help, you can share just one entry, such as a note about three egrets at the estuary.

## Choose what PersonOS can read

In Preview 4, open **授权** (Access) in the Mac sidebar. In builds from the current source, open Settings. There are two places to check.

- **访问权限** (Permissions) controls browser access, local AI sessions, photos and videos, files and recordings, and external analysis. Turning off **本地 AI 会话** pauses indexing, imports, and sync. Saved records remain.
- **AI 与设备** (AI and devices) controls requests from other apps. Check **允许本机 AI 申请读取** to let a connected assistant request excerpts. You can leave this off if you only want to [import conversations](../sessions/).

## Approve one request

1. Ask a [connected assistant](../../develop/access/) to find notes in PersonOS that mention “egrets.” When the request appears, check the caller, purpose, and search scope against what you just asked for. Callers can supply their own names and purposes. Choose **拒绝** (Deny) for unexpected requests.
2. With multiple matches, nothing is selected by default. Use **逐条选** (Choose individually) for grouped results. Select just the note you want and open **发送预览** (Preview). The recipient also gets the title, source, time, type, and identifier.
3. Keep **仅这一次** (Just once), approve, and verify with Touch ID. For a single match, click **允许这 1 条** (Allow this one). If the request expires, ask the assistant to try again.

## Review or revoke access

Open **审计** (Audit) and press <kbd>⌘ F</kbd> to find the caller. In Preview 4, **授权记录** lists decisions, while **访问记录** shows actions such as data collection. An approval records your decision. It can’t confirm whether the caller received the excerpts.

- **Time-limited access** lets the same credential repeat the same request for unchanged excerpts you selected. Click **结束授权** under **AI 与设备 → AI 专用凭据** to end it.
- **免确认读取** (Read without confirmation) lets a verified Codex or Claude Code app read selected categories, including new entries. Select the app, choose **逐次确认** (Ask every time), and save to restore prompts.

Revoking access can’t recall copies already shared. The app lock protects the PersonOS interface. Other programs with the same file permissions may still read files on your Mac.
