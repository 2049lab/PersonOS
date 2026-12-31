---
title: Node command line
description: "Run Node on one Mac to collect selected conversations and Inbox on another to receive them. The collector exits after each scan. The inbox stays running. Neither needs a model."
---

Run Node on one Mac to collect selected conversations and Inbox on another to receive them. The collector exits after each scan. The inbox stays running. Neither needs a model.

![PersonOS terminal dashboard with fictional sources, sync status and queue activity](../../../../../../docs/images/node-terminal.gif)

## Build each tool

Start with two unpaired test Macs. Keep both signed in, awake and connected to the same LAN or a reachable private network. Follow the [build instructions](../build/) for the tools and Git checkout. The inbox also needs `uv`. You can skip the desktop build.

Start in the root of the PersonOS repository on each Mac. Keep each output directory intact at a stable path. The login services depend on the executables and resources there.

**On the receiving Mac**, build the inbox. It shares the desktop app’s default archive for the same macOS user.

```sh
Scripts/build-node.sh --inbox
cd .build/Inbox
./personos interfaces
```

Choose a private IPv4 address the collector can reach. Replace `192.168.8.21` in both commands below with that address.

**On the Mac with the session logs**, build the collector.

```sh
Scripts/build-node.sh
cd .build/Node
```

## Pair for new conversations only

On the collector, run the command below and leave the terminal open. At first pairing, `codex=new` excludes existing conversations and any future replies to them. Using `codex` alone includes history. Enable each upload source in just one place, either Node or the desktop app.

```sh
./personos pair 192.168.8.21 codex=new
```

Within two minutes, run the following command **on the inbox**. Paste the private request only at the prompt. Keep it out of command arguments and logs.

```sh
./personos accept --bind 192.168.8.21
```

Once the collector reports `Paired for upload only.`, run `./personos start` on the inbox first and then on the collector. This enables both login services. The default scan interval is five minutes.

## Verify a transfer

Start a new Codex conversation with fictional content on the collector. Sync includes the user and assistant text, session ID, title and timestamps. Ordinary conversation text can contain sensitive information.

```sh
./personos sync
./personos status --json
```

Wait for `sync.lastPass` to advance. Check that `sync.delivered` increased and that `sync.pending` and `sync.failures` are both zero. Run `./personos status` on the inbox. Its `Accepted` count should increase by one and stay there if you sync again without changes.

Run `./personos` for the dashboard. Press `?` for shortcuts or `q` to quit. Pause a service with `./personos stop` to keep the pairing and queue. Library reads, file uploads and forwarding text from local connectors require [separate grants](https://github.com/2049lab/PersonOS/blob/main/docs/node.md). [AI access requests](../access/) have their own approval process.
