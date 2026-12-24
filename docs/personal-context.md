# Personal context across time

A child asks which birds return in winter. That question turns up again in a field note, a family chat and a conversation about camera lenses. In December the family starts making an album together.

The album could serve two goals, learning to recognize local birds and making something together every month. The three records help reconstruct what happened. Only the family can decide what the work meant to them.

## What the client represents

| Concept | Example | How to interpret it |
| --- | --- | --- |
| Original | A recorded question at the jetty | An occurrence with a date, source and access policy. An observation can belong to someone else. |
| Matter | Choosing photos | A concrete activity that can cite multiple passages. |
| Thread | Making the winter album | An evolving sequence of related activities. The edges are based on the current TiMem projection. |
| Goal | Make something together each month | An intended result with an optional horizon. Explicit state changes determine progress. |
| Saved memory | We decided to use field drawings as captions | The owner's editable account with links, revisions and a save time. |
| Insight | The album plan changed after the first proof | A proposed reading of selected evidence. The application checks citation indices. The owner checks the conclusion. |

A thread and a goal can point to the same matter. This supports jumping between the two. It does not establish that the activity achieved the goal. Two records on the same day have no implied relationship.

## Three questions about time

1. **When did it happen?** An original has an occurrence time. The date on a manual entry is editable. A thread belongs in the chosen window when a step occurred there. Its latest step may be months later.
2. **What period was intended?** A goal can cover a lifetime, a calendar year, a month, a Monday-based week or a single day. A blank horizon means unknown. Recording a life goal today leaves its horizon intact.
3. **When was it known?** New manual revisions record a separate save instant. The historical view selects the most recent revision saved before the window ended. Backdating a record cannot change the answer. Legacy revisions without a save instant remain available in the current view.

The time control uses local calendar boundaries with the end excluded. Zoom preserves a point in time. A full band represents an assigned horizon. A sequence of observations can have gaps. A day with no evidence says nothing about whether the person worked that day. The chart is a selection of spans and daily counts. Use the searchable directory to inspect additional records.

## Relationships and corrections

An owner can link one goal to multiple broader goals, nest projects, and say that a project advances a goal. A contribution can precede the period of the intended result. The client checks endpoints, rejects cycles and visits shared ancestors once. Changing a relationship creates a revision. Deleting an entry detaches links to it in the same save. Completing a next step leaves the target state alone.

The initial local index derives threads on the Mac. The richer, optional TiMem projection reads an existing edition and verifies the current sources. A refresh invalidates stale evidence. It does not regenerate that edition. New records remain available in the timeline and local discovery. A reviewer can add newly found original links to an existing memory without overwriting its text, state or relationships.

External insight generation requires selecting at least two passages. A model cannot supply a path or original ID. Only a reviewer's explicit save creates a durable memory. Saved statements can outlive their sources. Withdrawing permission prevents subsequent reads of those sources and cannot retract copies already shared. The historical selector applies to owner-saved revisions. It does not grant access to old versions of withdrawn originals.

## Reading the implementation

- [Calendar windows and goal horizons](../Mac/Insights/MemoryLens.swift) and [owner-authored relationships](../Mac/Insights/PersonalContext.swift)
- [Basic index](../Mac/Kristal/story_index.py), [formal projection](../Mac/Kristal/story_atlas.py) and [source validation](../Mac/Kristal/story_sources.py)
- [Topic discovery](../Mac/Insights/InsightTopic.swift) and [model boundary](../Mac/Insights/InsightGeneration.swift)
- [Relationships and time](../Tests/PersonalContextCheck.swift), [history](../Tests/ChronologyCheck.swift), [index windows](../Tests/DecisionReviews.py) and [cross-facet links](../Tests/StoryAtlas.py)
