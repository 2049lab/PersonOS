# Mac app updates

Choose **PersonOS → 检查更新…** from the app or menu bar. In **设置 → 关于**, review the version, build and channel, or turn off **自动检查更新**. A direct installation checks in the background on launch, hourly while running and after wake. Wake and notification hints share a five-minute cooldown and never start a second active check. With automatic checks off, manual checks remain available.

Sparkle displays the signed release notes and offers installation or a later reminder. It handles download, verification, replacement and relaunch. Offline background checks do not block startup or open a failure dialog. A manual check can report errors. An existing build without Sparkle needs a one-time manual upgrade to an update-enabled release.

The Homebrew cask uses the same DMG. When the running copy matches the app under `Caskroom/personos/<version>`, PersonOS shows `brew upgrade --cask personos` and does not start Sparkle. Detection covers the standard Apple Silicon and Intel prefixes and `HOMEBREW_PREFIX` when provided. For a custom prefix, ensure the app inherits this variable. A second, independently installed copy does not inherit Homebrew ownership.

## Build

Follow the [Mac build instructions](../../README.md) and [release checks](README.md). Set the public key and channel in the build environment before invoking the existing build or DMG script.

```sh
export PERSONOS_UPDATE_CHANNEL=preview
export PERSONOS_UPDATE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY"
Scripts/build.sh
```

- Use the Base64 public EdDSA key printed by Sparkle's `generate_keys`. Never pass a private key to the app build. Keep a recoverable backup under the publisher's control. Failed signatures never expire and automatic key rotation is disabled. Losing the key requires a manually installed recovery release.
- Without a public key the default local build skips the SDK download and has no app updater. An explicit distribution channel requires a key. With a key, the channel defaults to `stable`. Set `preview` explicitly for previews, betas and release candidates. A channel change requires a manual install.
- [Sparkle 2.11.2](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.2) is pinned to the [official SwiftPM archive checksum](https://github.com/sparkle-project/Sparkle/blob/2.11.2/Package.swift) in `Scripts/sparkle.sh`. Run `bash Scripts/sparkle.sh tools` to obtain the verified tools directory. The build preserves framework links and the third-party license. The unsandboxed Mac host omits the optional XPC services. Developer ID signing covers Autoupdate, Updater.app and the framework before the outer app. Preserve this [signing order](https://sparkle-project.org/documentation/sandboxing/#code-signing) when updating the pinned layout and preflight tests.

## Feed contract

Each signed bundle fixes its URL to `https://raw.githubusercontent.com/2049lab/PersonOS/main/updates/<channel>.xml`. Channels use separate Sparkle preferences. Checks contact GitHub with standard HTTP metadata and the app version. System profiling is disabled. Checks send no library records, credentials or device pairing data.

1. Use the tested, signed and notarized Apple Silicon DMG with the [public filename and tag](README.md). Increment the integer `CFBundleVersion` on every release. The three-part numeric `CFBundleShortVersionString` must never decrease.
2. [Sign the final DMG](https://sparkle-project.org/documentation/publishing/) with Sparkle. Include the resulting `sparkle:edSignature` and length on the HTTPS GitHub Releases enclosure. Include `sparkle:bundleIdentifier` with `com.personos.local` on the RSS channel. Set the item’s `sparkle:version` and `sparkle:shortVersionString` to the build and short version, and embed self-contained notes in `description`. Set `sparkle:channel` to `preview` for prereleases. Omit it for stable.
3. Sign the final XML with Sparkle's `sign_update` as well. Preserve its exact bytes. The app requires a [signed feed tied to the bundle identifier](https://sparkle-project.org/documentation/customization/#security-settings) and verifies the archive before extraction. Notifications only request a check of this fixed feed.

## Verification

Run `bash Tests/app-updates.sh` on macOS with Xcode. The first run needs the pinned SDK download. The disposable app instances deny network access, use ad-hoc signatures and isolated preferences, and never launch the full app. Run `python3.11 -IB Tests/test_developer_id.py` for the offline signing plan.

On a Mac with a user session, run `python3.11 -IB Tests/update_rehearsal.py` for a local installer rehearsal. It creates two temporary test apps with one unique identity, a throwaway signing key, a loopback feed and a DMG. The test driver defers the first offer, requests the update again and accepts it. The test checks the relaunch, signature, installed version and a sibling SQLite canary. It never runs the installed PersonOS app. Enable this with `PERSONOS_TEST_REPLACEMENT=1` in the delivery checks. The SDK cache needs the pinned Sparkle download on first use.

Before distributing, test two consecutive notarized builds of each channel on a disposable Mac. Verify the update notice, deferral, manual check, installation, relaunch, version and library continuity. Test the cask separately. Confirm that an altered feed or DMG fails and that disabling checks survives a restart. Keep this test separate from production feeds and user libraries.

## Optional private notification

The scheduled updater works without a notification server. To request an interactive check, open `personos://check-for-updates`. Parameters and alternative paths are ignored. The request cannot install software or select a download URL.

For faster checks on managed Macs, run the small read-only service in [Relay/releases.py](../../Relay/releases.py) on a host you control. No pairing relay, Apple push credentials, device registration or public endpoint is needed. The server learns client IP addresses, channel and connection times. It receives no documents, tokens, build history or account identifiers. GitHub still serves the signed feed and disk image.

1. Install [the Python dependencies](../../Relay/requirements.txt). Create an empty local directory writable by the release operator and readable by the service. Set `PERSONOS_RELEASE_NOTICES` to the absolute directory on both sides. Run `python3.11 -IB -m uvicorn --app-dir . Relay.releases:app --host 127.0.0.1 --port 8041 --no-access-log` from the repository root.
2. Serve only `/v1/releases/preview` and `/v1/releases/stable` through a trusted private HTTPS origin. Use a valid certificate and allow streaming without buffering. Clients reject redirects and origins with credentials, query, fragment or extra path.
3. Configure the string preference `PersonOSReleaseNoticeOrigin` in `com.personos.local` to that origin, for example `https://updates.example.org`. Restart the direct-install app with automatic checks enabled. Remove the preference and restart to disconnect.
4. After [publishing and verifying the signed feed](appcast.md), run `python3.11 -IB Scripts/announce.py` on the release Mac with the same channel, public key and mounted announcement directory. Use `--record` for a different reviewed release record. This repeats the live verification, rejects a paused or stale release and atomically writes a build number. The server has no write API.

The service checks for changes every ten seconds. It replays the current build when the client reconnects. A running client checks its built-in signed feed when it sees a higher build. A recent check can delay that trigger by around five minutes. While Sparkle is busy or in its cooldown period, the client keeps the hint pending and rechecks local eligibility every 30 seconds. Turning automatic checks off cancels the wait. Sparkle decides whether to offer an update. Closing the app stops the stream. Launch and wake checks cover missed notifications. This is an optional prompt to check, with no forced install or silent restart.

Run `bash Tests/update-signal.sh` with the relay dependencies for a loopback stream test. Test the full replacement separately using two signed Mac builds, including the offline queue, the running helper and a second launch. Never send a test release to the regular channel.
