---
title: Develop a collector
description: "Turn a fictional garden log into a PersonOS record with Git and Python 3.11 or later. You can build and test the sample on macOS or Linux without installing the app or signing in."
---

Turn a fictional garden log into a PersonOS record with Git and Python 3.11 or later. You can build and test the sample on macOS or Linux without installing the app or signing in.

## Create a sample

Clone [PersonOS Hub](https://github.com/2049lab/personos-hub) in a writable directory. Make sure the name `my-hub` is available alongside the clone. The first Python command creates your project there.

```sh
git clone https://github.com/2049lab/personos-hub.git
cd personos-hub
python3.11 -IB scripts/connector.py init ../my-hub garden-log
python3.11 -IB scripts/connector.py check ../my-hub
python3.11 -IB scripts/connector.py fixture ../my-hub/fixtures/garden-log/expected.posfeed
```

`check` validates the catalog and manifest. `fixture` validates the expected output. Look for `Verified 1 fixture record(s).` The worker hasn’t run yet.

## Inspect a record

Open `../my-hub/connectors/garden-log/collect.py`. The Mac supplies the collector ID, selected input path, account label and private output directory on standard input. This worker reads one selected file and publishes the complete record in a `.posfeed` file.

```json
[
  {
    "source": "garden-log",
    "account": "demo",
    "id": "garden-1",
    "title": "Window garden",
    "text": "Plant basil.",
    "timestamp": "2026-04-02T09:00:00Z"
  }
]
```

Each record has exactly six nonempty string fields. Keep `source`, `account` and `id` stable across retries. Use the event time with whole seconds and a time zone. Each file covers a single source and account. Keep message text, paths and credentials out of logs.

## Test and package

**The test runs code with your user permissions.** Review the worker and `../my-hub/shared/publish.py`. Once you trust both, run these commands from the same terminal.

```sh
python3.11 -IB scripts/connector.py test ../my-hub garden-log --trust-worker
python3.11 -IB scripts/connector.py pack ../my-hub garden-log
```

Look for `PASS garden-log`. The test checks that the first read produces one record, replay returns the same six values, and removing the temporary input produces no file.

On a test Mac, drag `../my-hub/dist/garden-log-0.1.0.zip` into **Connectors → PersonOS Hub** (连接器 → PersonOS Hub). Confirm installation, select `../my-hub/fixtures/garden-log/input.json` and allow collection. Check that there’s only one **Window garden** record, then disconnect.

After a code change, bump the version in `connector.json` and update the fixtures and the collection preview in `disclosure.json`. Run `python3.11 -IB scripts/connector.py update ../my-hub` to refresh the file hashes. Repeat the checks, test and packaging steps. See the [collector specification](https://github.com/2049lab/personos-hub/blob/main/docs/format.md) and [publishing guide](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md).
