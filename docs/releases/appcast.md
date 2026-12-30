# Mac update feeds

Direct installations with the embedded Sparkle updater use one signed file per channel on `main`. **Preview 4 (build 24) has no updater.** Install the first update-enabled release manually. Publish its verified feed before recommending the installation. A later, higher build is needed to test an actual upgrade. Leave Homebrew upgrades to Homebrew.

| PERSONOS_UPDATE_CHANNEL | GitHub release | Signed file | Sparkle item |
| --- | --- | --- | --- |
| `preview` | Preview, beta or RC, marked pre-release | `updates/preview.xml` | `preview` |
| `stable` | Final release on the current line | `updates/stable.xml` | Default channel |

The client fetches `https://raw.githubusercontent.com/2049lab/PersonOS/main/updates/<channel>.xml`. Each feed offers one verified DMG. A pause withdraws that offer and keeps its tag and build in the signed file. Never create a placeholder feed, promote a preview DMG by editing XML, or move a published tag.

## Prepare

1. Use macOS, Xcode command line tools, Python 3.11+ and a trusted checkout with the public repository as `origin`. Refresh the main branch and tags with `git fetch origin main --tags`. Use a separate release branch. Keep the exact TOML for each public download, including alternate channels.
2. Select the channel before building. Set `PERSONOS_UPDATE_PUBLIC_KEY` to the independently reviewed base64 Ed25519 public key shipped in the installed clients. Keep the private key with the release signer. Use a dedicated, backed-up [Sparkle signing account](https://sparkle-project.org/documentation/) and the same identity for later releases of this channel. Losing the key can require a manual reinstall.
3. Follow [Publish and verify](README.md#publish-and-verify) through the signed, notarized, stapled DMG and public GitHub downloads. Check GitHub's pre-release and Latest flags separately. Use the same TOML for this process. The script reads `docs/releases/current.toml` by default. Use `--record` for a different record.
4. Prepare short UTF-8 plain text for the update dialog. Include any migration or backup warning. Review it for private details. Only these notes go into the signed feed.

Run the isolated tests on the release Mac. The first command resolves the pinned [Sparkle 2.11.2 distribution](https://github.com/sparkle-project/Sparkle/blob/2.11.2/Package.swift). The tests create temporary keys in memory and a disposable disk image. They simulate GitHub and Apple assessments and never access the signing account.

```sh
tools="$(bash Scripts/sparkle.sh tools)" || exit 1
PERSONOS_TEST_SPARKLE_BIN="$tools" python3.11 -IB Tests/test_appcast.py -v
```

## Sign and review

Example for a preview. Supply `REVIEWED_PUBLIC_KEY`, `SIGNING_ACCOUNT` and the path `UPDATE_NOTES` from the release process. Use a fresh output directory for each attempt.

```sh
export PERSONOS_UPDATE_CHANNEL=preview
export PERSONOS_UPDATE_PUBLIC_KEY="${REVIEWED_PUBLIC_KEY:?}"
mkdir -p .build
work="$(mktemp -d .build/appcast.XXXXXXXX)"
candidate="$work/$PERSONOS_UPDATE_CHANNEL.xml"
record=docs/releases/current.toml
python3.11 -IB Scripts/appcast.py stage --record "$record" --notes "${UPDATE_NOTES:?}" \
  --account "${SIGNING_ACCOUNT:?}" --output "$candidate"
python3.11 -IB Scripts/appcast.py check --record "$record" --feed "$candidate"
```

**First release only** — Append `--bootstrap` to both `stage` and `check` for a new channel. This requires absence on `origin/main` and a public HTTP 404. An outage, stale feed or signature failure must be resolved before proceeding. For an existing channel, the public bytes must match the refreshed remote branch.

- `stage` checks the source tag, comparison build, channel and monotonic version and build. It downloads every recorded asset and checksum anonymously over HTTPS, runs the [release checks](../../Scripts/release.py) and checks the mounted app's Sparkle framework, public key, channel, feed URL and signing policy. It reuses the public DMG bytes without repackaging.
- The signer uses [Sparkle's signed-feed workflow](https://sparkle-project.org/documentation/publishing/). It signs and verifies the DMG and final XML with `sign_update`. For an already downloaded official SwiftPM archive, pass its extracted `--sparkle-bin` directory. The binary digest is pinned in [appcast.py](../../Scripts/appcast.py). Recheck the pin and signature format when upgrading Sparkle.
- Automation may replace `--account` with `--key-stdin` and pipe a base64-encoded 32-byte seed from a secret manager. Never put secrets in arguments, shell history, source files or logs.
- `check` needs only the trusted public key. It verifies the XML signature before parsing, checks the exact single-item layout and repeats download, package and DMG signature checks. Review the rendered text, version, minimum macOS and canonical versioned URL. Stop on any failure.

## Publish and confirm

The commands above write no remote state. After approval, copy the reviewed bytes into the release branch. Preserve the final newline and signature comment. Inspect the diff and rerun `check` on the proposed file against fresh `origin/main` immediately before merging. Serialize changes per channel.

```sh
mkdir -p updates
feed="updates/$PERSONOS_UPDATE_CHANNEL.xml"
cp "$candidate" "$feed"
cmp "$candidate" "$feed"
```

After the reviewed file reaches `main`, confirm the public feed matches it byte for byte. Allow for CDN caching. Trigger an optional check notification only when this command succeeds.

```sh
python3.11 -IB Scripts/appcast.py live --require-active --record "$record" --feed "$feed"
```

On a disposable Mac, verify the prior supported direct install sees the right release, can defer, upgrades on confirmation, relaunches, preserves the test library and sees no further offer. Check the other channel stays unchanged.

## Pause and recover

If an update is faulty, stop notifications, mark the affected GitHub release, refresh `origin/main` and prepare a signed pause for that channel. This works even if the DMG has become unavailable.

```sh
withdrawal="$work/pause.xml"
python3.11 -IB Scripts/appcast.py pause --account "${SIGNING_ACCOUNT:?}" --output "$withdrawal"
python3.11 -IB Scripts/appcast.py check --feed "$withdrawal"
```

Review and merge the withdrawal at the same feed path. Confirm with `python3.11 -IB Scripts/appcast.py live --feed "$withdrawal"` and expect `paused`. A pause cannot recall cached, downloaded or installed updates. Do not delete the feed or revert it to an old signed file.

To recover, revert the faulty code if appropriate, test migration and restoration with a matching backup, then ship a freshly signed and notarized release with **both a higher version and a higher build**. Follow the normal flow without `--bootstrap`. A binary downgrade cannot undo a library migration.
