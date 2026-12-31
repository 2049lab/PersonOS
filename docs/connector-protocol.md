# Connector contract v1

PersonOS builds connectors from the [PersonOS Hub](https://github.com/2049lab/personos-hub) revision pinned in the `Hub` submodule. Listing a package in the catalog or building it grants no access to data.

## Contributing and shipping

[PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md) accepts direct pull requests for official packages. Independent authors [publish from their own repositories](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md). Its [version rules](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#compatibility-and-versioning) apply to both standalone distributions and bundled packages submitted there. Compatible packages can appear on the next market refresh. Native integrations need host support and a reviewed submodule update. Specify the minimum client version and test how the upgrade handles existing permissions and record IDs. Refreshing the catalog grants no new permissions.

## Community publishers

The **Official** badge identifies releases from the PersonOS team. The WeFlow connector ships with the Mac app without the **Official** badge. **View Source** opens the [reviewed Hub copy](https://github.com/2049lab/personos-hub/tree/main/connectors/weflow).

For independently published packages, the default market uses the [listings map](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#community-listings). One public release repository can host several collectors, each with its own ID and distribution permission. The client validates each listing against the exact mirrored manifest and carries its digest through installation confirmation. Local archives and independently added markets retain their own source labels.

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
| [Agent sessions](#agent-sessions) | Per-source sync, authorized editor hooks or a selected session directory |
| Apple Health | Foreground reconciliation with HealthKit anchors while enabled |
| Browser | A clip action, an authorized bookmark event or a supported page observer |
| File import | A user confirms a selected input |
| Local folder | File events and a periodic reconciliation scan |
| WeFlow | Confirmed export import or periodic sync with an authorized local client |
| Calendar & Reminders | Poll selected calendars and lists every 15 minutes while running and unlocked |
| [Mail and Contacts](#mail-and-contacts) | Check selected mailboxes or contacts every 15 minutes while running and unlocked. Background checks leave Mail closed if you quit it. |
| Notes and Things | Check the selected private folder or project every 15 minutes after authorization |
| Export profiles | Check the selected folder every minute for changed exports |

Combine `index.json.connectors` with the optional `index.json.scoped` array for the full list. Mac builds before 22 read the first array only. A package ID must occur at most once across the two arrays. Access clients and retained adapters are under `support`. The cloud definitions exist for legacy account management and compatibility tests. They do not populate the new connection gallery. Hardware previews remain a separate display list with no collection or authorization action.

## Catalog

See [Hub format v1](https://github.com/2049lab/personos-hub/blob/main/docs/format.md) for package fields, capabilities and indexing. Every bundled connector must be present in the reviewed index. Host builds select known modules explicitly. A new catalog entry cannot add executable code, dispatch an arbitrary command or change existing permissions. Public releases use a clean, pinned checkout and exclude local overlays.

Each source must describe its capabilities accurately.

- Check availability without reading content until the user authorizes access. Stop reading any scope as soon as the user withdraws it.
- For each sync batch, check the current account and permissions. Keep source IDs stable so retries are safe. Save the cursor only after committing the batch.
- Never infer deletion from a missing page or temporary error. Follow the source’s documented retention policy.
- Keep read-only queries and writes to personal notes outside the collection interface.

## Develop and update

Clone with `git clone --recurse-submodules https://github.com/2049lab/PersonOS.git`. For an existing checkout run `bash Scripts/prepare-hub.sh`. If the pinned revision changes, save local Hub edits and run `git submodule update --init -- Hub`. A checked-out revision mismatch fails the build without replacing local work.

Change connector sources in the Hub repository, run its checks, then publish that revision. In PersonOS, advance the Git link with `git -C Hub fetch origin`, `git -C Hub checkout --detach <reviewed-sha>` and `git add Hub`. Review the dependency diff with `git diff --cached --submodule=log`, run `python3.11 -IB Tests/checks.py` and the affected integration suites. Reverting the Git link and refreshing the submodule restores the previous source version. Never move a released revision or fetch the branch tip in a build.

Both development and release builds remove private workers, including leftovers from incremental builds. The optional `PERSONOS_PRIVATE_HUB` development setting is for isolated test fixtures only. Register additional markets in the running app. Source addresses and private package files stay in the user's library.

## Mac plugin market

Open **Connectors** to browse the public market. Click the market name to manage or switch sources. Installed packages stay visible across sources. The app bundles the public [index](https://github.com/2049lab/personos-hub/blob/main/index.json) and validator from the same reviewed commit. Launch uses the local index and saved sources. A user can refresh, add an HTTPS Git repository using system Git credentials, add a local checkout, or preview a local ZIP, directory or manifest. The public source cannot be removed. Removing a source stops updates and retains installed packages.

### Update reminders

From build 26 the Mac checks registered markets every six hours by default while the workspace runs. A due check starts 30 seconds after workspace startup or when Connectors opens. In the market name menu, choose **更新检查** to change the interval (6 hours to 1 week), turn automatic checks off, or opt into macOS notifications. A manual refresh also resets the deadline. A failed source retains its last catalog and the app retries after 30 minutes.

Only compatible updates from the installed source appear. The sidebar dot marks unseen versions. Viewing the updates clears the relevant dot without installing anything. The update count opens **已安装 → 可更新** across markets. A system notification shows only the count and opens the same list through the normal app lock. The app remembers seen and notified versions separately for each market and collector across restarts. A local ZIP has no update feed. Select the newer ZIP manually or [publish a market](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md) for recurring checks.

### Installation and permissions

The [runtime contract](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#installable-packages) permits file profiles and known worker entry points. For profiles the app owns all parsing. For a worker the user must trust the code to run with their full account permissions. Review source and digests before installing. The app never runs repository packagers at runtime. SHA-256 checks content integrity only. Installation always needs confirmation. Packages do not carry publisher signatures.

The host stores source metadata, versioned payloads, install receipts and folder grants under the local library's `Hub/` directory. It confirms a package digest on installation, checks the file map and verifies worker bytes again at launch. Installing a package grants no data access. Replacing or uninstalling stops the old connection. A new version needs a fresh grant. Saved records remain available after disconnect.

The import center processes a batch after the user confirms it. The six export folder profiles check the selected folder every minute for calendar, contact, email, note, table or transcript files. They skip hidden files, links and subdirectories. New records require another export from the source.

Scheduled Python snapshot workers use the fixed `collect.py` [protocol](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#scheduled-snapshot-workers). They receive one JSON request over standard input, run with the current user’s permissions and write records to a temporary directory. Workers receive only the credentials needed for the authorized job. Stopping collection revokes the local grant. Revoke provider-side permissions separately.

### Removed from the default market

The default Hub catalog contains 26 collectors, including the import center and six export folder profiles. Three support packages (`agent-access`, `cloud-apps` and `sayver`) are tracked separately. [Optional Mac integrations](#optional-mac-integrations) fall outside this count.

The 109 retired Hub collectors stay out of discovery and search, including when a cached catalog is used. Manage or remove existing installations under **Installed**. Saved records stay in the library. Stop any separately scheduled jobs at their source.

### Agent sessions

Setup and **Connectors → Agent Chats** share one availability check. Discovery grants no access, installs no plugins and imports no messages. Authorize each source separately.

- **Built-in readers** can import history and new conversations from Codex, Claude Code, DeepSeek Harness, Hermes, OpenClaw, OpenCode, Gemini CLI and Kimi CLI. The Codex and Claude Code plugins are optional.
- **Optional Hub packages** require installation and a separate grant. Cursor and TRAE China capture new turns only. GitHub Copilot reads the selected CLI session directory or a single VS Code workspace’s `chatSessions` directory. Detection checks for local configuration or candidate files. It does not establish that any conversation is readable.

### Selecting a scope

The host binds each directory grant to the selected folder. Notes and Things use macOS Automation to list private folders or projects. The user picks one entry without entering an ID. Only after confirmation does the worker read its contents. Locked notes are skipped. Calendar & Reminders requires separate grants for the two apps and an explicit choice of calendars and lists.

Cursor and TRAE ask for a separate opt-in before installing editor hooks. New prompt and visible reply pairs can be queued while PersonOS is closed. Stop or remove the collector to unregister the receiver. Retained originals and completed local events remain on disk. Updating a managed hook removes its previous registration and requires a new authorization.

Git Activity checks local repositories. The Mac suggests an author email from the selected repository or Git configuration. Confirm or edit it before granting access. Git Activity 0.2 and later versions accept one to five comma-separated author addresses. Matching uses the exact email address.

### Mail and Contacts

The Mac app includes both readers. Hub supplies their manifests and field descriptions. Grant each system permission separately, select a scope and preview up to three records before confirming sync.

- **Mail** (`apple-mail`, source `mail`) uses macOS Automation to list mailboxes in enabled Mail accounts. Choose up to 16 mailboxes. The first sync covers the past seven days, followed by new mail. It saves subjects, receipt times and links back to Mail when a supported message ID is available. Senders are optional. It skips bodies and attachments.
- **Contacts** (`apple-contacts`, source `contacts`) reads names and organizations to populate the picker after authorization. Nothing is preselected. Select a source, a group or individual contacts. Sync saves names and organizations for that selection, with separate options for phone numbers and email addresses. A source includes future additions. Cards from different accounts remain separate.

### Optional Mac integrations

The default build ships without account credentials. The Mac checks availability separately from the Hub index.

- **GitHub** appears when the Mac detects a trusted local GitHub CLI (`gh`) installation and a GitHub.com login in Keychain. It uses the CLI’s signed-in account to check up to eight selected repositories for the latest 100 issues and pull requests involving you, including review requests. Records include title, status, update time and a link.
- **[1Password](#1password)** is an official PersonOS collector for finding selected Login items on this Mac.

### 1Password

Install the official 1Password 8 desktop app and CLI (`op`). PersonOS supports `~/.local/bin/op`, `/usr/local/bin/op` and Homebrew installations. In 1Password, enable [Settings → Developer → Integrate with 1Password CLI](https://www.1password.dev/cli/app-integration).

Open **Connectors → Local & Automation → 1Password** or search for **1Password**. Choose an account and vault, select Login items and confirm. Repeat for other vaults. Search saved titles inside the collector to reopen an item in 1Password. Changes and refreshes are manual.

**Titles can contain sensitive information.** 1Password authorizes the CLI at the account level. PersonOS enforces the field limits. Only user actions trigger `op account list`, `op vault list` or [`op item list --categories Login --account <account> --vault <vault>`](https://www.1password.dev/cli/reference/management-commands/item#item-list). PersonOS decodes Login titles and IDs, discards other item metadata and never calls `op item get` or reads passwords, one-time codes or notes.

A dedicated local Keychain entry holds the selected titles and account, vault and item IDs. Preferences store only a connection flag. The index stays out of the archive, AI and device sync. Disconnecting removes only the local index. **Settings → Privacy → 1Password Private Links** remains independent.

### Legacy accounts

Users can [manage existing cloud accounts](cloud-connectors.md#管理与撤销) and revoke provider access separately. Legacy account previews remain independent of the Mac integrations above. The browser extension has its own [local registration](#browser-registration).

### Connection preview and local policies

Build 24 reads optional [collection previews](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#connection-preview) from the selected catalog. Before you connect, the app shows the required inputs, fields it will save, sync frequency and a sample record. The cache and installation receipt keep the preview with its package. When the manifest matches a bundled package, the client uses the reviewed preview. Previews grant no permissions.

A custom [record policy](https://github.com/2049lab/personos-hub/blob/main/docs/customize.md) runs as part of the installed worker before import. Local variants are installed as ordinary single-collector ZIPs. The manifest pins all original and custom code. Connection permissions, validation, stable IDs and the grant lifecycle also apply to customized packages.

For legacy mail workers that implement the [progress protocol](https://github.com/2049lab/personos-hub/blob/main/docs/format.md#mail-progress-for-mac-build-24-and-later), the host commits progress to the current grant after all accepted records have been written. A failed run replays from the prior checkpoint. Empty batches can advance, including batches where a user policy dropped every record. Disconnecting or replacing the grant discards its checkpoint.
