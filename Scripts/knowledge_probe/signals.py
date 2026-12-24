"""Local scoring primitives. Never fit vocabulary on validation data."""
from __future__ import annotations

from collections import Counter
import hashlib
import re

import numpy as np
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.metrics import f1_score, precision_recall_fscore_support
from sklearn.model_selection import GroupKFold
from sklearn.svm import LinearSVC


def sha(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def tfidf(min_df: int = 2, features: int = 50000) -> TfidfVectorizer:
    return TfidfVectorizer(analyzer="char", ngram_range=(1, 3), min_df=min_df,
                           sublinear_tf=True, max_features=features, dtype=np.float32)


def scores(y, predicted) -> dict:
    labels = sorted(set(y))
    p, r, f, n = precision_recall_fscore_support(y, predicted, labels=labels, zero_division=0)
    return {"accuracy": float(np.mean(np.array(y) == predicted)), "macro_f1": float(f.mean()),
            "classes": {label: {"n": int(n[i]), "precision": p[i], "recall": r[i], "f1": f[i]}
                        for i, label in enumerate(labels)}}


def fit_predict(train_x, train_y, test_x):
    vectorizer = tfidf()
    x = vectorizer.fit_transform(train_x)
    model = LinearSVC(class_weight="balanced", dual=True, random_state=17, max_iter=4000)
    model.fit(x, train_y)
    v = vectorizer.transform(test_x)
    pred = model.predict(v)
    weights = model.decision_function(v)
    if weights.ndim == 1:
        weights = np.column_stack((-weights, weights))
    return pred, [dict(zip(model.classes_, row)) for row in weights]


def grouped(rows: list[tuple[str, str, str]]):
    groups, labels, texts = map(np.array, zip(*rows))
    if len(set(groups)) < 3 or min(Counter(labels).values()) < 2:
        raise ValueError("Too few independent groups for validation")
    results = np.empty(len(labels), dtype=object)
    baseline = np.empty_like(results)
    margins = [None] * len(labels)
    cv = GroupKFold(n_splits=min(5, len(set(groups))))
    for train, test in cv.split(texts, labels, groups):
        if len(set(labels[train])) < 2:
            raise ValueError("Need multiple training classes per fold")
        results[test], weights = fit_predict(texts[train], labels[train], texts[test])
        baseline[test] = Counter(labels[train]).most_common(1)[0][0]
        for j, i in enumerate(test):
            margins[i] = weights[j]
    return {"count": len(rows), "groups": len(set(groups)), "majority": scores(labels, baseline)["accuracy"],
            **scores(labels, results)}, margins


def centrality(texts: list[str]) -> np.ndarray:
    """Cosine to the mean of normalized paragraph vectors, with no position prior."""
    x = tfidf(1).fit_transform(texts)
    return np.asarray(x @ np.asarray(x.mean(axis=0)).ravel()).ravel()


def near_groups(texts: list[str], threshold: float = .90):
    """Block high-similarity documents in the same fold. Never merge the underlying records."""
    if len(texts) < 2:
        return list(range(len(texts))), 0
    from scipy.sparse.csgraph import connected_components

    x = tfidf(1).fit_transform(texts)
    graph = x @ x.T
    graph.setdiag(0)
    graph.data[graph.data < threshold] = 0
    graph.eliminate_zeros()
    _, groups = connected_components(graph, directed=False)
    return groups.tolist(), graph.nnz // 2


def clean_markdown(s: str) -> str:
    s = re.sub(r"\A---\s*\n.*?\n---[ \t]*\n", "", s, count=1, flags=re.S)
    s = re.sub(r"^\x60{3}.*?^\x60{3}[^\n]*", " ", s, flags=re.M | re.S)
    s = re.sub(r"!?\[([^\]\n]*)\]\([^)\n]+\)", r"\1", s)
    return re.sub(r"https?://[^\s]+", " ", s)


def directed_cues(body: str) -> list[tuple[int, str]]:
    """Locate candidate sentences, not verified facts. Exclude heading-only and quoted text."""
    cues = []
    for number, raw in enumerate(body.splitlines(), 1):
        if raw.lstrip().startswith((">", "#", "引用：")):
            continue
        line = raw.strip(" \t-|*")
        if len(line) < 6:
            continue
        if re.search(r"否决|撤销|取消|暂缓|作废|被推翻|被证伪|不再采用|已废弃", line):
            cues.append((number, "withdrawn_or_negative"))
        elif re.search(r"待定|待确认|尚未|未决|没有|并未|不确定|没决定|不能|尚无|未确认|未采用|考虑|计划|预计|建议|假设|拟采用|如果|是否|[？?]", line):
            cues.append((number, "open"))
        elif re.search(r"最终决定|已决定|确定采用|已确认采用|达成一致|决议[:：]|决定采用", line):
            cues.append((number, "decision_candidate"))
        elif re.search(r"负责人[:：]|跟进人[:：]|(?:^|\s)owner\s*[:：]", line, re.I):
            cues.append((number, "owner_candidate"))
    return cues
