# Connector contract v1

PersonOS builds its reviewed source connectors from [PersonOS Hub](https://github.com/2049lab/personos-hub). The `Hub` Git submodule fixes the exact revision. A catalog describes available source packages. Listing a package or building one never grants access to data.

## Ownership

| Hub | Host |
| --- | --- |
| Source discovery, parsers, upstream API adapters, source-specific file formats and assets | Account and scope selection, permission prompts, scheduling, credential storage, persistence and revocation |
| Agent plugin manifests, end-of-turn hooks and read request clients | Agent authentication, local approval and audit |
| HealthKit type mapping, anchored queries and sample conversion | iPhone authorization, anchor persistence and paired transfer |
| Browser extension and native message client | Native bridge, origin check and archive writes |

Each source retains its actual interface. Swift adapters compile into their host target. The Go reader, Python worker, browser native messaging and Node adapters keep their existing request and result formats. One-time file imports do not schedule recurring reads. Cloud preview does not import a timeline. Approval to read PersonOS is independent from permission to collect a conversation.

## Collection

A collector starts with a specific event (`triggered`), a host timer (`scheduled`), or a live subscription (`continuous`). Examples include an explicit import, a periodic sync and a filesystem watcher. Multiple modes may coexist. A timer can recover missed events. A collector does not accept a prompt, a chat query or a free-form tool invocation. Availability checks, setup previews and scope selection do not publish records.

| Source package | Current trigger |
| --- | --- |
| Agent sessions | End-of-turn notification, explicit import and periodic reconciliation |
| Apple Health | Foreground reconciliation with HealthKit anchors while enabled |
| Browser | A clip action, an authorized bookmark event or a supported page observer |
| File import | A user confirms a selected input |
| Local folder | File events and a periodic reconciliation scan |
| WeFlow | Confirmed export import or periodic sync with an authorized local client |

Only `index.json.connectors` lists collectors. Access clients and retained adapters are under `support`. The cloud definitions exist for legacy account management and compatibility tests. They do not populate the new connection gallery. Hardware previews remain a separate display list with no collection or authorization action.

## Catalog

See [Hub format v1](https://github.com/2049lab/personos-hub/blob/main/docs/format.md) for package fields, capabilities and indexing. Every bundled connector must be present in the reviewed index. Host builds select known modules explicitly. A new catalog entry cannot add executable code, dispatch an arbitrary command or change existing permissions. Public releases use a clean, pinned checkout and exclude local overlays.

A source must describe its capabilities accurately. Check availability without reading bodies until authorized. For recurring sync, apply the current account and scope at each batch, keep stable upstream identities, persist a cursor only after its batch is durably accepted, and make replay safe. A missing page or temporary error cannot establish deletion. On permission changes stop further reads for the withdrawn scope. Retention follows the source's documented policy. Keep read-only retrieval and writes to personal notes outside the collection interface.

## Develop and update

Clone with `git clone --recurse-submodules https://github.com/2049lab/PersonOS.git`. For an existing checkout run `bash Scripts/prepare-hub.sh`. If the pinned revision changes, save local Hub edits and run `git submodule update --init -- Hub`. A checked-out revision mismatch fails the build without replacing local work.

Change connector sources in the Hub repository, run its checks, then publish that revision. In PersonOS, advance the Git link with `git -C Hub fetch origin`, `git -C Hub checkout --detach <reviewed-sha>` and `git add Hub`. Review the dependency diff with `git diff --cached --submodule=log`, run `python3.11 -IB Tests/checks.py` and the affected integration suites. Reverting the Git link and refreshing the submodule restores the previous source version. Never move a released revision or fetch the branch tip in a build.

Local development builds may opt in with `PERSONOS_PRIVATE_HUB=/absolute/path/to/reviewed-checkout bash Scripts/build.sh`. This executes that checkout's packager after validating its v1 catalog. Only use a trusted revision. The host stages a fixed set of files, clears them on a default rebuild and ignores this setting for a public distribution. The private checkout is never discovered, fetched or recorded by the public project.

This is a source distribution contract. Installing arbitrary packages at runtime, remote catalog subscriptions, package signing and automatic updates require a separate runtime design.
