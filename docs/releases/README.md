# Releasing PersonOS

[Downloads](https://github.com/2049lab/PersonOS/releases) · [Release record](current.toml) · [Release notes template](notes.md) · [Mac signing](../../CONTRIBUTING.md#build-a-mac-release)

A GitHub release describes a tested combination. The Mac app ships with its local connector. New builds include the background Node helper. The standalone CLI remains optional. The Chrome extension has its own update cycle. Publish only the components that changed and identify compatible builds of the others.

## Versions and channels

Use [SemVer](https://semver.org/) for the Mac release. Bump the patch for compatible fixes and the minor for features. In 0.x, call out breaking changes in the minor release. After 1.0, incompatible public contracts require a major release. Document affected libraries, connector protocols and migration steps.

| Channel | Example tag | When to use | GitHub |
| --- | --- | --- | --- |
| Development | commit SHA | Local or CI builds | No public release |
| Preview | `v0.2.0-preview.5` | Continue the existing 0.2.0 testing line | Pre-release |
| Beta | `v0.3.0-beta.1` | Invite users to test a new feature line | Pre-release |
| Release candidate | `v0.3.0-rc.1` | Optional feature freeze for final upgrade testing | Pre-release |
| Stable | `v0.3.0` | Recommend for normal use after the stable checks below | Latest on the current stable line |

**Preview 4 remains a preview.** SemVer sorts `beta` before `preview` at the same base version. Continue 0.2.0 with another preview, an RC or a final release. Start beta on a new base. Count from 1 per stage. Skip stages that add no testing value. A notarization ticket or a store approval never promotes the Mac channel.

- **Mac** — The tag includes `v`. Use the numeric core in `CFBundleShortVersionString` and increment `CFBundleVersion` for every new build. Include the build number in the table.
- **Chrome** — Increment the [numeric manifest version](https://developer.chrome.com/docs/extensions/reference/manifest/version) on each changed store upload. Use three parts. Keep store review, availability and manual installation separate. A store-only update needs no Mac tag or new DMG if the verified connector still works. Publish future standalone extension downloads with the extension source in [PersonOS Hub](https://github.com/2049lab/personos-hub), linking the tested Mac release. Leave previously published pairs intact.
- **Node and connectors** — State which host and collector versions were tested if the wire format changes. Say which side to upgrade first, what works offline, which records sync and which stay local.

## What users see

Use `PersonOS vX.Y.Z[-stage.N]` as the title. GitHub supplies the date and channel badge. Keep the first screen useful at laptop width. Adapt [the current template](notes.md) and preview it with `python3.11 -IB Scripts/release.py`.

1. Open with the user-visible outcome and who benefits. For a patch, identify the failure and who needs to update.
2. Put **Downloads** first. Keep `{{downloads}}` for the generated component, version, requirements, file and checksum table. State the actual store status and any manual installation requirement.
3. Use **Highlights** for the few changes most people will notice. Add **Changes** and **Fixes** only when they carry distinct information. Start each bullet with the affected component and describe one outcome. Combine related commits. Omit empty sections, build noise and speculative dates.
4. Put breaking changes and data migration warnings before the steps they affect. Under **Upgrade notes** name what to install, what to keep, backup requirements and known limits. Distinguish reinstalling a previous app from restoring data.
5. Keep installation steps, Simplified Chinese instructions and **Release verification** in expandable sections. Use `{{checksums}}` for copyable commands. Include a comparison, privacy link and issue tracker. Credit contributors when applicable. Use the previous published test for a prerelease comparison and the previous stable for a final release if one exists.

[Hermes patch notes](https://github.com/NousResearch/hermes-agent/releases/tag/v1.1.1) illustrate the download and upgrade layout. [OpenClaw beta notes](https://github.com/openclaw/openclaw/releases/tag/v2026.12.24-beta.3) illustrate grouping changes by outcome.

## Prepare a candidate

1. Start with a clean source commit including the app, bridge and pinned Hub revision. Check the build number against the last published build. Run `python3.11 -IB Tests/checks.py` and [the Mac tests](../../CONTRIBUTING.md#test-your-change). Record the exact source commit and create an annotated tag there. Never move a published tag.
2. Select the [update channel and signing key](mac-updates.md#build). [Sign and notarize the Mac disk image](../../CONTRIBUTING.md#build-a-mac-release). Test the stapled DMG on a fresh install and an upgrade using a disposable library. Check unlock, save, search and restart. For Chrome, load the actual public ZIP, verify the connector and test an offline clip. If sync changed, test disconnection, retry and duplicate prevention with a paired host.
3. Compute SHA-256 on the final tested files. Record the tag, source commit, Mac build, bundled browser version and digests in [current.toml](current.toml) on a release branch. For a Mac-only release omit `[chrome]` and remove extension-specific copy. Update both READMEs and the template. The record describes the distributed build even when development has moved ahead.
4. Prepare a local draft. Supply the actual files from the previous steps. Use a new directory per attempt.

```sh
shasum -a 256 "$DMG" "$CHROME_ZIP"
python3.11 -IB Scripts/release.py --stage .build/candidate --dmg "$DMG" --chrome "$CHROME_ZIP"
python3.11 -IB Tests/test_release_assets.py
```

Staging checks the local tag against `revision` and reads the tagged Mac version and build. On macOS, staging and verification also validate the notarization ticket, Gatekeeper assessments, app signature, architecture, build, bundled extension version and configured store ID. Other platforms check the public filenames, hashes and extension manifest. Run the Mac checks before publishing.

The script writes `notes.md`, `draft.json` and an `assets/` directory. Only the contents of `assets/` go into GitHub Assets. This step performs no uploads. The private Chrome Web Store submission ZIP lacks the public key required for a manual installation. Never substitute it for the tested download.

| Public file | Example |
| --- | --- |
| Mac app | `PersonOS-0.2.0-preview.4-arm64.dmg` |
| Chrome extension | `PersonOS-Chrome-Extension-0.5.3.zip` |
| Checksum | Append `.sha256` to the complete filename, with that basename inside |

Keep signing status, build numbers and internal staging names out of filenames. Upload ZIPs as `application/zip`. GitHub generates its own source archives.

## Publish and verify

- Push the reviewed tag and open a **draft** using the generated title, body and channel. Upload the exact tested assets. Verify the tag target, asset digests, links, platform requirements and channel before publication. Keep stable and prerelease flags explicit. Only the current stable becomes Latest. For a backport, set `backport = true` above the first table in the release record to keep Latest on the current line.
- **Stable** requires a tested upgrade from the last supported version, documented migration and restore behavior, and no unresolved release-blocking failures. Validate the final version itself. Reuse the verified candidate bytes through publication. Any rebuild needs a new build number and another verification pass.
- After publication, download all listed files and checksums without signing in to an empty directory. Run `python3.11 -IB Scripts/release.py --verify "$DOWNLOADS"`. Check both languages and merge the README and release record together. Use the tag page for review links. Use `/releases` for discovery before the first stable.
- If publication stops mid-flight, reconcile the draft against the tested digests and resume with the missing files. If a published build is wrong, mark it affected, link the last verified release and ship a new version. Never silently replace published bytes. Reinstalling an older binary cannot undo a data migration. Confirm library compatibility or restore a verified matching backup.

## Mac update feeds

After verifying the public GitHub assets, [stage and check the signed Sparkle feed](appcast.md) for the intended channel. Preview 4 requires a manual installation of the first update-enabled build.

## Homebrew

See [Mac app updates](mac-updates.md) for the direct-install channels, signed feeds and Homebrew detection.

[2049lab/homebrew-tap](https://github.com/2049lab/homebrew-tap) contains the cask. PersonOS owns the release, binaries, documentation and issues. Keep a single recommended Mac channel. The unversioned cask currently follows the preview line. After the first stable release, keep it on stable, even while testing the next beta.

1. After public verification, set `version` in [personos.rb](https://github.com/2049lab/homebrew-tap/blob/main/Casks/personos.rb) to the recommended release tag without `v`. Copy the Mac SHA-256 from the tested record. Leave the URL versioned and point it directly at the main repository. Skip extension-only releases.
2. Check a local tap checkout with `brew style`, `brew audit --cask` and `brew livecheck --cask`. Livecheck reads `current.toml`. Keep the record on the recommended release in main. Use a separate candidate branch when preparing an alternate channel or backport.
3. Publish the cask and test the fully qualified install on a clean Mac. Verify Gatekeeper, upgrade detection and uninstall. Retain the user's library. Link to the upstream tag for downloads of a particular version.

**Historical exception** — [Preview 4](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) points to the base commit. Its signed build contains extra connector and sync changes. The release notes record this gap. Download verification checks distributed files and cannot establish source reproducibility.

## Upgrade rehearsal

Before inviting users, run `bash Tests/mac-delivery.sh /absolute/path/to/staged/PersonOS.app` from the same clean checkout with [the relay dependencies](../../Relay/requirements.txt) active. Use a staging copy with the bundled runtime. These isolated checks use synthetic libraries, temporary signing keys and loopback connections. They never submit a build, change a login item or publish a feed.

Then record these results against the exact candidates on disposable test devices.

- On a clean Mac, launch from Applications, pair a second Mac and save a clip while offline. Reconnect and open the saved attachment on the other Mac. Repeat after locking, revoking and re-pairing. Changing the private interface must never open a listener on another address.
- Back up the test library. Upgrade Preview 4 manually. Confirm that the same library, pending items, browser registration and pairing are intact. Test direct and Homebrew installs independently. Retain the last verified backup and installer.
- Use two consecutive signed, notarized, update-enabled builds on a test-only channel. Verify a deferred prompt, an accepted update, replacement, relaunch and the next scheduled sync. Check Homebrew ownership and a disabled automatic-check setting. Repeat with no network and a damaged download. The old app must stay usable on failed installation.
- On a paired iPhone choose one local photo. Interrupt transfer, unlock the two devices and verify one saved copy after reconnection. Confirm no upload of other photos. Verify an older peer receives no image bytes.
- Rehearse a [signed channel pause](appcast.md). Stop offering the faulty release and ship a higher corrective build. Recover from the backup in isolation before attempting to restore anything on a user device. A previous executable cannot be assumed to understand a migrated library.
