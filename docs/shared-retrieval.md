# Shared local retrieval

The Mac app, approved [Agent requests](../Hub/connectors/agent-access/README.md) and the session CLI search local records. Search reads from the [original archive](native-index.md) without starting its pipeline. Search opens no network port and sends nothing to a remote model. Generating new readings uses separate [model and permission settings](session-memory.md).

## Try a retrieval change

Open **Settings → Advanced** on the Mac. Change the candidate limit to 1 and leave it unapplied. In **Debug**, choose baseline question Q13 and compare it with the defaults. Its original date and reason for rescheduling occur in different records. In **Evaluate**, run all 58 synthetic questions and check how often the reader finds every required source. No account, personal archive or model is needed.

The [lab CLI](../Scripts/context_eval/README.md) uses the same reader, fixtures and scoring as Settings. With Python 3.11 and the [pinned packages](../Mac/Kristal/requirements.txt), run these commands from the repository root.

```sh
python3.11 -IB Scripts/context_eval/lab.py evaluate --compare --options '{"topK":1}'
python3.11 -IB Scripts/context_eval/lab.py trace --suite blind --question '芦湾巡演那辆运布景的车到底什么时候走？'
```

Use `--options-file` with an exported draft, or `--fixtures` with your own local directory of synthetic originals and questions. The lab reports retrieval, evidence after truncation and answer quality separately. Export prompts with `evaluate --prompts` and score an input-hash-to-response-string map with `evaluate --replay replies.json`. Only an explicit confirmed run on the built-in corpora can send prompts to the configured model from Settings. The CLI lab has no provider client. Applied retrieval settings can narrow the shared reader, while caller permissions, direct search, final merging and receipt validation remain in effect.

## Default build

The Mac, standalone inbox and session worker use the [pinned PyPI packages](../Mac/Kristal/requirements.txt). No extra wheels, encoder download or scheduled job are needed for text search. The Mac development build and `Scripts/session_memory/install.sh` provision and reuse the same Python 3.11 environment under `Runtime/kristal-0.2.3`. Distribution and inbox builds assemble a clean `Runtime/Archive`. The build reports which retrieval mode it detected.

The public Kristal 0.2.3 and TiMem 0.6.1 packages support the archive and its authorization checks. PersonOS searches the [authorized snapshot](search-sources.md) in memory. It matches literal, case-insensitive terms in one passage, in any order. A code such as `Z17` does not match `Z178`. Matches are ordered by recency with a stable tie-breaker. This mode does not perform semantic matching, create a search database or open a previous vector store.

Chinese questions also use bounded lexical matching on authorized passages. The reader compares adjacent character pairs, keeps numeric identifiers exact and looks for evidence within 180 characters. It ranks complete phrase matches above partial overlaps. Each hit is an excerpt of the original, including its location where available. A related passage can appear even if it does not contain an answer. Ordinary keyword and tag lookups retain their existing matching rules. See [the fixed offline question set](../Scripts/context_eval/README.md) for the measurement procedure.

English questions use whole words and exact alphanumeric codes in the same bounded passage. A heading can help distinguish a match in the body. The cited span remains in the body. Explicit requests for current or original information affect revision ranking. Ordinary English keyword searches still require all terms. English and Chinese searches use the original language of the source, without automatic translation.

The desktop keeps its direct archive, tag and media lookups. The shared reader checks bounded original windows, including uncited turns. For an eligible completed reading, it searches the title and summary together, then each grounded statement, follow-up question and validated quotation separately. A quotation match links to its own message. The session CLI searches only the completed readings supplied by the session worker. A story search sees only the visible summaries supplied by that panel.

Both retrieval modes restrict results to the requested item IDs, versions and current fingerprints. The caller rechecks the snapshot before delivery. A change during enumeration requires a retry. An Agent still needs approval and receives only authorized excerpts, never the index or vectors.

## Optional hybrid retrieval

A compatible runtime that already provides `kristal.starter.passages.PassageMemory` and `PassageSource`, `timem.passages.PassageIndex` and `timem.vectors.VectorCollection` is detected automatically. The build verifies the APIs for exact recall, version checks, updates and withdrawal. Developers testing compatible local builds may supply absolute paths to trusted wheels of the pinned versions through `KRISTAL_WHEEL` and `TIMEM_WHEEL`. Explicit overrides require a complete hybrid API. Leave both variables unset for a standard build.

On Apple silicon with the hybrid API available, choose how to update the index.

- For on-demand encoding, run `bash Scripts/install-embeddings.sh`.
- For scheduled updates, install the Mac app in `~/Applications` and run `bash Scripts/install-retrieval.sh`. The script checks compatibility before downloading files or scheduling the per-user job `com.personos.kristal-retrieval`. The job checks permissions and fingerprints at login and every two minutes. The foreground worker takes over while it owns the database. If source revisions keep changing during three attempts, the scheduled worker releases its lock and retries on the next run. It never publishes an unverified batch.

The installer verifies the pinned Qwen3 Embedding 0.6B Q8_0 weights and llama.cpp runtime. The encoder runs on demand on a private Unix socket, with last-token pooling, truncation to 512 dimensions and normalization. Only queries receive a retrieval instruction. A change of model, dimension or representation requires reindexing. Prepared text remains searchable while the encoder or store is unavailable.

Kristal routes scoped text and vector retrieval through TiMem, which fuses candidates by reciprocal rank. The reader keeps an in-memory ledger of opaque handles tied to authorized item versions. Its vector windows contain up to 480 characters, with 48 characters of overlap within a passage. Each window keeps its own references. Text retrieval can use full quotations. The client's segment handle expires with the worker.

An exclusive file lock protects the rebuildable `KristalRetrieval` directory inside the private support folder. Only changed documents are synchronized. Before each batch, the writer invalidates its published fingerprints and rechecks authorization and revisions before publishing. The worker removes withdrawn records from the active index even if the encoder is no longer installed. The synchronization manifest contains fingerprints and identifiers only.
