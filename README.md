<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/personos-dark.svg">
    <img src="docs/images/personos-light.svg" width="304" alt="PersonOS">
  </picture>
</p>

<p align="center">
  <strong>A personal timeline for your Mac.</strong><br>
  Keep notes, recordings, web clips and AI conversations together, on your own device.
</p>

<p align="center">
  <a href="README.zh-CN.md">简体中文</a> &nbsp;·&nbsp;
  <a href="https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.1">Download for Mac</a> &nbsp;·&nbsp;
  <a href="#build-from-source">Build</a> &nbsp;·&nbsp;
  <a href="CONTRIBUTING.md">Contribute</a> &nbsp;·&nbsp;
  <a href="LICENSE">MIT</a>
</p>

![PersonOS showing a field recording, a note and a conversation on the same day. All entries are fictional.](docs/images/timeline.png)

You remember the sound of the ferry, but not the name of the recording. Find the note you wrote on the pier, open that day and play the recording from the same afternoon.

PersonOS keeps the original file or conversation behind each entry. You can change assistants and still browse, search and edit your notes without a model or a PersonOS account.

## Try the Mac preview

**Apple silicon · macOS 26 or later · FileVault on · Touch ID enrolled.** The interface is currently in Simplified Chinese.

1. Download the [disk image](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.1/PersonOS-0.2.0-7-macOS-arm64.dmg) and its [SHA-256 checksum](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.1/PersonOS-0.2.0-7-macOS-arm64.dmg.sha256). Drag PersonOS to Applications.
2. Open the app and unlock with Touch ID. Choose **进入时间线** to skip connecting an agent.
3. Press **⌥ Space** to write a note. Add a tag like `#fieldwork/coast`. Save with **⌘ Return**, then find it with **⌘ F** in the main window.

The preview is ad-hoc signed and **not notarized**. Gatekeeper may block it. Review [Apple’s guidance](https://support.apple.com/102445) and verify the download before making an exception. If you already use the development build, back up your library, quit the app and replace it in its current location. Both builds use the same data directories. The preview includes widget shortcuts. iCloud and shared widget data require a separately signed build.

## Choose what to connect

| Action | What happens |
| --- | --- |
| Write or import | Notes and imported files stay in the [local archive](docs/context-store.md). A read-only session index can point to files that remain at their source. |
| Connect an agent | Enabling sync copies past and future conversations from the selected source. Disconnecting stops new imports. |
| Ask a question | Press **⌘ K** to ask. To change the model or local agent, open **设置 → 模型与回复**. The selected provider can receive relevant excerpts. [Model settings](docs/local-mac.md#浮窗与模型) |
| Share with an app | [MCP, A2A and CLI clients](Connectors/README.md) request access through the Mac. Review scope, grant time-limited access and inspect the audit history. |

The app lock protects the interface. Files are accessible to processes with the same filesystem permissions. Use fictional data to try a new connector. [Security](SECURITY.md)

## Build from source

Use macOS 26 with full Xcode, Python 3.11, Go 1.27.3 or newer, Node.js 24 and npm. The first build fetches pinned dependencies and prepares local Python environments.

```sh
git clone https://github.com/2049lab/PersonOS.git
cd PersonOS
Scripts/build.sh
open .build/PersonOS.app
```

Run `Scripts/install.sh --app-only` to install in your user Applications directory. For a standalone preview with bundled runtimes, install `uv` and run `Scripts/dmg.sh`. It tests a disposable library and writes the image and checksum to `.build/releases/`.

## Explore the project

- [Mac app](Mac/App) · [iPhone and widgets](iPhone/README.md) · [Chrome and Dia extension](Browser/README.md)
- [Kristal archive](docs/context-store.md) · [Knowledge cards](docs/kristal-local.md) · [Timeline and TiMem](docs/local-mac.md#本机主线)
- [Device access](docs/access-and-devices.md) · [Relay](Relay/README.md) · [Cloud](Cloud/README.md) · [Apple sync](AppleSync/README.md)
- [Design](design.md) · [Benchmarks](docs/performance.md) · [Contributing](CONTRIBUTING.md)

PersonOS code is released under the [MIT License](LICENSE). Third-party software, fonts and brand assets retain their own terms. See the [upstream notices](docs/credits.md).
