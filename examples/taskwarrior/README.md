# Taskwarrior Done

[简体中文](README.zh-CN.md) · [Worker](connectors/taskwarrior-done/collect.py) · [Permissions](connectors/taskwarrior-done/connector.json) · [Preview](connectors/taskwarrior-done/disclosure.json)

Import completed tasks from a Taskwarrior JSON array. This independent Hub works offline with a saved export. No account, Taskwarrior installation or registration is needed to try the [fictional export](fixtures/taskwarrior-done/input.json).

## Verify and pack

From the PersonOS root with the pinned Hub present, use Python 3.11 or newer on macOS or Linux. Review the worker and [Hub publisher](shared/publish.py) before running them. Python runs with your local user permissions.

```sh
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

Only completed tasks contribute a description, optional project and UTC `end` time (`YYYYMMDDTHHMMSSZ`). Use a regular UTF-8 file up to 8 MiB and at most 2,000 completed tasks. An invalid completion or duplicate completed UUID rejects the batch. Missing or reopened tasks never delete saved records.

To adapt this Hub, keep the [MIT notice](LICENSE), edit the worker, disclosure and fixtures, bump the package version, run `python3.11 -IB Hub/scripts/connector.py update "$source_dir"`, then repeat the checks. Installation of an update requires a new connection. The example registration authorizes no publication.
