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
| Direct account connections | Poll every 15 minutes while the app runs, within the approved scope and each service’s limits |
| Export profiles | Check the selected file or folder every minute for changed exports |
| Task feed | Check a selected folder for records produced by an independently authorized job |

Only `index.json.connectors` lists collectors. Access clients and retained adapters are under `support`. The cloud definitions exist for legacy account management and compatibility tests. They do not populate the new connection gallery. Hardware previews remain a separate display list with no collection or authorization action.

## Catalog

See [Hub format v1](https://github.com/2049lab/personos-hub/blob/main/docs/format.md) for package fields, capabilities and indexing. Every bundled connector must be present in the reviewed index. Host builds select known modules explicitly. A new catalog entry cannot add executable code, dispatch an arbitrary command or change existing permissions. Public releases use a clean, pinned checkout and exclude local overlays.

A source must describe its capabilities accurately. Check availability without reading bodies until authorized. For recurring sync, apply the current account and scope at each batch, keep stable upstream identities, persist a cursor only after its batch is durably accepted, and make replay safe. A missing page or temporary error cannot establish deletion. On permission changes stop further reads for the withdrawn scope. Retention follows the source's documented policy. Keep read-only retrieval and writes to personal notes outside the collection interface.

## Develop and update

Clone with `git clone --recurse-submodules https://github.com/2049lab/PersonOS.git`. For an existing checkout run `bash Scripts/prepare-hub.sh`. If the pinned revision changes, save local Hub edits and run `git submodule update --init -- Hub`. A checked-out revision mismatch fails the build without replacing local work.

Change connector sources in the Hub repository, run its checks, then publish that revision. In PersonOS, advance the Git link with `git -C Hub fetch origin`, `git -C Hub checkout --detach <reviewed-sha>` and `git add Hub`. Review the dependency diff with `git diff --cached --submodule=log`, run `python3.11 -IB Tests/checks.py` and the affected integration suites. Reverting the Git link and refreshing the submodule restores the previous source version. Never move a released revision or fetch the branch tip in a build.

Both development and release builds remove private workers, including leftovers from incremental builds. The optional `PERSONOS_PRIVATE_HUB` development setting is for isolated test fixtures only. Register additional markets in the running app. Source addresses and private package files stay in the user's library.

## Mac plugin market

Connectors opens directly to the public market. Choose the market name to switch sources or manage them. Installed packages are visible across sources. The app ships the public [index](https://github.com/2049lab/personos-hub/blob/main/index.json) and validator from the same reviewed commit. Launch uses the local index and saved sources. A user can refresh, add an HTTPS Git repository using system Git credentials, add a local checkout, or preview a local ZIP, directory or manifest. The public source cannot be removed. Removing a source stops updates and retains installed packages.

The [runtime contract](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#installable-packages) permits file profiles and known worker entry points. For profiles the app owns all parsing. For a worker the user must trust the code to run with their full account permissions. Review source and digests before installing. The app never runs repository packagers at runtime. SHA-256 checks content integrity only. There is no publisher signature or automatic update.

The host stores source metadata, versioned payloads, install receipts and folder grants under the local library's `Hub/` directory. It confirms a package digest on installation, checks the file map and verifies worker bytes again at launch. Installing a package grants no data access. Replacing or uninstalling stops the old connection. A new version needs a fresh grant. Saved records remain available after disconnect.

Agent sessions use the local reader and a per-agent switch. The [task feed](https://github.com/2049lab/personos-hub/tree/main/connectors/task-feed) provides an alternative for scheduled producers. A job retains its own authorization, writes complete batches to a dedicated local folder and can be stopped separately. The Mac checks a folder once per minute while running. It ignores hidden files, subdirectories and links. The host replays files on restart using stable record identities. Manually removing an output file never implies a deletion request.

The market separates exported files from services that poll an account without another manual export. Search for an app to see both routes. A file-only grant cannot count as a connected account. See [the review of the previous catalog](https://github.com/2049lab/personos-hub/blob/main/docs/coverage.zh-CN.md).

Scheduled Python workers use the fixed `collect.py` [snapshot protocol](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#scheduled-snapshot-workers). They receive one JSON request over standard input, run with the current user's permissions, and write records into a temporary directory. File jobs check for changes every minute. Account jobs run every 15 minutes. Secrets are held in the Mac Keychain and supplied only to the selected worker during an authorized run. An install never starts a job. Stopping collection revokes the local grant. Revoke provider-side permissions separately.


### Account credentials

The default connection form accepts a service token. First-party adapters can require additional fields such as an authorized channel, file, board or A1 range. Workers receive only their own grant. Microsoft device authorization uses a user-configured public client and requests read access for selected feeds. The host retains the account pin and renewable credential in Keychain and sends a short-lived Graph access token to the installed worker. A personal Microsoft account cannot use the Teams or Planner feeds.

Dropbox, Box, Zoom and Webex workers use a private pipe for OAuth rotation. A provider may replace its refresh token before returning any data. The Mac saves one bounded replacement to the matching Keychain item independently of the later collection result. Stopping mid-refresh or losing Keychain access can require reconnecting. A rotated credential is never imported as a record.
