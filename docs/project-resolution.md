# Project identity review

The Mac can compare automatic project histories from different conversations.
The comparison is local to an unlocked, authorized snapshot. It sends no model
request and never changes an original, a saved memory, a goal or a relationship.

## What counts as evidence

The review starts from the project paths visible before the selected cutoff.
Both sides must have dated, attributed owner quotations in different sessions.
For differently named projects, each side must be a single conversation
with its own original and source item. An identical quote at the same instant
does not count twice. The comparison looks for a shared literal name in
quotation marks or book-title brackets (4–36 characters), or an identifier
such as `MAP-204` (3–16 ASCII letters, a hyphen or underscore, 2–8 digits).
Only groups of 2–8 eligible lanes produce new suggestions. A name that becomes
more common later can still be used to replay an existing decision.
A generated title, a date, a topic in common or a semantic score cannot establish
identity. Open **核对项目** in a project dossier to compare the two dated
quotations. Selecting either date opens the cited source.

Review is deliberately limited to independent project lanes. A candidate cannot
join a parent to its child, cross a stated period boundary, include a manual
record or absorb a third project by transitivity. The new comparison never
merges by itself. Existing same-name headings are navigation aids. The reader
can separate unrelated conversations under a heading. Where owner quotations
explicitly distinguish projects, cite disjoint named objects or give different
recognized dates or periods, the standalone conversations appear separately.
Date and wording checks are conservative literal heuristics. They can miss a
paraphrase or keep distinct mentions of the same assignment apart. No model
infers which object a deadline or a completion refers to.

Explicit, nonconflicting rename evidence still follows the existing project
timeline rules. A live veto, contrary evidence, or a parent and child in the
same alias chain leaves the affected aliases as links to review. No new match
is offered for linked projects, topics shared with goals, or mixed histories
containing earlier unstructured observations.

## Corrections over time

Confirming a pair changes the displayed timeline only. Rejecting it keeps the
two histories separate. Splitting a confirmed pair also suppresses that match.
Undo adds a dated correction referring to the earlier decision. Previously
saved decisions and the dates of the original statements remain unchanged.
Historical views are read-only and apply only decisions saved before the end
of the selected interval. They always use currently authorized evidence.

The local file `Insights/ProjectDecisions.json` retains UUIDs, action, time and evidence
fingerprints. It stores no names, prompts, excerpts or generated summaries.
Both sides are checked against the visible sources and versions on each replay.
Losing either side or revising its evidence disables the association. A stale
view cannot save a decision against a different snapshot. Reinstating the
exact same authorized evidence can make an existing decision visible again.
The evidence fingerprints include the session, item, version, project topic,
event identifiers and citations. The decision history stays on this Mac.
It is visible only when the corresponding pair can still be reviewed.

## Checks

Use the isolated `Tests/ProjectResolutionCheck.swift` fixture for independent
sessions, ambiguous names, periods, parent links through aliases, common names,
opt-in joins, undo, replay, stale saves, source edits and withdrawals. Run the project brief and personal context checks
alongside it to protect manual revisions, explicit aliases and historical views.
