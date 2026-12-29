"""Bound each session merge while preserving reusable ordered subtrees."""

from __future__ import annotations

from reading import digest

MAX_CHILDREN = 4


def plan(tokens: list[str]) -> list[tuple[str, int, list[str]]]:
    """Return dependencies before their parents. Only the final merge occupies -1."""
    nodes = []
    level = tokens
    while len(level) > 1:
        parents = []
        for start in range(0, len(level), MAX_CHILDREN):
            children = level[start : start + MAX_CHILDREN]
            if len(children) == 1:
                parents.append(children[0])
                continue
            parent = digest(["merge", children])
            position = -1 if len(level) <= MAX_CHILDREN else -2 - len(nodes)
            nodes.append((parent, position, children))
            parents.append(parent)
        level = parents
    return nodes
