# PersonOS Node

[中文说明与桌面设置](studio.md) · Preview for macOS 26

Send selected conversations and files from a Mac to your own PersonOS archive. The collector runs on a schedule, exits after each pass and needs no model. The receiving Mac runs an inbox with reads disabled by default. Both tools use the same readers and archive formats as the desktop app.

[![Node dashboard with sample data](images/node-terminal.png)](images/node-terminal.gif)

[Watch the terminal walkthrough](images/node-terminal.gif) · [What leaves the Mac](#what-leaves-the-mac)

## Install and pair

Use the [Mac build prerequisites](../README.md) with full Xcode. The inbox also needs `uv` for the archive runtime. Build the appropriate role on each Mac.

```sh
Scripts/build-node.sh            # Collector in .build/Node
Scripts/build-node.sh --inbox    # Receiver in .build/Inbox
```

Keep the entire output directory together at a stable path. Run `./personos` there or add that directory to your PATH. Update the worker, terminal and resources together. Development builds use ad hoc signing by default. Use `PERSONOS_SIGN_IDENTITY` for consistent signing. Check for pending work before an upgrade and verify Keychain access afterwards.

1. Put both Macs on the same tailnet. The inbox listens on its Tailscale IPv4 address. Keep it awake and signed in. FileVault is recommended for local data protection. Pairing and receiving work even when FileVault is off or its status is unknown. Run `personos doctor` to check the status.
2. Run `personos` on the collector and press Enter. Enter the inbox's private address or full [MagicDNS name](https://tailscale.com/docs/features/magicdns). Use Space to select agents, **t** to choose history per agent, then choose the interval and confirm.
3. On the receiving Mac run `personos`, press **a** and paste the private request within two minutes. Keep it out of shell arguments, logs and issues. The dashboard starts the new login services. Check the destination and last scan on the collector.

Private network access alone cannot authorize a device. Pairing and changes to access may require the signed-in user's Terminal and login Keychain. A desktop host can also approve a session-only node by granting just conversation uploads. The standalone inbox can separately authorize read access. Model access and background memory generation are independent.

### Check the path to the receiving Mac

Run `personos pair host.example.ts.net` with no agent names to connect without enrolling any conversations. You can then enable just manual clips, a folder or an existing local connection. You can also leave all capture sources off and request library read access on the host.

`personos doctor` checks local installation only. In a signed-in session, `personos doctor --link` or `personos doctor --link --json` asks the paired host for its current permissions without sending content. Older hosts can report unknown permissions. An allowed route does not imply content arrived. Use `personos status` to inspect the last pass, pending items and errors. A partial connector scan counts known retries and reports more pages separately. After a destination change, new reports hide counters for the old address until the next scan. Reports written before address tracking have no destination fingerprint.

See the [cross-device behavior and test matrix](cross-device.md) for distinctions between local saves, uploads, host receipts and the views on each client.

### Prefer a config file?

Save this as `~/.config/personos/node.json` on the collector.

```json
{
  "host": "host.example.ts.net",
  "sources": ["codex", "claude"],
  "interval": "5m"
}
```

Run `personos pair` on the collector and `personos accept` on the inbox. For this CLI flow run `personos start` on each Mac after the first pairing. An already enabled inbox temporarily stops and restores its listener when accepting additional devices or changing permissions.

`personos pair host.example.ts.net codex claude hermes=new` creates the file and pairs in one step. The optional JSON equivalent for the Hermes history choice is `"history": {"hermes": "new"}` with `hermes` included in `sources`. Settings contain no credentials. Editing JSON can narrow access. Use the dashboard or explicit commands to grant new sources, history, folders or connections.

## Use the dashboard

Open `personos` locally or use `ssh -t my-mac '~/.local/share/personos/personos'` with your installation path. `personos tui` requires an interactive terminal. Pipes get plain status by default. Set `NO_COLOR=1` to turn off styling.

Start with **Sync status** on Overview. Connection shows the destination and schedule. Active sources shows the current collection scope.

On Sources and Devices, the highlighted panel contains the selectable list. The other panel shows details for the selected entry. Narrow windows stack the two panels. Enter opens a separate action menu. Verify the destination and scope in the review box before confirming.

Use **← →** or Tab to switch views, **↑ ↓** to move and **Enter** to open a selection. **Esc** goes back, **?** shows shortcuts for the current view and **q** quits. Numbers still jump directly to a view.

| View | What to do |
| --- | --- |
| 1 Overview | Check the latest result, queue, host, schedule and active sources. Enter opens Sources. |
| 2 Sources | Select an entry and press Enter to manage it, change history, add a folder or filter the list. Changes require confirmation. |
| 3 Sync | Run a scan, set its interval, manage the login service or run diagnostics. See the last transfer and session request size. |
| 4 Activity | Review the trend and up to 48 local scan summaries, plus events since opening the dashboard. |
| 5 Settings | Edit the local label or host address. |
| Inbox | On Devices, choose a node and press Enter for upload permissions or a pairing request. Activity shows changes per hour. |

The dashboard refreshes local state every 10 seconds, or every 2 seconds while a scan is running. Animations use local state. Opening or refreshing the dashboard never triggers a collection, reads credentials or probes the host. Last transfer describes a past attempt. Eligible files can contain zero, one or many conversations.

## What leaves the Mac

| Source | Content | Limits per scan |
| --- | --- | --- |
| Manual browser clips | Saved content, URL, notes, tags and archived attachment. | Up to 32 clips and 32 MiB per scan, at most 8 MiB per encoded clip. |
| Agent sessions | User and assistant text plus session metadata. A verified prefix lets later requests carry only new turns. | Up to 256 requests and 32 MiB of encoded session JSON. Each complete conversation is limited to 8 MiB of text and 50,000 turns. |
| Selected folders | Full originals of supported new or changed files in 2 MiB chunks. | Up to 256 files and 128 MiB of file content across folders. Each file is at most 64 MiB. |
| Local connections | Approved text snapshots from existing local connections, such as WeChat, imported as documents. | Up to four pages and 8 MiB of encoded requests per connection. Each text body is at most 512 KiB. |

The budgets are independent. `personos status --json` reports **sync.sentBytes** for attempted session requests only. Network traffic also includes framing, replies and probes. A history import can span many scans. These limits do not cap total archive size.

### Manual browser clips

Keep browser capture enabled on both Macs. Install the desktop app with its archive runtime on the collector or set up the developer runtime. Chrome and Dia save into the same local archive. The paired collector handles delivery.

1. On the inbox run `personos devices`, then `personos devices clips <id> on` for the intended device.
2. On the collector run `personos clips enable` to capture future manual saves only. To include earlier manual saves, use `personos clips enable --include-history` instead.
3. Wait for a scan or run `personos sync`. Check `personos clips status --json` and search the inbox with `personos library search --scope web <words>`.

Offline saves retry from the local archive. Automatic visits, bookmarks, chat subscriptions and WeRead imports are excluded. Local deletions do not delete inbox copies. Retries preserve inbox edits and deletions. Stop sending with `personos clips disable`, or revoke the grant with `personos devices clips <id> off` on the inbox. Library read access is separate.

### Agent sessions

Supported IDs are `codex`, `claude`, `dsh` (DeepSeek Harness), `hermes`, `openclaw`, `opencode`, `gemini` (Gemini CLI) and `kimi` (Kimi CLI). Gemini CLI reads `~/.gemini/tmp/<project>/chats/session-*.json` and `.jsonl` files. Kimi CLI reads main session logs under `~/.kimi/sessions` and `~/.kimi-code/sessions`, excluding subagents. Hermes and OpenCode use their default local SQLite databases, `~/.hermes/state.db` and `~/.local/share/opencode/opencode.db`. The desktop parser skips recognized internal sessions, tool output, image bytes and likely credential blocks. Sensitive information in ordinary text can still pass through. Review scope before enabling history.

```sh
personos history hermes new
personos source enable hermes
personos preview
personos source disable hermes
```

**All** includes existing sessions, including archived Codex logs. **New only** takes a baseline and skips later edits to those existing sessions. It preserves work already queued. Pausing a source suspends retries for that source. Use `personos history hermes all` to include earlier sessions.

Pending session snapshots are encrypted locally. Receipts remove only the acknowledged revision. Divergent continuations become separate branches. With only sessions enabled, an empty queue and no changes require no host request. The inbox counts distinct accepted conversation branches. A node counts confirmed source IDs and can also include confirmations for other enabled sources.

### Folders and connections

Both upload types start disabled on the inbox. On the receiver, use `personos devices` to get the device ID. Enable only the needed type with `personos devices files <id> on` or `personos devices connections <id> on`. Replace `on` with `off` to revoke it. Then select the local sources on the collector.

```sh
personos folder add "$HOME/Documents/Notes" --exclude '*.log' --exclude Archive
personos folder list
personos connection enable wechat
```

- Review the folder count, size and destination. The reader skips hidden entries, links, packages, build output and common credential files. File contents may still be sensitive. Select a specific folder with up to 10,000 candidates. A basename exclusion matches at any depth. A path pattern is relative to the root and `**` spans directories.
- Use `personos folder disable <id>`, `enable` or `remove`. Changing the approved directory, its identity or its exclusions requires fresh approval. Offline files are retried from the source. Keep originals until confirmed.
- `personos connection enable wechat` reviews an existing WeChat connection. Use `personos connection disable wechat` to stop it. Only records already synchronized locally and still in scope are eligible. The node does not sign in to the service or upload databases or account credentials. Account or scope changes require renewed approval.
- Removing or disabling a source does not delete archived copies. Deletions on a collector do not propagate to the inbox.

## Operate

| Command | Effect |
| --- | --- |
| `personos memory status` · `personos memory search` | On a primary Mac with [session memory](session-memory.md), inspect L1 and L2 progress or search cited readings locally. |
| `personos doctor` | Check local configuration, installation and access. |
| `personos preview` | Count candidate sessions or files locally. This is an inventory, not an estimate of transfer size. |
| `personos name "Work Mac"` · `personos host host.example.ts.net` | Change the local label or the address for the same paired host. |
| `personos every 30m` | Set an interval of 5 minutes to 24 hours in whole minutes or hours. Reloading an enabled schedule can start a scan. |
| `personos sync` | Ask the loaded login item to scan, including over SSH. Check the last scan time for completion. For a direct pass use `personos-node sync` in the signed-in terminal. |
| `personos start` · `personos stop` | Apply a manually edited schedule or pause while preserving work. |
| `personos forget` | Stop the service and remove its pairing. Pending work becomes unreadable. On an inbox this removes every node's credentials. |

## Switch to another archive or role

Check for zero pending uploads, then run `personos stop`. Keep the entire old `~/Library/Application Support/PersonOS/Node` directory and `~/.config/personos/node.json` together in a private backup outside those paths. Leave the original archive untouched. Run `personos new-profile` on the empty installation before pairing. The new profile selects a separate login Keychain entry. Its `identity` file contains only a random identifier. Keep that file with its queue across upgrades. Installations without it keep their original Keychain entry.

To revert, stop the service, save the new profile and settings separately, restore the old ones and run `personos start`. Never merge queues or copy a pairing between computers. Reconnecting does not transfer the old host's archive or propagate deletions. Verify history separately before retiring that host.

## Verify

```sh
bash Tests/node-config.sh .build/Node/personos
python3 Tests/terminal.py .build/Node/personos
bash Tests/node-agents.sh
PERSONOS_FOLDER_BULK_CHECK=1 bash Tests/run.sh --node-folders
.build/Inbox/Resources/Runtime/Archive/bin/python3.11 -IB Tests/node_connections.py
bash Tests/run.sh --studio
```

The optional `PERSONOS_TEST_TAILNET=1 PERSONOS_STUDIO_BENCH=1 bash Tests/run.sh --studio` checks private binding and reports resource usage, request sizes and loopback latency. It excludes the desktop UI and child processes.


## Read from any paired Mac

Run `personos devices read <device-id> on` on the inbox to grant the signed-in user of one trusted Mac access to all shareable originals and visible excerpts. Programs running as that user can use the CLI. Use `off` to revoke. Existing pairings and new devices start with no read access. The grant does not enable model calls or change AI approvals.

Run `personos library` on either end for a reader. The same commands choose the local archive on the inbox and the authenticated upstream on a node. No public endpoint or file share is needed. The inbox reuses its running service for local queries over authenticated loopback. Its local credential rotates on launch and stays in the login Keychain. When stopped, the owner can still read the same archive directly.

```sh
personos library search --scope web --limit 10 --offset 0 "example" --json
personos library get <id> --json
personos library open <id>
personos library verify <id>
personos library save <id> <new-file>
```

Search defaults to all originals. Original scopes include web, note, session, audio and file. Additional paired views such as media and memory are excerpts only. A file's indexed text may be a preview. Save explicitly to obtain its original bytes. A saved article includes its archived images. Every read checks the current source and visibility rules. Transfers pin one version. A transport interruption retries only the current block, with a finite budget. A denial or version change stops the transfer. The reader keeps no disk cache. Revocation cannot recover already delivered or explicitly saved bytes. Work in the signed-in session with access to the login Keychain.
