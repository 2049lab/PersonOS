---
title: Testing and contributions
sidebar:
  label: Tests and contributions
description: "Start with one fictional record. Reproduce the problem, write down the expected behavior and check the same input after your change. Issues and pull requests are welcome in English or Chinese."
---

Start with one fictional record. Reproduce the problem, write down the expected behavior and check the same input after your change. Issues and pull requests are welcome in English or Chinese.

## Choose a repository

| Change | Where to contribute |
| --- | --- |
| Mac or iPhone app, permissions, sync, retrieval adapters and integration tests | [PersonOS](https://github.com/2049lab/PersonOS/blob/main/CONTRIBUTING.md) |
| Official collectors, parsers or packaging tools | [PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md) |
| Community collector | The publisher’s repository in the collector details. For a new project, start with the [sample collector](../collector/) |
| Memory and retrieval algorithms | [TiMem](https://github.com/2049lab/timem#development) |

For new permissions, broader read access, changes to record IDs or a new runtime, [propose the interface in Hub](https://github.com/2049lab/personos-hub/issues/new?template=design.yml) first. If the client’s behavior changes, update the [host contract](https://github.com/2049lab/PersonOS/blob/main/docs/connector-protocol.md) and link the pull requests in both repositories.

## Run the cross-platform checks

Use Git, Python 3.11 or later and Node.js 22 or later on Linux or macOS. Run both commands from the root of your PersonOS Git clone. You can run these checks without the app, an account or a signing certificate.

```sh
python3.11 -IB Tests/checks.py
Tests/retrieval.sh
```

- [Source checks](https://github.com/2049lab/PersonOS/blob/main/Tests/checks.py) fetch the pinned Hub submodule if it’s missing. They check tracked files, design tokens and localization resources, then run connector, browser and memory tests. Some tests open loopback sockets.
- [Retrieval tests](https://github.com/2049lab/PersonOS/blob/main/Tests/retrieval.sh) install pinned dependencies in `.build/retrieval-tests` on first use. They exercise source restrictions, ranking, citation offsets and withdrawal in a temporary library.

Both commands should exit with status 0. [Continuous integration](https://github.com/2049lab/PersonOS/blob/main/.github/workflows/checks.yml) also parses each Swift file on Linux.

## Check a Mac change

Follow the [build instructions](../build/) to prepare your Mac, then run the tests that cover your changes.

| Area | Command from the repository root |
| --- | --- |
| App and library | `bash Tests/run.sh` |
| Locking and unlocking | `bash Tests/run.sh --lock` |
| Read approvals, denials and cancellation | `bash Tests/run.sh --access` |
| Local sync and conflict resolution | `bash AppleSync/Tests/run.sh` |

## Before you submit

Review `git diff --cached`. Describe what changes for users, how to reproduce it, which tests passed and which devices you couldn’t check. For storage and sync changes, explain what leaves each device and what happens to existing records.

Use fictional records in examples and screenshots. Report suspected unauthorized access or data exposure [privately](https://github.com/2049lab/PersonOS/blob/main/SECURITY.md). Keep logs, credentials and pairing codes out of public reports.
