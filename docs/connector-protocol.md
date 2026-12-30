# Connector contract v1

PersonOS builds its reviewed source connectors from [PersonOS Hub](https://github.com/2049lab/personos-hub). The `Hub` Git submodule fixes the exact revision. A catalog describes available source packages. Listing a package or building one never grants access to data.

## Contributing and shipping

[PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md) accepts direct pull requests for official packages. Independent authors [publish from their own repositories](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md). Its [version rules](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#compatibility-and-versioning) apply to both standalone distributions and bundled packages submitted there. A compatible package can reach the market on refresh. A native integration needs host support and a reviewed submodule update. Include the minimum client version and test the transition from the previous grant and record identity. Catalog updates alone confer no new permissions.

## Community publishers

The default market distinguishes official packages from community releases through the optional [listings map](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#community-listings). It serves the reviewed files directly. The client validates the listing against the exact mirrored manifest and carries its digest through installation confirmation. Only the default source can present this attribution. Local archives and independently added markets retain their own source labels.

The market menu can prefill the GitHub publication form with an explicitly entered public repository, collector ID, version and optional directory. GitHub handles the final submission. Users can search by publisher and inspect the pinned source, releases, feedback link, permissions and record preview before installation. For updates, the confirmation sheet highlights added permissions and shows the previous scope in details.

An installed default-market receipt retains its publisher and selected version. A change of owner, repository or subdirectory requires removal, explicit reinstallation and a new grant. A refreshed market omits withdrawn community releases even if they were in the offline seed. Installed copies remain visible for removal. An existing independent installation can continue taking updates from its own source after the ID enters the default catalog.

## Ownership

| Hub | Host |
| --- | --- |
| Source discovery, parsers, upstream API adapters, source-specific file formats and assets | Account and scope selection, permission prompts, scheduling, credential storage, persistence and revocation |
| Agent plugin manifests, end-of-turn hooks and read request clients | Agent authentication, local approval and audit |
| HealthKit type mapping, anchored queries and sample conversion | iPhone authorization, anchor persistence and paired transfer |
| Browser extension and native message client | Native bridge, origin check and archive writes |

Each source retains its actual interface. Swift adapters compile into their host target. The Go reader, Python worker, browser native messaging and Node adapters keep their existing request and result formats. One-time file imports do not schedule recurring reads. Cloud preview does not import a timeline. Approval to read PersonOS is independent from permission to collect a conversation.

## Browser registration

Chrome and Dia each have their own native messaging manifest. The Mac registers only the selected browser on an explicit setup action. The development installer without `--app-only` requests both. The manifest and compiled bridge accept exactly `chrome-extension://kcfaekcoilogeijnbcdoimegpgaapcip/` (store and public preview) and `chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/` (development). Only the original development-only manifest pointing to the same helper is migrated. No browser profile settings are read to infer installation.

An enabled v1 ping can update an empty local file's modification time. The parent app bundle identifies the browser for this diagnostic only. An unknown parent leaves the status unconfirmed. The bridge never uses this information to grant access. A paused channel still answers ping with `enabled: false` and rejects all clip operations. Existing archive IDs and native request formats are unchanged.

The Mac stages the [public 0.5.3 preview](https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/PersonOS-Chrome-Extension-0.5.3.zip) separately from the older pinned Hub development build. [The staging script](../Scripts/prepare-browser.py) verifies the archive digest before extraction and updates the bundled catalog and disclosure. For an offline rebuild, set `PERSONOS_BROWSER_ZIP` to a byte-identical copy. Run `bash Tests/browser-extension.sh` to check the installer and native host in a disposable home.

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

Combine `index.json.connectors` with the optional `index.json.scoped` array for the full list. Mac builds before 22 read the first array only. A package ID must occur at most once across the two arrays. Access clients and retained adapters are under `support`. The cloud definitions exist for legacy account management and compatibility tests. They do not populate the new connection gallery. Hardware previews remain a separate display list with no collection or authorization action.

## Catalog

See [Hub format v1](https://github.com/2049lab/personos-hub/blob/main/docs/format.md) for package fields, capabilities and indexing. Every bundled connector must be present in the reviewed index. Host builds select known modules explicitly. A new catalog entry cannot add executable code, dispatch an arbitrary command or change existing permissions. Public releases use a clean, pinned checkout and exclude local overlays.

A source must describe its capabilities accurately. Check availability without reading bodies until authorized. For recurring sync, apply the current account and scope at each batch, keep stable upstream identities, persist a cursor only after its batch is durably accepted, and make replay safe. A missing page or temporary error cannot establish deletion. On permission changes stop further reads for the withdrawn scope. Retention follows the source's documented policy. Keep read-only retrieval and writes to personal notes outside the collection interface.

## Develop and update

Clone with `git clone --recurse-submodules https://github.com/2049lab/PersonOS.git`. For an existing checkout run `bash Scripts/prepare-hub.sh`. If the pinned revision changes, save local Hub edits and run `git submodule update --init -- Hub`. A checked-out revision mismatch fails the build without replacing local work.

Change connector sources in the Hub repository, run its checks, then publish that revision. In PersonOS, advance the Git link with `git -C Hub fetch origin`, `git -C Hub checkout --detach <reviewed-sha>` and `git add Hub`. Review the dependency diff with `git diff --cached --submodule=log`, run `python3.11 -IB Tests/checks.py` and the affected integration suites. Reverting the Git link and refreshing the submodule restores the previous source version. Never move a released revision or fetch the branch tip in a build.

Both development and release builds remove private workers, including leftovers from incremental builds. The optional `PERSONOS_PRIVATE_HUB` development setting is for isolated test fixtures only. Register additional markets in the running app. Source addresses and private package files stay in the user's library.

## Mac plugin market

Connectors opens directly to the public market. Choose the market name to switch sources or manage them. Installed packages are visible across sources. The app ships the public [index](https://github.com/2049lab/personos-hub/blob/main/index.json) and validator from the same reviewed commit. Launch uses the local index and saved sources. A user can refresh, add an HTTPS Git repository using system Git credentials, add a local checkout, or preview a local ZIP, directory or manifest. The public source cannot be removed. Removing a source stops updates and retains installed packages.

### Update reminders

From build 26 the Mac checks registered markets every six hours by default while the workspace runs. A due check starts 30 seconds after workspace startup or when Connectors opens. In the market name menu, choose **更新检查** to change the interval (6 hours to 1 week), turn automatic checks off, or opt into macOS notifications. A manual refresh also resets the deadline. A failed source retains its last catalog and the app retries after 30 minutes.

Only compatible updates from the installed source appear. The sidebar dot marks unseen versions. Viewing the updates clears the relevant dot without installing anything. The update count opens **已安装 → 可更新** across markets. A system notification shows only the count and opens the same list through the normal app lock. The app remembers seen and notified versions separately for each market and collector across restarts. A local ZIP has no update feed. Select the newer ZIP manually or [publish a market](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md) for recurring checks.

### Installation and permissions

The [runtime contract](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#installable-packages) permits file profiles and known worker entry points. For profiles the app owns all parsing. For a worker the user must trust the code to run with their full account permissions. Review source and digests before installing. The app never runs repository packagers at runtime. SHA-256 checks content integrity only. Installation always needs confirmation. Packages do not carry publisher signatures.

The host stores source metadata, versioned payloads, install receipts and folder grants under the local library's `Hub/` directory. It confirms a package digest on installation, checks the file map and verifies worker bytes again at launch. Installing a package grants no data access. Replacing or uninstalling stops the old connection. A new version needs a fresh grant. Saved records remain available after disconnect.

Agent sessions use the local reader and a per-agent switch. The [task feed](https://github.com/2049lab/personos-hub/tree/main/connectors/task-feed) provides an alternative for scheduled producers. A job retains its own authorization, writes complete batches to a dedicated local folder and can be stopped separately. The Mac checks a folder once per minute while running. It ignores hidden files, subdirectories and links. The host replays files on restart using stable record identities. Manually removing an output file never implies a deletion request.

The market separates exported files from services that poll an account without another manual export. The default Mac gallery leaves file imports and three limited activity feeds (Google Meet, Dropbox and Box) out of recommendations. Search or choose a category to find them. Installed packages and available updates remain accessible. A file-only grant cannot count as a connected account. See [the review of the previous catalog](https://github.com/2049lab/personos-hub/blob/main/docs/coverage.zh-CN.md).

Scheduled Python workers use the fixed `collect.py` [snapshot protocol](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#scheduled-snapshot-workers). They receive one JSON request over standard input, run with the current user's permissions, and write records into a temporary directory. The Mac checks file and directory jobs every minute. Directory jobs re-read nested changes even when the parent timestamp is unchanged. Most account jobs run every 15 minutes. Zhihu requires billing acknowledgement and persists the last attempt across launches to limit calls to one per 24 hours. Secrets are held in the Mac Keychain and supplied only to the selected worker during an authorized run. An install never starts a job. Stopping collection revokes the local grant. Revoke provider-side permissions separately.


### Selecting a scope

Build 22 recognizes the four [scoped worker contracts](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#connection-forms-in-mac-build-22). The host binds each directory grant to the selected folder identity. Local app and signed-in CLI workers receive the user's chosen scope or identity. Account workers receive their own token and account label or resource ID. Check the package guide for time windows, paging limits and required external software.

Cursor and TRAE ask for a separate opt-in before installing editor hooks. New prompt and visible reply pairs can be queued while PersonOS is closed. Stop or remove the collector to unregister the receiver. Retained originals and completed local events remain on disk. Updating a managed hook removes its previous registration and requires a new authorization.

Mac build 23 accepts one to five comma-separated addresses for Git Activity 0.2 and later. Matching uses the exact author email and each address keeps its original identity. Older packages retain a single-address form.

For Memos, Audiobookshelf, linkding and Home Assistant the Mac asks for an HTTPS instance. Use the exact base address including any path prefix. Changing it clears the token. For linkding supply a stable account label and for Home Assistant specify the permitted entity IDs. Build 22 takes the combined value in the account field. See the [instance contract](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#instance-connections).

### Account credentials

The default connection form accepts a service token. GitLab 0.3.0 supports one HTTPS instance per connection. Changing the instance clears the token, and each instance has a separate record namespace. First-party adapters can require additional fields such as an authorized channel, file, board or A1 range. Workers receive only their own grant. Microsoft device authorization uses a user-configured public client and requests read access for selected feeds. The host retains the account pin and renewable credential in Keychain and sends a short-lived Graph access token to the installed worker. A personal Microsoft account cannot use the Teams or Planner feeds.

Dropbox, Box, Zoom and Webex workers use a private pipe for OAuth rotation. A provider may replace its refresh token before returning any data. The Mac saves one bounded replacement to the matching Keychain item independently of the later collection result. Stopping mid-refresh or losing Keychain access can require reconnecting. A rotated credential is never imported as a record.

### Connection preview and local policies

Build 24 reads optional [collection previews](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#connection-preview) from the selected catalog. The client displays the inputs, stored fields, cadence and a fictional record at connection time. The cache and installation receipt keep the preview with its package. When the manifest matches a bundled package, the client uses the reviewed preview. Previews grant no permissions.

A custom [record policy](https://github.com/2049lab/personos-hub/blob/main/docs/customize.md) runs as part of the installed worker before import. Local variants are installed as ordinary single-collector ZIPs. The manifest pins all original and custom code. Connection permissions, validation, stable IDs and the grant lifecycle also apply to customized packages.

New official mailbox connections keep the subject and reception time by default. Selecting the sender adds the From value to the saved record. The selected fields are part of the grant. Local policy packages receive the original metadata feed and choose their own output.

For mail workers that implement the [progress protocol](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#mail-progress-for-mac-build-24-and-later), the host commits progress to the current grant after all accepted records have been written. A failed run replays from the prior checkpoint. Empty batches can advance, including batches where a user policy dropped every record. Disconnecting or replacing the grant discards its checkpoint.
