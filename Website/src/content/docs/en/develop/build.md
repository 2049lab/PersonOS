---
title: Build from source
description: "Build the Mac app from main, then try a note in a separate library. For cross-platform checks, go straight to Testing and contributions."
---

Build the Mac app from `main`, then try a note in a separate library. For cross-platform checks, go straight to [Testing and contributions](../contribute/).

## Check your tools

Use a Mac running macOS 26 or later, preferably with Apple silicon. Enroll Touch ID to unlock the app. Install full Xcode, Git, Python 3.11, Go 1.27.3 or later, Node.js 24 and npm.

Check the tools in the terminal you’ll use for the build. Adjust the first line if you installed Xcode elsewhere.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
python3.11 --version
go version
node --version
npm --version
```

The first build needs network access to GitHub, npm, PyPI and Go module sources. It fetches a pinned revision of AgentsView and installs the [Python packages](https://github.com/2049lab/PersonOS/blob/main/Mac/Kristal/requirements.txt) for local retrieval.

## Build the app

Clone with Git to get the exact Hub revision the app expects. This command uses an ad hoc signature. You can build without a developer certificate, with widget support limited to shortcuts.

```sh
git clone --recurse-submodules https://github.com/2049lab/PersonOS.git
cd PersonOS
PERSONOS_SIGN_IDENTITY=- Scripts/build.sh
```

The [build script](https://github.com/2049lab/PersonOS/blob/main/Scripts/build.sh) prints a path ending in `.build/PersonOS.app` on success. If it reports `Hub revision mismatch`, save your edits in Hub first. Run `git submodule update --init -- Hub` from the PersonOS repository root, then build again.

## Try a separate library

**The development app shares the preview’s library by default.** For a fresh start, build a second app at an unused path.

```sh
mkdir -p "$HOME/Applications"
app="$HOME/Applications/PersonOS Demo.app"
Scripts/build-separate.sh "$app" && open "$app"
```

Look for `Independent local library verified` in the [script output](https://github.com/2049lab/PersonOS/blob/main/Scripts/build-separate.sh). Save a note that says “Water the north greenhouse on Saturday mornings.” Quit and reopen that same app. Search for “north greenhouse” to find the note again.

The separate app supports notes and manual imports. Global shortcuts, browser registration, AI client access and device sync are off. Each new build of this app gets a fresh directory under `~/Library/Application Support/PersonOS Libraries/<uuid>/`. Removing the app leaves the directory in place. Other processes with the same macOS file permissions can still read those files.
