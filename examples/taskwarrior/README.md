# Taskwarrior Done

[简体中文](README.zh-CN.md) · [Worker](connectors/taskwarrior-done/collect.py) · [Permissions](connectors/taskwarrior-done/connector.json) · [Preview](connectors/taskwarrior-done/disclosure.json)

Import completed tasks from a Taskwarrior JSON array. This independent Hub works offline with a saved export. No account, Taskwarrior installation or registration is needed to try the [fictional export](fixtures/taskwarrior-done/input.json).

## Check the Mac import path

From the PersonOS root with the pinned Hub and Python 3.11+, preview first. Review both Python files before trusting them. The last command needs macOS, Swift and an existing Archive runtime with Kristal 0.2.3. Substitute its directory if needed.

```sh
python3.11 -IB Tests/community/check.py
python3.11 -IB Tests/community/check.py --trust-worker
python3.11 -IB Tests/community/check.py --trust-worker --archive-runtime "$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3"
```

The first two checks also run on Linux. Only the last one writes to a disposable Kristal library. Expect **1 add → 0 replay writes → 1 update** with the same item ID. The old grant fails after disconnect and reconnection. Uninstall removes the new grant and preserves the item across a restart. The check calls the Mac scanner directly, without the UI or timer.

For your own selected-file worker, append `--hub PATH --id ID`. Include [these four fixtures](fixtures/taskwarrior-done/) under `fixtures/ID/`. Each input should produce one record for account `demo`, with the same identity and different content. Use fictional data only.

## Verify and pack

From the PersonOS root with the pinned Hub present, use Python 3.11 or newer on macOS or Linux. Review the worker and [Hub publisher](shared/publish.py) before running them. Python runs with your local user permissions.

```sh
python3.11 -IB examples/taskwarrior/test_collector.py
source_dir=examples/taskwarrior
python3.11 -IB Hub/scripts/connector.py check "$source_dir"
python3.11 -IB Hub/scripts/connector.py test "$source_dir" taskwarrior-done --trust-worker
python3.11 -IB Hub/scripts/connector.py pack "$source_dir" taskwarrior-done
```

The test compares two runs with [one expected record](fixtures/taskwarrior-done/expected.posfeed). The ZIP in `dist/` includes only the manifest and declared Python files. To see the custom preview on Mac, use the directory with [index.json](index.json).

## Try in a blank Mac library

1. Under **Connectors → PersonOS Hub → Manage markets**, select this local directory. Review **Taskwarrior Done**, then confirm installation. It requests `local-client` and `selected-files`.
2. Choose **Connect** and select a writable copy of `fixtures/taskwarrior-done/input.json`. Leave the account label blank. Look for **Repair the bike light**. The pending task and annotation stay out.
3. While running, PersonOS checks for file changes every minute. Save the same data again, then edit the completed description and save. Expect one updated item. The source, stable account label and UUID identify it across exports.
4. **Stop collecting** and edit again. The saved item remains unchanged. Uninstall to remove the code. Removing the market alone keeps the installed copy.

Only completed tasks contribute a description, optional project and UTC `end` time (`YYYYMMDDTHHMMSSZ`). Use a regular UTF-8 file up to 8 MiB and at most 10,000 completed tasks. Snapshots contain at most 2,000 tasks per file. An invalid completion or duplicate completed UUID rejects the batch. Missing or reopened tasks never delete saved records.

To adapt this Hub, keep the [MIT notice](LICENSE), edit the worker, disclosure and fixtures, bump the package version, run `python3.11 -IB Hub/scripts/connector.py update "$source_dir"`, then repeat the checks. Installation of an update requires a new connection. The example registration authorizes no publication.
