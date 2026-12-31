# Shared local retrieval

The Mac app, approved [Agent requests](../Hub/connectors/agent-access/README.md) and the session CLI search local records. Search reads from the [original archive](native-index.md) without starting its pipeline. Search opens no network port and sends nothing to a remote model. Generating new readings uses separate [model and permission settings](session-memory.md).

## Try a retrieval change

Open **Settings → Advanced** on the Mac. Change the candidate limit to 1 and leave it unapplied. In **Debug**, choose baseline question Q13 and compare it with the defaults. Its original date and reason for rescheduling occur in different records. In **Evaluate**, run all 58 synthetic questions and check how often the reader finds every required source. No account, personal archive or model is needed.

The [lab CLI](../Scripts/context_eval/README.md) uses the same reader, fixtures and scoring as Settings. With Python 3.11 and the [pinned packages](../Mac/Kristal/requirements.txt), run these commands from the repository root.

```sh
python3.11 -IB Scripts/context_eval/lab.py evaluate --compare --options '{"topK":1}'
python3.11 -IB Scripts/context_eval/lab.py trace --suite blind --question '芦湾巡演那辆运布景的车到底什么时候走？'
```

Version 1 profiles also accept optional `contextType`, `intent`, `maxChars` and `ranking`. `contextType` and `intent` default to auto. Explicit request values win over saved defaults, then TiMem infers unresolved fields. `maxChars` is a cap on the complete page in Unicode scalars, including speaker labels. Zero follows the caller (4,000 by default) and an explicit cap from 256 to 16,000 can only narrow it. `ranking` selects default for task-aware order, fusion for reciprocal rank fusion or recent for recency among relevant candidates. These settings never grant access. A draft can be compared with defaults on the same corpus before applying it.

### Import a starting profile

Open **Settings → Advanced → Debug**. In **Multi-turn chats**, try the same topic with different profiles. A built-in profile runs against the current draft. Selecting the draft compares it with the defaults. Both runs use the same temporary library, source filter and question. The comparison shows additions, removals, rank changes and returned excerpts. Turn numbers point to the original utterances. Character counts include only quoted text, excluding labels and protocol metadata. The fixed 58-question evaluation stays separate from this demonstration.

Copy a profile into the draft to edit it. You can restore the previous draft before applying. You can also [compare two JSON files](../Scripts/context_eval/README.md) from the command line with `--options-file` and `--compare-with`. Applying a draft changes the saved defaults for all eligible requests, so use the per-request fields below for a single task. None of these examples restricts the source.

| Profile | Goal | Settings |
| --- | --- | --- |
| [Resume a session](../Scripts/context_eval/profiles/resume-session.json) | Recover a discussion across agents | Hybrid when available, continuation order, two results within 1,200 characters |
| [Verify original text](../Scripts/context_eval/profiles/verify-original.json) | Check the current wording without generated readings | Text only, current originals, two results within 800 characters |
| [Review recent work](../Scripts/context_eval/profiles/review-recent.json) | See the latest relevant evidence first | Hybrid when available, recent order, four results within 1,800 characters |

To adapt a profile, change one field and run the comparison again. For example, switch only `mode` to `text` in the session profile to compare retrieval without the vector route on a configured installation. The bundled synthetic lab itself uses text only.

The desktop exposes data-only choices for [TiMem retrieval pipelines](https://github.com/2049lab/timem/blob/v0.9.0/docs/retrieval-pipeline.md). Custom candidate selectors and rankers belong in trusted application code. Importing a profile cannot load plugins or call a remote service.

Use `--options-file` with an exported draft, or `--fixtures` with your own local directory of synthetic originals and questions. The lab reports retrieval, evidence after truncation and answer quality separately. Export prompts with `evaluate --prompts` and score an input-hash-to-response-string map with `evaluate --replay replies.json`. Only an explicit confirmed run on the built-in corpora can send prompts to the configured model from Settings. The CLI lab has no provider client. Applied retrieval settings can narrow the shared reader, while caller permissions, version checks and receipt validation remain in effect.

## Default build

The Mac, standalone inbox and session worker use the [pinned PyPI packages](../Mac/Kristal/requirements.txt). No extra wheels, encoder download or scheduled job are needed for text search. The development app keeps its interpreter and wheels in its own `Contents/Resources/Runtime/Archive` and uses the standard library of the local Python 3.11 installation. Rebuild after replacing that installation. Distribution and inbox builds bundle the standard library too. Only the standalone session installer provisions the worker environment under `Runtime/kristal-0.2.3`. The build verifies both package versions and the bundled adapter.

## Concurrent updates

When a combined snapshot changes during an interactive query, the reader can retry once with a fresh snapshot of originals only. It reapplies the request's allowed versions, source filter, exclusions, strategy and budget, then verifies the original generation before returning any excerpt. This temporary view cannot publish, prune or replace the scheduled index. If original verification also fails, the reader returns no evidence.

## Agent requests

An approved request can combine four independent controls.

| Field | Values or default | Effect |
| --- | --- | --- |
| `context_type` | `auto`, `session`, `project`, `decision`, `person`, `event`, `knowledge`, `preference`, `original` | Select the kind of evidence. An original session can support several kinds. |
| `intent` | `auto`, `continue`, `review`, `research`, `verify` | Choose the ranking and supporting passages for this task. |
| `source` | Omit to use the approved scope. See the [connector](../Hub/connectors/agent-access/README.md) for the supported names. | Narrow the allowed IDs before ranking. A filter grants no new access. |
| `max_chars` | 256–16000, default 4000 | Total body budget in Unicode scalars. Titles, trace handles and other metadata are separate. |

For example, a signed local connector can request the next steps in an earlier discussion.

```sh
python3 -IB Hub/connectors/agent-access/plugins/personos-local/personos.py read \
  --purpose "Resume the kiln design" --query "kiln" --context-type session \
  --intent continue --source codex --limit 4 --max-chars 1200
```

Omit `--source` to continue across approved agents. On the same topic, `decision` with `review` favors the choice and its rationale. `knowledge` with `research` favors findings and comparisons. `original` with `verify` excludes generated readings. Supply a topic even when the request implies continuation. Explicit controls take priority over language cues. Semantic types can rank unlabelled evidence by text signals. They do not establish facts or imply that every source has been classified. The local connector requires a one-time Mac review for WeChat. Paired requests cannot select it.

The app bundles a [Kristal external memory adapter](../Mac/Kristal/evidence_adapter/) alongside the public Kristal 0.2.3 package. It registers opaque handles for the authorized snapshot. [TiMem Core 0.9.0](https://github.com/2049lab/timem/blob/v0.9.0/docs/integrations.md) owns query interpretation, passage recall, deduplication, rank fusion and evidence selection. It uses only the revisions permitted by the caller. An approved Agent request preserves the resulting order, including an empty page. The Mac reopens each cited original, checks the revision, role, time and offsets, and applies the final delivery budget. Offline literal browsing is separate.

For continuity, TiMem counts matching turns once even when one message spans overlapping windows. A nearby answer may contribute progress and next actions without repeating the keyword. It keeps the source turn and reply independently locatable. Repeated lookups provide weaker support than work with concrete progress. An explicit correction can still supersede an older exchange. Equal questions with different replies keep separate receipts.

Chinese questions also use bounded lexical matching on authorized passages. The reader compares adjacent character pairs, keeps numeric identifiers exact and looks for evidence within 180 characters. It ranks complete phrase matches above partial overlaps. Each hit is an excerpt of the original, including its location where available. A related passage can appear even if it does not contain an answer. Ordinary keyword and tag lookups retain their existing matching rules. See [the fixed offline question set](../Scripts/context_eval/README.md) for the measurement procedure.

English questions use whole words and exact alphanumeric codes in the same bounded passage. A heading can help distinguish a match in the body. The cited span remains in the body. Explicit requests for current or original information affect revision ranking. Ordinary English keyword searches still require all terms. English and Chinese searches use the original language of the source, without automatic translation.

The desktop keeps its direct archive, tag and media lookups. The shared reader checks bounded original windows, including uncited turns. For an eligible completed reading, it searches the title and summary together, then each grounded statement, follow-up question and validated quotation separately. A quotation match links to its own message. The session CLI searches only the completed readings supplied by the session worker. A story search sees only the visible summaries supplied by that panel.

Both text and vector retrieval restrict results to the requested item IDs, versions and current fingerprints. The caller rechecks the snapshot before delivery. A change during enumeration requires a retry. An Agent still needs approval and receives only authorized excerpts, never the index or vectors.

## Optional hybrid retrieval

The text path works offline without an encoder. The same adapter attaches a local vector store when an encoder is available. The build and the standalone worker use the same package pins and do not import a framework checkout.

The packaged runtime includes NumPy for batched scoring of authorized vectors. The adapter loads it on demand. In a custom runtime without NumPy, the adapter scores eligible vectors one at a time in Python.

On Apple silicon, choose how to update the index.

- For on-demand encoding, run `bash Scripts/install-embeddings.sh`.
- For scheduled updates, install the Mac app in `~/Applications` and run `bash Scripts/install-retrieval.sh`. The script checks compatibility before downloading files or scheduling the per-user job `com.personos.kristal-retrieval`. The job checks permissions and fingerprints at login and every two minutes. The foreground worker takes over while it owns the database. If source revisions keep changing during three attempts, the scheduled worker releases its lock and retries on the next run. It never publishes an unverified batch.

Choose a [local embedding provider](embedding-providers.md) or disable vector retrieval. Without a profile, the installer verifies the pinned Qwen3 Embedding 0.6B Q8_0 weights and llama.cpp runtime. The encoder runs on demand on a private Unix socket, with last-token pooling, truncation to 512 dimensions and normalization. Only queries receive a retrieval instruction. A change of model, dimension or representation requires reindexing. Prepared text remains searchable while the encoder or store is unavailable.

Kristal routes scoped text and vector retrieval through TiMem, which fuses candidates by reciprocal rank. The reader keeps an in-memory ledger of opaque handles tied to authorized item versions. Its vector windows contain up to 480 characters, with 48 characters of overlap within a passage. Each window keeps its own references. Text retrieval can use full quotations. The client's segment handle expires with the worker.

An exclusive file lock protects the rebuildable `KristalRetrieval` directory inside the private support folder. Only changed documents are synchronized. Before each batch, the writer invalidates its published fingerprints and rechecks authorization and revisions before publishing. The worker removes withdrawn records from the active index even if the encoder is no longer installed. The synchronization manifest contains fingerprints and identifiers only.
