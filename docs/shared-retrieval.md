# Shared local retrieval

The Mac search field and approved local Agent requests both use Kristal’s `PassageMemory`. The original archive remains the source of truth. Its pipeline stays off. A separate, rebuildable Kristal SQLite directory under the private PersonOS support folder holds their shared vectors. See [native indexing](native-index.md) and [authorized inputs](search-sources.md).

After installing the Mac app in `~/Applications`, run `bash Scripts/install-retrieval.sh` on Apple silicon. This provisions the local encoder and a per-user background job, `com.personos.kristal-retrieval`. The job checks the current grant and input fingerprints at login and every two minutes. The interactive worker handles updates while it owns the database. Use `bash Scripts/install-embeddings.sh` for on-demand operation without the scheduled job. Only installation needs a network connection. The script pins the Qwen3 Embedding 0.6B Q8_0 weights and llama.cpp runtime and verifies both downloads. The encoder runs on demand on a private Unix socket. It uses last-token pooling, truncates to 512 dimensions and normalizes. The query instruction applies only to queries. A different model, dimension or representation requires reindexing. Search never sends material to a remote model.

The background task compares versions and authorization against the last successful snapshot. Each block of a versioned passage has its own vector. The durable store keeps reference metadata for mapping the vector back to its original.

For completed readings the index uses the title and summary together, each grounded statement, each follow-up question and each validated quotation separately. Long passages are split into windows of up to 480 characters with 48 characters of overlap. Windows stay within a single passage and carry its references. A quotation hit points to that message, even when the summary cites a different message. The complete quotation is also available to TiMem for literal matches. Uncited turns remain available in the desktop literal search. Originals without a reading use their title and bounded source chunks. L1 counts are not searchable claims. Changed inputs replace affected vectors. A reading snapshot that changes during enumeration must be retried. It cannot invalidate the index as if the complete set of readings were empty. Before each write only that batch loses its published fingerprints. Queries exclude any previous fingerprint that differs from the current input. Withdrawn items leave the active index. Only records whose current permissions, identifiers and revisions still match are eligible, including while updates are running. The on-disk synchronization manifest contains only fingerprints and identifiers.

The desktop shows literal archive matches first. When more results are needed, it requests the same Kristal context as an approved Agent topic query. TiMem fuses scoped text and vector candidates by reciprocal rank. Tags and direct archive lookups retain their existing filters. The client supplies a scoped set of visible item IDs and versions. It reads originals again before displaying or sharing an excerpt. An incomplete index, unavailable encoder or unsupported system leaves exact lookups and eligible TiMem text matches usable. A fresh installation can serve these while the background job runs. Model inference and index construction run outside the UI thread. Once an index exists, the worker refreshes changed sessions in the background and immediately searches records with matching versions. Small newly captured notes can join the current lookup.

[Agent requests](../Hub/connectors/agent-access/README.md) keep their separate approval and visibility rules. The local search process has no network listener. The Agent never receives the index, vectors or an unapproved summary.

## Prepared evidence and store ownership

Each search worker owns one `kristal.starter.passages.PassageMemory`. The owner
supplies the authorized item fingerprints and versions to `prepare`. Its loader
dates each changed L2 `PassageSource` by its latest citation and uses the
reading ID to break ties.
Items with no completed reading remain eligible for semantic retrieval. The session
CLI prepares just the supplied readings and uses the same `context` method.

The host holds an exclusive file lock on the owner’s `KristalRetrieval` directory
while connected. If another worker holds the lock or the encoder is unavailable,
prepared text is still searchable. Once connected, `sync_vectors` requests only
changed documents. It can run in the background while `context` searches ready
items. A background writer checks its original authorization and revisions before
publishing each batch. Only the foreground caller changes the prepared snapshot.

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
export KRISTAL_WHEEL="$PWD/.build/retrieval-wheel/kristal-0.2.3-2prepared-py3-none-any.whl"
export TIMEM_WHEEL="$PWD/.build/retrieval-wheel/timem_core-0.6.1-2prepared-py3-none-any.whl"
```

The Mac development build and `Scripts/session_memory/install.sh` share
`Runtime/kristal-0.2.3/bin/python`. Once provisioned, this interpreter can be
reused without the wheel variables. The distribution and inbox builds assemble
a clean `Runtime/Archive` each time and need both inputs. The build checks
`PassageMemory` and `PassageSource` from `kristal.starter.passages`, plus
`PassageIndex` and `VectorCollection` from TiMem. Run the session-memory
installer after provisioning the development runtime.
