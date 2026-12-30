# Taskwarrior Done

[简体中文](README.zh-CN.md) · [Permissions](connectors/taskwarrior-done/connector.json) · [Worker](connectors/taskwarrior-done/collect.py) · [Publisher](shared/publish.py)

Bring completed tasks into your PersonOS timeline from one selected Taskwarrior JSON export. The collector needs no Taskwarrior installation, network or account. Try the [fictional data](fixtures/taskwarrior-done/) in a blank Mac library.

## Install and connect

1. In **Connectors → PersonOS Hub → Manage markets → Choose local directory**, select this directory containing `index.json`. Click **Add market**. Switch to that market and search for `taskwarrior-done` under **File imports**.
2. Choose **＋ → Details**. Review what gets read and saved, the version, digest, `local-client` and `selected-files`. Python has your user permissions. Inspect both code files above, then choose **Trust and install**. File access still requires a separate grant.
3. Copy [input.json](fixtures/taskwarrior-done/input.json) to Documents as `tasks.json`. Under **Installed → Taskwarrior Done → Connect**, select the copy, leave the account label blank and allow collection.
4. Search for **Repair the bike light**. The example uses UTC completion dates in April 2026. Pending tasks and annotations stay out.

With a ZIP alone, drag it into Connectors or choose **Local install**. ZIPs show a generic scope. The local market index carries the [custom preview](connectors/taskwarrior-done/disclosure.json). Switching installation sources requires uninstalling first.

## Check changes

The running app checks the file every minute. Replace the contents of the same `tasks.json` with each export below. Wait for the sync status to change between steps.

| Export | Expected result |
| --- | --- |
| [First](fixtures/taskwarrior-done/input.json) | Three additions. Replaying writes zero |
| [Invalid](fixtures/taskwarrior-done/invalid.json) | One bad date rejects the batch. Three remain |
| [Pending only](fixtures/taskwarrior-done/empty.json) | No completions. Three remain |
| [Edited](fixtures/taskwarrior-done/updated.json) | Brake check added, bike light edited, battery unchanged. The reopened route stays in history. Four total |

**Stop collecting** revokes the grant. Uninstall also removes the code. Both retain saved records. Removing the market alone stops update checks and leaves collection active. Update from the same market or choose a newer ZIP manually. Reconnect with the same file and account label.

## Use your own export

Use a UTF-8 JSON array in a regular file up to 8 MiB with at most 10,000 completed tasks. Each completion requires `uuid`, `status`, `description` and UTC `end` (`YYYYMMDDTHHMMSSZ`). The project is optional. Source, account label and UUID determine identity. A duplicate completed UUID or invalid completion rejects the batch. Each output file holds up to 2,000 records.

[Build, verify and pack](../../Tests/community/README.md) · [MIT license](LICENSE)
