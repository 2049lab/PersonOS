# Shared local retrieval

The Mac search field and approved local Agent requests both use Kristal’s `PassageMemory`. The original archive remains the source of truth. Its pipeline stays off. A separate, rebuildable Kristal SQLite directory under the private PersonOS support folder holds their shared vectors. See [native indexing](native-index.md) and [authorized inputs](search-sources.md).

After installing the Mac app in `~/Applications`, run `bash Scripts/install-retrieval.sh` on Apple silicon. This provisions the local encoder and a per-user background job, `com.personos.kristal-retrieval`. The job checks the current grant and input fingerprints at login and every two minutes. The interactive worker handles updates while it owns the database. Use `bash Scripts/install-embeddings.sh` for on-demand operation without the scheduled job. Only installation needs a network connection. The script pins the Qwen3 Embedding 0.6B Q8_0 weights and llama.cpp runtime and verifies both downloads. The encoder runs on demand on a private Unix socket. It uses last-token pooling, truncates to 512 dimensions and normalizes. The query instruction applies only to queries. A different model, dimension or representation requires reindexing. Search never sends material to a remote model.

The background task compares versions and authorization against the last successful snapshot. A dedicated writer supplies Kristal with the revision and version maps, original revisions and reading IDs. It skips the desktop text inventory. It reuses materialized messages and media descriptions until the next publication check. The interactive worker reuses a clean inventory while the source stamp and lease stay current. Each block of a versioned passage has its own vector. The durable store keeps reference metadata for mapping the vector back to its original.

For completed readings the index uses the title and summary together, each grounded statement, each follow-up question and each validated quotation separately. Long passages are split into windows of up to 480 characters with 48 characters of overlap. Windows stay within a single passage and carry its references. A quotation hit points to that message, even when the summary cites a different message. The complete quotation is also available to TiMem for literal matches. All authorized originals also provide a title and bounded source chunks, including turns with no L2 citation. A reading and its original have independent fingerprints in one collection. Each winning conversation passage may carry several references. The client verifies the message ID, speaker and timestamp of each distinct turn. L1 counts are not searchable claims. Changed inputs replace affected vectors. A reading snapshot that changes during enumeration must be retried. It cannot invalidate the index as if the complete set of readings were empty. Before each write only that batch loses its published fingerprints. Queries exclude any previous fingerprint that differs from the current input. Withdrawn items leave the active index. Only records whose current permissions, identifiers and revisions still match are eligible, including while updates are running. The on-disk synchronization manifest contains only fingerprints and identifiers.

Search begins with the first nonempty input. Ordinary questions use the same hybrid Kristal context on the desktop and in Agent approval, even on a full page of literal matches. The desktop can show provisional results while the context request is in flight. Both consumers pin the first direct result, show up to three other leading context matches, then fill the page with remaining distinct results. Direct results also receive their matching evidence. TiMem fuses scoped text and vector candidates by reciprocal rank. Tags and direct archive lookups retain their existing filters. The client supplies a scoped set of visible item IDs and versions. It reads originals again before displaying or sharing an excerpt. An incomplete index, unavailable encoder or unsupported system leaves exact lookups and eligible TiMem text matches usable. A fresh installation can serve these while the background job runs. Model inference and index construction run outside the UI thread. Once an index exists, the worker refreshes changed sessions in the background and immediately searches records with matching versions. Small newly captured notes can join the current lookup.

[Agent requests](../Connectors/README.md) keep their separate approval and visibility rules. The local search process has no network listener. The Agent never receives the index, vectors or an unapproved summary. Related excerpts require one-time approval. Existing time-limited grants and automatic reads remain limited to the literal scope. The paired client and Studio use the same service on the Mac that holds the source.

Small writes wait up to 1.5 seconds before returning available text matches.
If a small, empty index is starting its first encoder and text finds nothing,
the search can use the rest of a single 5.5 second startup budget for that
write. Subsequent queries cannot renew the deadline. Large updates run in the
background. A timed-out writer continues without holding up later searches.

## Prepared evidence and store ownership

Each search worker owns one `kristal.starter.passages.PassageMemory`. The owner
supplies the authorized item fingerprints and versions to `prepare`. Its loader
dates each changed L2 `PassageSource` by its latest citation and uses the
reading ID to break ties.
The original loader supplies authorized windows independently of the reading. The original fingerprint remains stable across edits confined to an existing reading. The session
CLI prepares just the supplied readings and uses the same `context` method.

The host holds an exclusive file lock on the owner’s `KristalRetrieval` directory
while connected. If another worker holds the lock or the encoder is unavailable,
prepared text is still searchable. A scheduled writer yields at a batch boundary to a waiting reader. If the model has been removed, the owner still prunes withdrawn and revised documents from an existing index. Once connected, `sync_vectors` requests only
changed documents. It can run in the background while `context` searches ready
items. A background writer checks its original authorization and revisions before
publishing each batch. Only the foreground caller changes the prepared snapshot.

The interactive process releases its directory lease after ten idle seconds once outstanding work has finished. It may remain alive for five minutes. A scheduled pass checks the original sources and permissions, then verifies the L2 inputs awaiting publication. Unrelated new readings can wait for the next batch. Delivery still checks the complete authorized view. The single JSON line from `--sync` distinguishes `current`, `busy`, `yielded`, `offline` and `pending`. A zero exit code alone does not indicate freshness.

Kristal routes the query through its external memory model to TiMem. A disposable
in-memory ledger associates opaque handles with authorized item versions. Both
text and vector matches receive their returned segment ID from this ledger.
The vector store’s historical embedding segment stays internal. PersonOS checks
the returned item and version before resolving the passage or window to a
citation, then checks the snapshot again before delivery. Explicit codes require
whole identifiers. Multiple cues must occur in one passage. The ledger and its
handles expire with the worker. Search does not create a plaintext journal.

### Local builds

Use the prepared retrieval wheels for the two versions pinned in
[`requirements.txt`](../Mac/Kristal/requirements.txt). The original releases
lack the required retrieval interfaces. Set the paths before running the Mac,
distribution or standalone inbox build. These commands assume both artifacts
are in `.build/retrieval-wheel`.

```sh
export KRISTAL_WHEEL="$PWD/.build/retrieval-wheel/kristal-0.2.3-6speed-py3-none-any.whl"
export TIMEM_WHEEL="$PWD/.build/retrieval-wheel/timem_core-0.6.1-6speed-py3-none-any.whl"
```

The Mac development build and `Scripts/session_memory/install.sh` share
`Runtime/kristal-0.2.3/bin/python`. Once provisioned, this interpreter can be
reused without the wheel variables. The distribution and inbox builds assemble
a clean `Runtime/Archive` each time and need both inputs. The build checks the prepared-original interface, scoped text and vector search,
and the offline withdrawal support in both packages. Run the session-memory
installer after provisioning the development runtime.

## Background preparation

A single search worker serves the unlocked desktop and manual Agent requests.
With visible originals, the Mac can send a private `warm` request after unlock
or on search focus. It starts background work and acknowledges it without
running a query or returning evidence. Repeated requests share the in-flight
preparation. A real search reuses that work and validates its own scope and
snapshot. Optional encoder startup and Kristal's vector preload overlap passage
preparation. A missing model or busy vector collection leaves text available.
Locking or quitting closes the worker. Five minutes of inactivity releases its
model and caches. A later request can start another worker.

The local encoder uses two slots with 2,048 tokens per slot. The window format
and embedding dimensions stay unchanged. Increasing the context allocation
raises idle memory even with no active inference. Preloading does not encode
a dummy question, and an empty source snapshot never starts the encoder.

## Message and gallery evidence

The desktop and manually reviewed local Agent queries request the same passage collection. The source adapter supplies one original per visible WeChat message and one per visible gallery asset. A message window includes its conversation and sender for literal matching. The embedding uses the message body alone. Only the verified message body can become an excerpt. Gallery windows stay within a caption, OCR region, label, transcript, title or note. Apple Vision classification identifiers have local [Simplified Chinese names](../Mac/Kristal/vision-zh-Hans.json).
The source adapter appends these names to classification text for both lexical and vector search. The evidence
retains the original labels and frame time. Unknown identifiers pass through unchanged. Changing a translation
updates only affected source fingerprints on the next index refresh. OCR, subtitles and speech stay verbatim.
A dated video passage keeps its time. Search embeds text on this Mac, including the outputs of local image analysis. It does not send images, video or messages to a remote embedding provider.

The private worker takes an explicit list of source kinds in addition to the archive ID map. Omitting the list keeps the archive-only query. The adapter checks the source snapshot before handing candidates back. The client resolves the winning window against the current message or media record. Paired readers, unattended grants and the session CLI retain their existing scope. Agent excerpts of these local sources require individual selection in a one-time Mac review.

See [desktop search](local-mac.md#记录与搜索) and [WeChat](wechat.md#桌面搜索).
