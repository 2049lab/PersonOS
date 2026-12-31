---
title: Install PersonOS on Mac
sidebar:
  label: Install on Mac
description: "You can write notes, import files and search on one Mac without an account, a phone or an AI model. Preview 4 uses Simplified Chinese. The steps below include the labels you’ll see in the app."
---

You can write notes, import files and search on one Mac without an account, a phone or an AI model. Preview 4 uses Simplified Chinese. The steps below include the labels you’ll see in the app.

## Check your Mac

Open the Apple menu and choose **About This Mac**. You’ll need **Apple silicon** and **macOS 26 or later**. Add a fingerprint in [System Settings → Touch ID & Password](https://support.apple.com/guide/mac-help/mchl16fbf90a/mac). PersonOS uses Touch ID to unlock.

If you already use a preview or a standard development build, quit the app and [back up your library](../backup/) before replacing it. These builds share a library by default.

## Install the app

[Preview 4](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) is signed with a Developer ID and notarized by Apple.

1. Download the [disk image](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg) and its [SHA-256 checksum](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-0.2.0-preview.4-arm64.dmg.sha256) to the same folder.
2. In Terminal, go to that folder. For example, run `cd ~/Downloads` if you saved both files in Downloads. Then verify the disk image.

   ```sh
   shasum -a 256 -c PersonOS-0.2.0-preview.4-arm64.dmg.sha256
   ```

3. If you see `OK` after the filename, open the disk image, drag PersonOS to Applications and eject the disk image. Launch PersonOS from Applications. If verification fails, download both files again from the release page.

If you prefer Homebrew, run `brew install 2049lab/tap/personos` to install the current public build. Use one installation method to avoid duplicate copies.

## Open the timeline

Unlock with Touch ID. Click **跳过介绍** to skip the walkthrough, or finish it and click **进入时间线**. The examples stay out of your library. You can revisit them from **PersonOS → 重新体验 PersonOS**.

If you dismissed the Touch ID prompt, click **使用触控 ID 解锁** to try again. If Touch ID is locked, unlock your Mac with your password first.

When you see **时间线** (Timeline), press <kbd>⌘ N</kbd> to [write your first note](../notes/).
