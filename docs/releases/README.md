# Releasing PersonOS

[Downloads](https://github.com/2049lab/PersonOS/releases) · [Release record](current.toml) · [Release notes template](notes.md) · [Mac signing](../../CONTRIBUTING.md#build-a-mac-release)

The Mac app includes the local connector. Node and the Chrome extension ship separately. Publish only the components that changed and list the versions you tested together.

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

- **Mac** — The tag includes `v`. Use the numeric core in `CFBundleShortVersionString` and increment `CFBundleVersion` for every new build. Record the build number in `current.toml`.
- **Chrome** — Increment the [numeric manifest version](https://developer.chrome.com/docs/extensions/reference/manifest/version) on each changed store upload. Use three parts. Keep store review, availability and manual installation separate. A store-only update needs no Mac tag or new DMG if the verified connector still works. Publish future standalone extension downloads with the extension source in [PersonOS Hub](https://github.com/2049lab/personos-hub), linking the tested Mac release. Leave previously published pairs intact.
- **Node and connectors** — State which host and collector versions were tested if the wire format changes. Say which side to upgrade first, what works offline, which records sync and which stay local.

## What users see

Write one set of release notes in English. Keep translations in the project READMEs. Title the release `PersonOS vX.Y.Z[-stage.N]`. GitHub shows the date and channel.

1. Lead with the main change and who needs it. Put `{{downloads}}` next. It lists each file once with its version, requirements and checksum. Mention store availability and manual installation requirements.
2. Group related changes by what users can do. Put breaking changes, backup instructions and migration warnings before the affected steps. Explain what a downgrade can restore.
3. Fold setup and verification into `<details>` sections. Include `{{checksums}}`, relevant privacy information, an issue link and contributor credits where appropriate. Compare a prerelease with the previous test release and a final release with the previous stable version, if available.

Edit [notes.md](notes.md) and preview it with `python3.11 -IB Scripts/release.py`.

## Prepare a candidate

1. Start with a clean source commit including the app, bridge and pinned Hub revision. Check the build number against the last published build. Run `python3.11 -IB Tests/checks.py` and [the Mac tests](../../CONTRIBUTING.md#test-your-change). Record the exact source commit and create an annotated tag there. Never move a published tag.
2. [Sign and notarize the Mac disk image](../../CONTRIBUTING.md#build-a-mac-release). Test the stapled DMG on a fresh install and an upgrade using a disposable library. Check unlock, save, search and restart. For Chrome, load the actual public ZIP, verify the connector and test an offline clip. If sync changed, test disconnection, retry and duplicate prevention with a paired host.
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
- After publication, download all listed files and checksums without signing in to an empty directory. Run `python3.11 -IB Scripts/release.py --verify "$DOWNLOADS"`. Check the download links in both project READMEs and merge them with the release record. Use the tag page for review links. Use `/releases` for discovery before the first stable.
- If publication stops mid-flight, reconcile the draft against the tested digests and resume with the missing files. If a published build is wrong, mark it affected, link the last verified release and ship a new version. Never silently replace published bytes. Reinstalling an older binary cannot undo a data migration. Confirm library compatibility or restore a verified matching backup.

## Homebrew

[2049lab/homebrew-tap](https://github.com/2049lab/homebrew-tap) contains the cask. PersonOS owns the release, binaries, documentation and issues. Keep a single recommended Mac channel. The unversioned cask currently follows the preview line. After the first stable release, keep it on stable, even while testing the next beta.

1. After public verification, set `version` in [personos.rb](https://github.com/2049lab/homebrew-tap/blob/main/Casks/personos.rb) to the recommended release tag without `v`. Copy the Mac SHA-256 from the tested record. Leave the URL versioned and point it directly at the main repository. Skip extension-only releases.
2. Check a local tap checkout with `brew style`, `brew audit --cask` and `brew livecheck --cask`. Livecheck reads `current.toml`. Keep the record on the recommended release in main. Use a separate candidate branch when preparing an alternate channel or backport.
3. Publish the cask and test the fully qualified install on a clean Mac. Verify Gatekeeper, upgrade detection and uninstall. Retain the user's library. Link to the upstream tag for downloads of a particular version.

**Historical exception** — [Preview 4](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) points to the base commit. Its signed build contains extra connector and sync changes. The release notes record this gap. Download verification checks distributed files and cannot establish source reproducibility.
