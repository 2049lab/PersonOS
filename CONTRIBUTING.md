# Contributing to PersonOS

Start with a small change you can reproduce in a blank library. Bug reports, documentation fixes, accessibility improvements and tests are welcome in English or Chinese.

## Before sharing

- Use fictional notes and accounts. Keep recordings, conversations, photos, credentials, signing files and local paths out of commits, issues and screenshots.
- For a possible privacy or security flaw, follow [SECURITY.md](SECURITY.md).
- For changes to storage, permissions or sync, describe what crosses a device or service boundary and how existing records are affected.

## Test your change

From a Git checkout on Linux or macOS, use Python 3.11 or later and Node.js 22 or later.

```sh
python3 -IB Tests/checks.py
```

This checks tracked source files, wheel checksums and design tokens. It runs synthetic connector, WeChat archive, browser and memory tests without an installed app or cloud account. Some fixtures open loopback sockets. The optional Codex CLI installation test is skipped when unavailable.

Pull requests and pushes to main run these checks and parse each Swift source on Linux. The Mac packaging script also runs the Apple sync tests locally. Use **Actions → Checks → Run workflow** for a separate hosted Mac sync test. DMGs are built locally.

For Mac changes, follow the [build instructions](README.md), then run the checks relevant to your change. [iPhone tests](iPhone/README.md) use a clean simulator.

| Area | Command on macOS |
| --- | --- |
| Local sync and conflict resolution | `bash AppleSync/Tests/run.sh` |
| App and library | `bash Tests/run.sh` |
| App lock | `bash Tests/run.sh --lock` |
| Window controls and navigation | `bash Tests/run.sh --tabs` |

## Open a pull request

Explain the user-visible result, add a regression test for a fix and list what you verified. Mention any hardware or services you could not test. Review `git diff --cached` before committing. Keep upstream notices with reused code or assets.
