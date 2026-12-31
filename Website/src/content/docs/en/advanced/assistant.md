---
title: Ask AI about your notes
description: "Share two field notes with an assistant, ask it to quote the evidence and check its answer against the originals."
---

How many egrets did you see at the ferry landing and the reed bed? Could some of them have been the same birds? Give your assistant two field notes and ask it to explain what the observations can tell you.

## Save two notes

Unlock PersonOS on your Mac and use your regular library. The [separate library you can build from source](../../develop/build/) doesn’t support AI clients.

Press <kbd>⌘ N</kbd> to write a note and <kbd>⌘ Return</kbd> to save it. Save each entry below separately. If you already wrote the [ferry landing note](../../guide/notes/), just add the second one.

> #birding/estuary Three egrets landed on the mudflats by the old ferry landing at low tide.

> #birding/estuary At high tide this evening, I saw five egrets by the reed bed.

## Connect your assistant

Use Codex or Claude Code on the same Mac. In Preview 4, open **授权 → AI 与设备**. In a source build, open **Settings → AI & Devices**. Turn on **允许本机 AI 申请读取** (Allow local AI to request access).

If you haven’t installed the PersonOS plugin, select your assistant under **插件** (Plugin), click **复制命令** (Copy Command), run the command in Terminal and reopen the chat. In a source build, click **Connect an AI Client** first. Installing the plugin this way doesn’t enable conversation sync. For other clients, use the [MCP setup guide](../../develop/access/).

For this exercise, choose the excerpts yourself. If you enabled **免确认读取** (Read Without Asking) for this assistant, select **逐次确认** (Ask Every Time) and save. End any matching [temporary grant](../../connect/privacy/) as well.

## Ask in the chat

```text
Search only my PersonOS notes for the tag #birding/estuary.
Request at most three notes. How many egrets did I see at the
ferry landing and the reed bed? Were they all different birds?
Use only the excerpts I approve now. Quote the sentence behind
each count. If you can’t tell, explain why and stop searching.
```

Check the requester, purpose, tag and scope on the Mac. If the assistant asks to search all originals, or you didn’t just make a request, click **拒绝** (Deny). This keeps even the existence of matches private.

With multiple results, nothing is selected by default. Click **逐条选** (Select Items) and choose only the two field notes. Use **发送预览** (Preview) to check the text. The title, source, time, type and identifier go with it. Keep **仅这一次** (Just Once), approve and verify with Touch ID.

## Check the answer

With both notes, the assistant should find **three egrets at the ferry landing and five at the reed bed**. Neither note says whether any birds appeared twice. You can’t conclude that you saw eight different egrets.

Open **审计 → 授权记录** in Preview 4 or **Audit → Approvals** in a source build. Expand the request and click **核对摘录** (Verify Excerpt) to check each quote. This works only if the original is still accessible and can reproduce the same excerpt. To see the current notes, press <kbd>⌘ F</kbd> on the timeline and search for the tag.

The assistant may send excerpts to a remote model or keep them in the chat. Revoking access can’t recall copies already shared.
