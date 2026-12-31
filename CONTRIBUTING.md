# Contributing to PersonOS

We welcome issues and pull requests in English or Chinese. For bug reports, try to reproduce the problem in a blank library.

Keep the [English](README.md) and [Chinese](README.zh-CN.md) project READMEs in sync. Elsewhere, document each topic once in the language of the page. Quote menu labels as they appear in the app. Write [release notes](docs/releases/README.md#what-users-see) in English.

<a name="where-to-send-a-connector-change"></a>

## Where to send a change

- **App and host changes** belong here. Start with the [portable checks](#test-your-change). A full Mac build is only needed to exercise the desktop app.
- **TiMem algorithms** belong in [TiMem](https://github.com/2049lab/timem#development). Keep PersonOS adapters and integration tests here. The [retrieval suite](Tests/retrieval.sh) uses [pinned packages](Mac/Kristal/requirements.txt) independently of any local TiMem checkout.
- **Independent collectors** stay in the publisher’s repository. [Try a sample](https://github.com/2049lab/personos-hub/blob/main/docs/develop.md#first-collector), then follow the [publishing guide](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md) to [submit a release](https://github.com/2049lab/personos-hub/issues/new?template=publish.yml). Send fixes to the repository listed on the package page.
- **Official collectors and shared tools** belong in [PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md).

For a new permission, expanded read access, record identity migration or new runtime, [propose the contract](https://github.com/2049lab/personos-hub/issues/new?template=design.yml) and link the relevant changes in both repositories. Update the [host contract](docs/connector-protocol.md) and add a host test here when client behavior changes. Pin a reviewed Hub commit when updating bundled sources. Keep personal rules and independent market URLs in the user's configuration.

## Before sharing

- Use fictional notes and accounts. Keep recordings, conversations, photos, credentials, signing files and local paths out of commits, issues and screenshots.
- Describe computers by role, such as collector or inbox. Use replaceable example addresses, portable paths and public dependencies. Keep development services and private connectors out of default builds. Run the source checks on the full checkout before publishing.
- For a possible privacy or security flaw, follow [SECURITY.md](SECURITY.md).
- For changes to storage, permissions or sync, describe what crosses a device or service boundary and how existing records are affected.

## Test your change

Use Git, Python 3.11 or later and Node.js 22 or later on Linux or macOS. From the repository root, run the command below. Substitute `python3` if it points to a supported version.

```sh
python3.11 -IB Tests/checks.py
```

The first run fetches the pinned Hub submodule if it is missing. Use a Git clone so the checks can read the pinned commit. They validate tracked files and design tokens and run connector, WeChat archive, browser and memory tests with synthetic data. You can run them without installing the app or signing in. Some fixtures open loopback sockets. The optional Codex CLI installation test is skipped when unavailable.

Run `Tests/retrieval.sh` for the retrieval suite on Linux or macOS. It installs the pinned wheels in `.build/retrieval-tests` on first use and tests synthetic originals, source restrictions, revocation, ranking, citation offsets, model failures and profile comparisons. Pass an absolute path to an already prepared Python interpreter to run offline with the checked-out Hub. The script verifies the pins and leaves that interpreter unchanged.

Pull requests and pushes to main run both checks and parse each Swift source on Linux. The Mac packaging script also runs the Apple sync tests locally. Use **Actions → Checks → Run workflow** for a separate hosted Mac sync test. DMGs are built locally.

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
