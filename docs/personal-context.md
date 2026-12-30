# Personal context across time

A child asks which birds return in winter. That question turns up again in a field note, a family chat and a conversation about camera lenses. In December the family starts making an album together.

The family might be learning to identify local birds, trying to finish a project together each month, or both. The records show what they did. The family decides which goals the album served.

## What the client represents

| Concept | Example | How to interpret it |
| --- | --- | --- |
| Original | A recorded question at the jetty | A record with a date, source and access rules. The speaker may be someone else. |
| Matter | Choosing photos | A concrete activity that can cite multiple passages. |
| Thread | Making the winter album | A sequence of activities that TiMem currently links together. |
| Goal | Make something together each month | A desired result with an optional time frame. Progress changes when the owner updates the goal. |
| Saved memory | We decided to use field drawings as captions | The owner's editable account with links, revisions and a save time. |
| Insight | The album plan changed after the first proof | An interpretation of selected passages. The app checks the references and the owner judges the conclusion. |

You can move between a thread and a goal through a shared activity. Linking an activity leaves the goal’s status unchanged. Sharing a date alone never links two records.

## Three questions about time

1. **When did it happen?** An original’s date refers to the event. You can edit that date on manual entries. A thread appears in any period with at least one step, even if its last step came months later.
2. **What period was intended?** A goal can span a lifetime, a calendar year, a month, a week starting Monday or a day. Leave the period blank if it’s unknown. You can enter a lifetime goal today without turning it into a daily goal.
3. **When was it known?** Each manual revision records when you saved it. The historical view shows the last revision saved before the period ended, even if you later backdate an entry. Older revisions without a save time remain in the current view.

Periods follow the local calendar and exclude the end boundary. Zooming keeps the same point in focus. A solid band spans a goal’s assigned period. A gap in the records tells you little about how much work happened that day. The chart shows selected spans and daily counts. Search the directory for other records.

## Relationships and corrections

You can link a goal to several broader goals, nest projects and mark a project as contributing to a goal. Work can start before the goal’s time frame. The app checks both ends of each link, rejects cycles and visits shared ancestors once. Editing a link creates a revision. Deleting an entry removes its links in the same save. Finishing a step leaves the goal’s status unchanged.

## Automatic discovery on the Mac

Open **记忆 → 主线 → 自动梳理** to inspect related actions and decisions. **记忆 → 目标 → 自动发现** narrows the same evidence to stated intentions. Both work with the initial local index and the optional formal edition. The existing edition remains a historical record. The separate local projection is rebuilt from current inputs when the worker detects a change. The Mac can do this with no external model. An explicit save creates an editable goal for review.

The discovery reader accepts the original text of manual journals, user turns in imported agent sessions and messages matched to the connected chat account and eligible conversation. It ignores other participants, assistant responses, withheld blocks and common wrapper text. A visible recording, imported document or photograph can provide context without identifying the speaker. The optional [material comparison utility](../Mac/Kristal/story_references.py) checks literal co-occurrences in authorized records during offline evaluation and never creates an owner claim.

**What changes with the evidence**

- A stated aim, a reason, an attempt and a decision to pause are separate dated expressions. A later intention can follow work that already started. Neither silence nor a progress report establishes goal completion.
- The person's words determine the intended period. A shared subject and nested calendar windows can suggest another intention at a different scale. Both remain individually reviewable. The client leaves saved relationships and dates under owner control.
- The time window limits source events before candidate generation. Search then selects directions within that reconstruction. Source edits and withdrawals invalidate the projection. A new view uses the currently permitted versions, even when it shows an earlier month.
- The reader uses local segmentation, recurring terms and language rules. Stages also split on long gaps or long continuous runs. Names may collide and renamed work may split across directions. A quotation sent by the owner may still contain someone else's words. Open the original before treating an interpretation as a fact.

The Mac bundles [a standalone copy](../Mac/Kristal/timem_directions.py) of TiMem’s `src/timem/directions.py` for the pinned runtime. Update these files together and compare their bytes. Run `bash Tests/run.sh --timem` to exercise both projections, owner attribution, calendar boundaries, citations, revision changes and withdrawal.

### Evidence discovery

Before calling a model, the app analyzes each visible month
with [TiMem discovery](../Mac/Kristal/timem_discovery.py). The helper is
bundled byte-for-byte from the matching TiMem checkout, like the directions
reader. Only verified owner passages count as the owner’s words.
Unverified speech can still provide context. Local token hints must occur in the original passage.
Storage pages from the same chat share an opaque conversation key during this
calculation. No new term tables or conversation identifiers are published.

Each month the reader can prioritize up to eight passages by the owner (800 characters)
covering stated intentions, recurring topics, changes and a reproducible sample of other material.
A short remark can count toward a recurring topic even when the model never sees it.
The existing eligibility, day, source and document limits still apply. The
entire packet is capped at 54 passages and 4,600 characters. The selected
references are checked against the visible originals. A new source revision
rebuilds the projection and invalidates obsolete inputs. This stage makes no
claim about the owner's goals and never starts an agent.

[Context statistics](../Scripts/context_stats.py) is a separate read-only
diagnostic. It reports aggregate transcript timing. Supplying a comparison
term also enables chat-month matching. Source permissions and revisions are
checked before returning. No name, speakerprint or conversation text is part
of the output. Use a trusted TiMem source checkout for the pinned runtime.

Set `TIMEM_SRC` to the [public TiMem source directory](kristal-timem.md#运行环境).

~~~sh
runtime="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python"
"$runtime" -IB Scripts/context_stats.py --timem-src "$TIMEM_SRC" --term telescope
"$runtime" -IB Tests/test_context_stats.py
~~~

### On-device interpretation

On a Mac with the optional local MLX runtime and Qwen3-VL weights already installed, **记忆 → 主线 → 自动梳理 → 阶段推演** appears when a reading has supporting evidence. The desktop runs this work after the local index refreshes. It starts no download and has no cloud fallback. Without the runtime, the deterministic directions and intentions stay available.

The Mac chooses a bounded sample in each source calendar month. It checks each quote against the original, keeps owner turns distinct from background material and retains the source page. TiMem orders these passages across calendar boundaries. It first reads new material in isolation and proposes a question or desired outcome, an observation and an optional verbatim reason. A separate pass examines earlier evidence. It can link the observation to an existing question and identify an attempt, constraint, correction, counterexample or continuation. It cannot change what was observed or replace the citations. The client groups developments by their founding statement, prioritizes questions with a history and keeps individual observations accessible. A new approach can coexist with an older one. A citation verifies where the words came from. Personal motives, shifts and causal connections can still be wrong.

The reader checks both ends of the full model input against the selected dates before showing an interpretation. The stage dates refer to the cited passages. Search covers the interpretation and its evidence. Generating an interpretation never saves a goal or grants access.

The isolated model process receives numbered text over pipes with networking denied. It checkpoints each completed input batch locally with private permissions and processes up to four batches before yielding. The cache contains sensitive generated text and reference numbers. Current source versions, permissions and model identity govern reuse. Changes invalidate affected readings and comparisons. A source change during generation prevents publication against the old index. An interruption can be retried from the last checkpoint.

The pinned runtime bundles the [pursuit reader](../Mac/Kristal/timem_pursuits.py) and its [reflection helpers](../Mac/Kristal/timem_reflection.py). Keep them identical to TiMem’s `src/timem/pursuits.py` and `src/timem/reflection.py`. The Mac suite includes fictional examples of late evidence, malformed model output, cache invalidation, concurrent readers and source withdrawal.

### Owner-requested external review

External insight generation requires selecting at least two passages. A model cannot supply a path or original ID. Only a reviewer's explicit save creates a durable memory. Saved statements can outlive their sources. Withdrawing permission prevents subsequent reads of those sources and cannot retract copies already shared. The historical selector applies to owner-saved revisions. It does not grant access to old versions of withdrawn originals.

## Reading the implementation

- [Calendar windows and goal horizons](../Mac/Insights/MemoryLens.swift) and [owner-authored relationships](../Mac/Insights/PersonalContext.swift)
- [Basic index](../Mac/Kristal/story_index.py), [formal projection](../Mac/Kristal/story_atlas.py) and [source validation](../Mac/Kristal/story_sources.py)
- [Topic discovery](../Mac/Insights/InsightTopic.swift) and [model boundary](../Mac/Insights/InsightGeneration.swift)
- [Relationships and time](../Tests/PersonalContextCheck.swift), [history](../Tests/ChronologyCheck.swift), [index windows](../Tests/DecisionReviews.py) and [cross-facet links](../Tests/StoryAtlas.py)
