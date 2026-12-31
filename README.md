<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/personos-dark.svg">
    <img src="docs/images/personos-light.svg" width="304" alt="PersonOS">
  </picture>
</p>

<p align="center">
  <strong>Your personal context, on your Mac.</strong><br>
  See your notes, recordings, web clips and AI conversations on one timeline.
</p>

<p align="center">
  <a href="README.zh-CN.md">简体中文</a> &nbsp;·&nbsp;
  <a href="https://2049lab.github.io/PersonOS/en/">Documentation</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4">Mac &amp; Chrome downloads</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4">Film</a> &nbsp;·&nbsp;
  <a href="#build-from-source">Build</a> &nbsp;·&nbsp;
  <a href="#your-first-contribution">Contribute</a> &nbsp;·&nbsp;
  <a href="LICENSE">MIT</a>
</p>

<p align="center">
  <code>brew install 2049lab/tap/personos</code>
</p>

<p align="center">
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4"><img src="docs/images/stargazing.jpg" alt="A mother and daughter looking up at the night sky" width="49%"></a>
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4"><img src="docs/images/classroom.jpg" alt="A student reaching up toward a projected star" width="49%"></a>
</p>

<p align="center">
  <a href="https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.2/PersonOS-Starlight.mp4"><strong>▶ Starlight &nbsp;·&nbsp; 80 seconds &nbsp;·&nbsp; English subtitles</strong></a> &nbsp;·&nbsp; <a href="docs/film.md">About the film</a>
</p>

“Miss, can stars be late too?”

A teacher finds a note from her class chat, an article about starlight and a photo of her daughter pointing at the sky. She shares just the opening line of her lesson with the classroom app. The photo stays private.

Search for a passage in PersonOS and see what else you saved that day. You control which excerpts other apps can read and keep your history when you switch assistants. Writing, browsing and searching work without a model or a PersonOS account.

![Notes, a web clip and a conversation about photographing birds on the same day. All entries are fictional.](docs/images/timeline.png)

## Try the Mac preview

**Apple silicon · macOS 26 or later · Touch ID enrolled.** FileVault is optional. The interface is currently in Simplified Chinese.

Preview 4 is signed with Developer ID and notarized by Apple. Preview and development builds share a library. Back up your data and quit the app before replacing your existing copy.

1. Download the [disk image](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg) and its [SHA-256 checksum](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg.sha256). Verify the download, then drag PersonOS to Applications.
2. Open the app and unlock with Touch ID. Follow the walkthrough to plan a weekend trip and find your saved itinerary, or click **跳过介绍** to skip it. Choose **进入时间线** to start without connecting an account.
3. Press **⌘ N** in the main window to write a note. Add a tag like `#fieldwork/coast`. Save with **⌘ Return**, then press **⌘ F** on the timeline and search for the tag.

In builds from this branch, **⌥ Space** opens search by default. To start with a note, turn on **在快捷浮窗中显示记录** in **设置 → 通用 → 快捷浮窗**. You can also change the shortcut there.

To verify the disk image, run this in the folder containing both downloads.

```sh
shasum -a 256 -c PersonOS-0.2.0-preview.4-arm64.dmg.sha256
```

**Chrome extension 0.5.3** requires Chrome 116 or later. With the Mac app above (Build 24), follow the [setup instructions for the extension ZIP](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4). Manual installation requires Developer mode. The source archives for this release omit some connector and sync changes in the signed app.

The preview includes widget shortcuts. iCloud and shared widget data require a separately signed build.

<details>
<summary>Install and update with Homebrew</summary>

[2049lab’s Homebrew tap](https://github.com/2049lab/homebrew-tap) installs the same notarized preview DMG. If you installed manually, you can keep that copy. Use one update method to avoid duplicate installations in different Applications folders.

Install with `brew install 2049lab/tap/personos`. For later updates, run `brew upgrade personos`.

</details>

### Using more than one Mac?

Install PersonOS on each Mac. In Preview 4, open **授权 → AI 与设备 → 个人主机**. In a build from this branch, start in **设置** instead. Choose **使用这台 Mac 托管** on the Mac that holds your library and **连接已有主机** on the others. On the host, approve browsing and search separately from AI conversation uploads. [Pair your Macs](https://2049lab.github.io/PersonOS/en/connect/devices/)

Preview 4 saves Chrome clips on the Mac where you clip. Builds from this branch support [optional clip sync](docs/node.md#manual-browser-clips) when both Macs allow it. New builds include [background sync](docs/node.md#background-sync-in-the-app). The [terminal tools](docs/node.md#install-and-pair-the-optional-terminal-tools) are optional. Enable each source in one place.

A single Mac works offline. Pairing Macs over a private network requires neither a PersonOS account nor an iPhone. Sources that connect to online providers, remote models and software updates need their own network access. Preview 4 users must install an [update-enabled release](docs/releases/mac-updates.md) manually once it becomes available.

## What was I trying to do then?

This week, the family is picking the first photos for a winter bird album. Zoom out to see how the album fits their plans to write a field guide to the estuary and make something together every month.

![One December goal connected to two yearly goals and a week of work. Fictional entries.](docs/images/memory.png)

Press **⌘ 2** and open **项目与目标** (Projects and Goals). Select a date on the timeline to see the last version saved by the end of that day. Click **最新** to return to the present. [Revisit a goal over time](https://2049lab.github.io/PersonOS/en/guide/memory/)

In **记忆** (Memory), choose **… → 主题洞察** (Topic insights). PersonOS finds recurring topics on your Mac without a model. A compatible on-device model can help interpret the passages. To use an external model, select the excerpts and confirm before sending.

## Choose what to connect

| Action | What happens |
| --- | --- |
| Write or import | Notes and imported files stay in the [local archive](docs/context-store.md). You can also index session files in place without modifying them. |
| Connect a Mac app | In [Connectors](docs/connector-protocol.md#selecting-a-scope), select a private folder in Notes or a project in Things. In Calendar & Reminders, choose which calendars and lists to sync. |
| Sync Mail or Contacts | Builds from this branch can save subjects and receipt times from selected mailboxes, or names and organizations from selected contacts. [Preview the fields and scope](docs/connector-protocol.md#mail-and-contacts) before you confirm. |
| Find a 1Password login | In builds from this branch, choose logins across vaults in the [1Password collector](docs/connector-protocol.md#1password). Search saved titles there and open the original item in 1Password. |
| Connect an agent | Open [Agent Chats](docs/connector-protocol.md#agent-sessions) to find local apps. Authorize sources individually. Eight readers are built in and three plugins are available on demand. Cursor and TRAE capture new turns only. |
| Find an original | On the timeline, press **⌘ F** to search local titles, text, sources or tags. Choose a type and press **Return** to open the selected record. Search needs no model or API key. [Search shortcuts](docs/local-mac.md#记录与搜索) |
| Share with an app | When an [MCP, A2A or CLI client](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/README.md) needs approval, check who’s asking and [what will be shared](docs/access-and-devices.md#一次读取). The Mac approval window starts Touch ID automatically. Touch the sensor to confirm or click **Deny**. [Review your decisions](docs/access-and-devices.md#查看审计). |

The default build includes no account credentials. [GitHub](docs/connector-protocol.md#optional-mac-integrations) uses the account signed in through a trusted local GitHub CLI (`gh`) installation. The 1Password collector stores selected titles and IDs only in this Mac’s Keychain. It never requests passwords, one-time codes or notes.

Revoking access stops future reads but can’t take back copies already shared. Locking PersonOS protects the interface. Other processes with the same file permissions can still read the files. Use fictional data to try a new connector. [Security](SECURITY.md)

## Your first contribution

You can start on Linux or macOS with fictional data. No app, account or signing certificate is needed.

| What you want to change | Where to start |
| --- | --- |
| App or host protocol | From a PersonOS Git checkout with Python 3.11+ and Node.js 22+, run `python3.11 -IB Tests/checks.py`. [Test your change](CONTRIBUTING.md#test-your-change) |
| Collector | [Build a sample in PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/docs/develop.md#first-collector) or [fix an official collector](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md#your-first-change). |
| Memory or retrieval algorithms | [Run the TiMem source examples and tests](https://github.com/2049lab/timem#development). |

## Build from source

Use macOS 26 with full Xcode, Python 3.11, Go 1.27.3 or newer, Node.js 24 and npm. Put `python3.11`, `go`, `node` and `npm` on your `PATH`. The first build downloads dependencies from GitHub, npm, PyPI and Go module sources. It fetches AgentsView automatically. The public Python packages support local text search. [Vector retrieval](docs/shared-retrieval.md) requires compatible extensions.

```sh
git clone --recurse-submodules https://github.com/2049lab/PersonOS.git
cd PersonOS
Scripts/build.sh
open .build/PersonOS.app
```

Run `Scripts/install.sh --app-only` to install in your user Applications directory. For a standalone preview with bundled runtimes, install `uv` and run `Scripts/dmg.sh`. It tests a disposable library and writes the image and checksum to `.build/releases/`.

To try first launch alongside your usual app, run `Scripts/build-separate.sh "$HOME/Applications/PersonOS Preview.app"` after the development build. Use an unused path. Each build creates a fresh library under `~/Library/Application Support/PersonOS Libraries/<uuid>`. Reopening the app keeps that library. The separate desktop supports local notes and manual imports. It skips global shortcuts, automatic agent discovery, browser registration, client access and device sync. It shares your macOS account and is not a sandbox. Removing the app leaves its library in place.

### Install a collector

Open **连接器** to browse PersonOS Hub. Click the market name to switch to another market, add a Git repository or choose a local folder. Drag in a ZIP to install offline. Review the [market contract](docs/connector-protocol.md#mac-plugin-market) or [build a connector](https://github.com/2049lab/personos-hub/blob/main/docs/develop.md).

### Collect sessions from another Mac

Build a [lightweight node](docs/node.md) with `Scripts/build-node.sh`. Run `.build/Node/personos` to open the dashboard in a terminal or over SSH. Choose whether to include past sessions separately for Codex, Claude Code, DeepSeek Harness, Hermes, OpenClaw, OpenCode, Gemini CLI and Kimi CLI. Folder uploads and text from local connections each need separate approval. The collector exits after each scan. [Watch the walkthrough](docs/images/node-terminal.gif).

## Explore the project

- [PersonOS Hub](https://github.com/2049lab/personos-hub) · [Connector contract](docs/connector-protocol.md) · [Pinned sources](Hub)
- [Mac app](Mac/App) · [iPhone and widgets](iPhone/README.md) · [Chrome and Dia extension](https://github.com/2049lab/personos-hub/blob/main/connectors/browser/README.md)
- [Kristal archive](docs/context-store.md) · [Knowledge cards](docs/kristal-local.md) · [Timeline and TiMem](docs/local-mac.md#本机主线)
- [Session memory](docs/session-memory.md) · [File imports](docs/import-center.md) · [Account connections](docs/cloud-connectors.md)
- [Personal host](docs/personal-host.md) · [Headless node](docs/node.md) · [Device access](docs/access-and-devices.md) · [Relay](Relay/README.md) · [Optional self-hosted client](Cloud/README.md) · [Apple sync](AppleSync/README.md)
- [Design](design.md) · [Benchmarks](docs/performance.md) · [Contributing](CONTRIBUTING.md)

PersonOS code is released under the [MIT License](LICENSE). Third-party software, fonts and brand assets retain their own terms. See the [upstream notices](docs/credits.md).
