---
title: Backups and updates
description: "The Mac preview and regular development builds open the same library by default. Make a backup before upgrading, especially before trying a newer development build."
---

The Mac preview and regular development builds open the same library by default. Make a backup before upgrading, especially before trying a newer development build.

## Back up the Mac

1. Let imports and sync finish, then quit PersonOS. Pause browser clipping and any nodes that write to this library.
2. Make a full Mac backup on an encrypted disk. Check the backup date and confirm that the folders below are included. In Finder, press <kbd>⇧ ⌘ G</kbd> to enter a path.
3. Keep the original macOS login keychain. Include any photos or conversation logs indexed in place so the app can still open them.

| Default location | Contents |
| --- | --- |
| `~/.kristal/` | Saved originals and attachments |
| `~/Library/Application Support/PersonOS/` | App database, sync progress, approvals, memories, and drafts |
| `~/Library/Application Support/PersonOS Libraries/` | Separate test libraries, if created |

A paired Mac receives only the records you allow. Database snapshots created during upgrades also cover only part of the library. Keep a complete backup even if you use both features.

## Update the app

- **Homebrew** users can run `brew upgrade --cask personos`.
- For **Preview 4 installed from a DMG**, choose the new version on the [releases page](https://github.com/2049lab/PersonOS/releases), [verify the image](../install/), and replace the old app. Preview 4 needs a manual upgrade to a build that supports in-app updates.

Reopen the app, unlock with Touch ID, and check that you can find an earlier note and open an attachment.

## If the upgrade stops

If the library is busy, quit other clients and nodes before retrying. If the database format is newer than the app supports, install a compatible build. Keep the original folders, logs, and keychain intact. Avoid deleting lock files or mixing backups from different dates.

Review the [recovery conditions](https://github.com/2049lab/PersonOS/blob/main/docs/library-upgrade.md) before restoring. Never attach a library, a backup, or an unredacted screenshot to an issue.
