# Contributing to PersonOS

Start with a small change you can reproduce in a blank library. Bug reports, documentation fixes, accessibility improvements and tests are welcome in English or Chinese.

## Where to send a connector change

For an independent collector, keep the source in the publisher's repository and [submit a release for listing](https://github.com/2049lab/personos-hub/issues/new?template=publish.yml). [Publishing guide](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md) · [中文发布指南](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md#中文指南). Send fixes to the repository shown on the package details page. For official collectors and shared tooling, [submit a PR to PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md).

For a new permission, expanded read access, record identity migration or new runtime, [propose the contract](https://github.com/2049lab/personos-hub/issues/new?template=design.yml) and link the relevant changes in both repositories. Update the [host contract](docs/connector-protocol.md) and add a host test here when client behavior changes. Pin a reviewed Hub commit when updating bundled sources. Keep personal rules and independent market URLs in the user's configuration.

## Before sharing

- Use fictional notes and accounts. Keep recordings, conversations, photos, credentials, signing files and local paths out of commits, issues and screenshots.
- Describe computers by role, such as collector or inbox. Use replaceable example addresses, portable paths and public dependencies. Keep development services and private connectors out of default builds. Run the source checks on the full checkout before publishing.
- For a possible privacy or security flaw, follow [SECURITY.md](SECURITY.md).
- For changes to storage, permissions or sync, describe what crosses a device or service boundary and how existing records are affected.

## Test your change

From a Git checkout on Linux or macOS, use Python 3.11 or later and Node.js 22 or later.

```sh
python3 -IB Tests/checks.py
```

For collection adapters, parsers, extensions and Agent clients, start in [PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md). For host permissions, persistence and packaging, follow the [connector contract](docs/connector-protocol.md). The checks initialize the pinned public submodule on first use.

This checks tracked source files and design tokens. It runs synthetic connector, WeChat archive, browser and memory tests without an installed app or cloud account. Some fixtures open loopback sockets. The optional Codex CLI installation test is skipped when unavailable.

Pull requests and pushes to main run these checks and parse each Swift source on Linux. The Mac packaging script also runs the Apple sync tests locally. Use **Actions → Checks → Run workflow** for a separate hosted Mac sync test. DMGs are built locally.

For Mac changes, follow the [build instructions](README.md), then run the checks relevant to your change. [iPhone tests](iPhone/README.md) use a clean simulator.

| Area | Command on macOS |
| --- | --- |
| Local sync and conflict resolution | `bash AppleSync/Tests/run.sh` |
| App and library | `bash Tests/run.sh` |
| App lock | `bash Tests/run.sh --lock` |
| Window controls and navigation | `bash Tests/run.sh --tabs` |

## Build a Mac release

Follow the [release guide](docs/releases/README.md) for version numbers, channels, public filenames, release notes and download verification.

`Scripts/dmg.sh` builds the ad-hoc preview locally. For a signed release, install the [Developer ID Application certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) with its private key in Keychain. Use `xcrun notarytool store-credentials` interactively to create a profile for the same team.

```sh
export PERSONOS_DEVELOPER_ID="FULL_CERTIFICATE_NAME_OR_SHA1"
export PERSONOS_NOTARY_PROFILE="KEYCHAIN_PROFILE_NAME"
export PERSONOS_UPDATE_CHANNEL=preview
export PERSONOS_UPDATE_PUBLIC_KEY="YOUR_SPARKLE_PUBLIC_KEY"
Scripts/dmg.sh --notarize
```

Use a clean checkout with the pinned Hub and a higher build number. Follow the [update guide](docs/releases/mac-updates.md) to select the channel and its long-lived Sparkle **public** key. Keep the signing key outside the checkout. A preview build will only read the preview feed.

This signs and tests the app, then sends [only the signed DMG to Apple](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution). After Apple accepts it, the script staples the ticket, checks Gatekeeper on the image and app, then writes the signed image and its checksum to `.build/releases/`. These are internal staging names. Prepare the public files with [Scripts/release.py](docs/releases/README.md#prepare-a-candidate) after testing.

If the wait is interrupted, keep the same environment and run `Scripts/dmg.sh --resume notary.XXXXXXXX` with the printed directory name. The DMG and submission ID in `submission.json` remain in that directory until verification succeeds. For a rejection, inspect `xcrun notarytool log SUBMISSION_ID --keychain-profile "$PERSONOS_NOTARY_PROFILE"`, fix the issue and build again.

## Open a pull request

Explain the user-visible result, add a regression test for a fix and list what you verified. Mention any hardware or services you could not test. Review `git diff --cached` before committing. Keep upstream notices with reused code or assets.
