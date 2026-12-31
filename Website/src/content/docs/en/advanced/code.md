---
title: Review a code change
description: "Match a local Git commit to an assistant conversation, recover the reason for the change and check whether it merged."
---

Last week you changed a birding app’s export feature. Why did the CSV need to keep an empty notes column? Did the fix merge? This example uses a fictional project called `Riverwatch`. Substitute your repository name and a phrase from a recent commit.

## Choose a source

Search for `GitHub` in **连接器 → PersonOS Hub** (Connectors → PersonOS Hub). The page groups several collectors. Each has its own permissions.

| What you want to find | Collector |
| --- | --- |
| Local commits, including work you haven’t pushed | **本地提交** (Local commits), also called Git Activity. Requires local Git and works without a GitHub account |
| Issues and pull requests you opened or were assigned | **Issue 和 PR** (Issues and pull requests). Connect your GitHub account separately |
| Threads you participated in or where someone mentioned you | **参与或被提及的通知** (Participation and mentions). A notification alone doesn’t show you reviewed the code |

Start with Local commits for work on this Mac. The [connector catalog](../../connect/catalog/) lists other sources.

## Limit collection to one project

1. Under **本地提交**, click **安装** (Install), then **连接… → 选择仓库…** (Connect → Choose Repositories). Select the `Riverwatch` root with its own `.git` directory. Avoid the parent folder, shallow clones and linked worktrees.
2. Enter the **author email** used on the commit. You can enter up to five addresses separated by commas. Check that you’re comfortable saving commit subjects from this repository, then click **允许采集** (Allow Collection).
3. Under Local commits, check how many records PersonOS examined, added or updated. While running, the app checks roughly every 15 minutes. Each pass takes up to 100 matching commits per repository from the last 30 days.

If you see no matches, check the author email and date. Make sure **文件与录音** (Files and Audio) is on under [Permissions](../../connect/privacy/). Records include the repository name, commit subject, full commit ID (SHA), author timestamp and available change counts. Source code, patches and changed filenames stay out of the record.

## Recover the reason

If you [already synced the conversation](../../connect/sessions/), skip the import. Otherwise, enable **本地 AI 会话** (Local AI Chats) under Permissions. Choose Codex or Claude Code under **文件 → 导入资料…** (File → Import) and select just the JSONL file for this discussion. The read-only index supports title and source searches. To find a phrase in a message, import the conversation text first.

Press <kbd>⌘ F</kbd> on the timeline and search for `empty notes`. Choose **文件** (File), open “Riverwatch · Keep the empty notes column in CSV exports” and check the SHA and time. Switch to **AI 会话** (AI Chat) and look for the explanation, such as “Dropping the empty notes column shifts the count into the wrong column.”

## Check whether it merged

To check progress on GitHub, install **Issue 和 PR** and click **连接…** (Connect). Use a dedicated fine-grained token limited to the relevant repositories. Each scan collects up to 100 of the most recently updated items and up to 4,096 characters of each description. It skips comments and code diffs. Follow the GitHub link in the record to check whether the pull request merged. A closed PR can also have been declined.

Add the result to your [weekly review](../review/). For example, “Committed a fix to keep the empty notes column so the count stays in place. Still need to check the merge and regression test results.”
