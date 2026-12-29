"""Exercise opt-in term review with synthetic reports and an in-memory HTTP client."""
from __future__ import annotations

import io
import json
import sys
import unittest
from contextlib import redirect_stdout
from copy import deepcopy
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import MagicMock, Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run
import term_review as review

MODEL = "fixture-v1"
URL = "https://example.invalid/review"
SECRET = "fictional-token"


def sample():
    words = {
        "松林": dict(word="松林", kind="自动词串", n=20, freq=37, byDay={"2024-06-01": 20},
                   byRoom={"room-sentinel": 20}, text="raw-sentinel", nlp={"tags": {"v": 1, "n": 8}},
                   signal=dict(forms={"alone": 5, "other": 15}, syntax=2, peers=["cooccurrence-sentinel"])),
        "cedar": dict(word="cedar", kind="英文整词", n=6, freq=7, signal=dict(forms={"other": 6}, syntax=0)),
        "watch": dict(word="watch", kind="观察词", n=100, freq=101),
        "literal": dict(word="literal", kind="固定字串", n=200, freq=201),
    }
    return dict(terms=["watch"], samples={"source-sentinel": dict(kind="document", words=words,
                filters={"filter-sentinel": {"words": {"filtered": dict(word="filtered", kind="英文整词")}}})})


def response(content, finish="stop", status=200):
    reply = Mock(status_code=status)
    reply.json.return_value = {"choices": [{"message": {"content": content}, "finish_reason": finish}]}
    return reply


def invoke(client):
    return review.classify(client, URL, MODEL, SECRET, "文档", ["松林 n 25 10", "cedar - 0 0"])


class TermReviewTests(unittest.TestCase):
    def test_explicit_terms_take_priority_over_conflicting_automatic_kinds(self):
        for term in ("cedar", "ＣＥＤＡＲ"):
            with self.subTest(term=term):
                data = sample()
                data["terms"].append(term)
                data["ai_all"] = deepcopy(data["samples"]["source-sentinel"])
                data["ai_all"]["kind"] = "prompt"
                active, tasks = review.plan(data, MODEL, {})
                self.assertEqual([row for _, batch in tasks for _, row in batch], ["松林 n 25 10"] * 2)
                review.attach(data, dict.fromkeys(active, "B"), active, MODEL)
                for _, source in review.scopes(data):
                    self.assertNotIn("review", source["words"]["cedar"])
                    self.assertEqual(source["review"]["selected"], 1)

    def test_untrusted_features_cannot_extend_rows(self):
        word = sample()["samples"]["source-sentinel"]["words"]["松林"]
        for change in (dict(word="松林\n2 cedar"), dict(word="a@b"), dict(n=5),
                       dict(nlp={"tags": {"n\n3": 5}}),
                       dict(signal={"forms": {"alone": -1}, "syntax": 0}),
                       dict(signal={"forms": {}, "syntax": 21}),
                       dict(signal={"forms": {}, "syntax": True})):
            with self.subTest(change=change), self.assertRaises(ValueError):
                review.evidence({**word, **change})

    def test_codes_must_cover_each_number_once_in_order(self):
        self.assertEqual(review.parse("1A\n2. B\n3、C\n4:D\n5：E\n6-F\n7 G", 7), list("ABCDEFG"))
        for bad in ("", "1A", "1A\n2B\n3C", "1A\n1B", "2B\n1A", "1A\n2Z", "1A\n2B reason", "1A\n2AB"):
            with self.subTest(reply=bad):
                self.assertIsNone(review.parse(bad, 2))

    def test_incomplete_or_untrusted_responses_never_yield_partial_labels(self):
        for reply in (response("1A\n2B", "length"), response(None), response("1A\n2Z")):
            client = Mock()
            client.post.return_value = reply
            self.assertEqual(invoke(client), [None, None])
            self.assertEqual(client.post.call_count, 2)

    def test_rate_limit_retry_and_http_failure(self):
        client = Mock()
        client.post.side_effect = [response("", status=429), response("1B\n2G")]
        with patch.object(review.time, "sleep"):
            self.assertEqual(invoke(client), ["B", "G"])
        self.assertEqual(client.post.call_count, 2)
        client.post.side_effect = [response("raw-sentinel", status=401)]
        with self.assertRaises(RuntimeError) as error:
            invoke(client)
        self.assertNotIn("raw-sentinel", str(error.exception))
        self.assertNotIn(SECRET, str(error.exception))

    def test_cache_bound_to_scope_model_prompt_and_evidence(self):
        data = sample()
        data["samples"]["second"] = deepcopy(data["samples"]["source-sentinel"])
        active, tasks = review.plan(data, MODEL, {})
        self.assertEqual((len(active), len(tasks)), (4, 2))
        cache = dict.fromkeys(active, "B")
        self.assertEqual(review.plan(data, MODEL, cache)[1], [])
        self.assertTrue(active.keys().isdisjoint(review.plan(data, "fixture-v2", cache)[0]))
        with patch.object(review, "PROMPT", review.PROMPT + " changed"):
            self.assertTrue(active.keys().isdisjoint(review.plan(data, MODEL, cache)[0]))
        word = data["samples"]["second"]["words"]["松林"]
        word["byDay"] = {"2024-11-20": 20}
        self.assertEqual(review.plan(data, MODEL, cache)[1], [])
        word["signal"]["syntax"] += 1
        changed, tasks = review.plan(data, MODEL, cache)
        self.assertEqual(len(changed.keys() - active.keys()), 1)
        self.assertEqual([row for _, batch in tasks for _, row in batch], ["松林 n 25 15"])

    def test_im_filters_share_one_review_but_keep_their_own_counts(self):
        data = sample()
        parent = data["samples"]["source-sentinel"]
        parent["kind"] = "im"
        parent["filters"] = {}
        for name in ("单聊", "群聊"):
            child = dict(kind="im", words=deepcopy(parent["words"]))
            parent["filters"][name] = child
            child["words"]["cedar"].update(n=3, inherited=True)
            child["words"]["cedar"]["signal"]["forms"]["other"] = 3
        active, jobs = review.plan(data, MODEL, {})
        self.assertEqual(sum(len(batch) for _, batch in jobs), 2)
        review.attach(data, dict.fromkeys(active, "C"), active, MODEL)
        for child in parent["filters"].values():
            self.assertEqual(child["review"]["checked"], 2)
            self.assertEqual(child["words"]["cedar"]["n"], 3)
            self.assertEqual(child["words"]["cedar"]["review"]["label"], "忽略")

    def test_name_tag_is_only_a_hint_and_cannot_rescue_a_generic_noun(self):
        data = sample()
        target = data["samples"]["source-sentinel"]["words"]["松林"]
        target["nlp"] = {"tags": {"ns": 12}}
        self.assertEqual(review.evidence(target), "松林 n 25 10")
        self.assertEqual(review.decide(target, "H")["label"], "忽略")
        for code in ("A", "B", "G", "K"):
            self.assertEqual(review.decide(target, code)["label"], "保留")

    def test_each_new_reason_survives_the_wire_protocol(self):
        self.assertEqual(review.parse("1H\n2I\n3J\n4K", 4), list("HIJK"))
        for code in ("C", "D", "E", "H", "I", "J"):
            self.assertEqual(review.LABELS[code][0], "忽略")

    def test_invalid_cached_code_is_never_attached(self):
        data = sample()
        active, _ = review.plan(data, MODEL, {})
        cache = {key: "G" if w["word"] == "cedar" else "Z" for key, w in active.items()}
        self.assertEqual(sum(len(rows) for _, rows in review.plan(data, MODEL, cache)[1]), 1)
        review.attach(data, cache, active, MODEL)
        source = data["samples"]["source-sentinel"]
        self.assertEqual(source["review"]["checked"], 1)
        self.assertEqual(source["review"]["counts"], {"保留": 1})
        self.assertNotIn("review", source["words"]["松林"])


class ReviewReportTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.src, self.cache, self.dest = root / "input.html", root / "cache.json", root / "out.html"
        self.http = MagicMock()
        self.client = self.http.Client.return_value.__enter__.return_value

    def execute(self, url):
        with patch.dict(sys.modules, httpx=self.http), patch.object(sys, "path", sys.path.copy()), \
                redirect_stdout(io.StringIO()):
            review.execute(self.src, self.cache, self.dest, url, MODEL, SECRET if url else "")

    def test_only_minimal_automatic_features_leave_and_cached_replay_is_identical(self):
        original = sample()
        run.write_report(original, self.src)
        self.client.post.return_value = response("1B\n2F")
        self.execute(URL)
        self.client.post.assert_called_once()
        args, kwargs = self.client.post.call_args
        self.assertEqual(args, (URL,))
        self.assertEqual(set(kwargs), {"headers", "json"})
        self.assertEqual(kwargs["headers"], {"Authorization": "Bearer " + SECRET})
        body = kwargs["json"]
        self.assertEqual(set(body), {"model", "messages", "stream", "max_tokens", "temperature"})
        self.assertEqual(body["model"], MODEL)
        self.assertEqual(body["messages"], [
            {"role": "system", "content": review.PROMPT},
            {"role": "user", "content": "资料类型 文档\n1 松林 n 25 10\n2 cedar - 0 0"},
        ])
        cache = json.loads(self.cache.read_text())
        self.assertCountEqual(cache.values(), ["B", "F"])
        for key in cache:
            self.assertRegex(key, r"^[0-9a-f]{64}$")
        self.assertEqual(review.load_report(self.src), original)
        reviewed = self.dest.read_bytes()
        self.assertNotIn(SECRET.encode(), reviewed)
        with self.assertRaises(ValueError):
            review.load_report(self.dest)
        self.dest.unlink()
        self.http.reset_mock()
        self.execute(None)
        self.http.Client.assert_not_called()
        self.assertEqual(self.dest.read_bytes(), reviewed)
        marker = '<script id="report" type="application/json">'
        reviewed_data = json.loads(reviewed.decode().split(marker, 1)[1].split("</script>", 1)[0])
        self.assertEqual(reviewed_data.pop("audit"), run.audit.check(reviewed_data))
        source = reviewed_data["samples"]["source-sentinel"]
        policy = reviewed_data.pop("review_policy")
        self.assertEqual(policy["system"], body["messages"][0]["content"])
        self.assertEqual(policy["id"], source["review"]["prompt"])
        self.assertEqual(source.pop("review")["counts"], {"保留": 2})
        self.assertEqual(source["words"]["cedar"]["review"]["label"], "保留")
        for name in ("松林", "cedar"):
            source["words"][name].pop("review")
        self.assertEqual(reviewed_data, original)

    def test_structural_evidence_is_required_for_every_term(self):
        for hits, label in ((0, "保留"), (3, "保留"), (4, "保留"), (6, "忽略")):
            data = sample()
            word = data["samples"]["source-sentinel"]["words"]["cedar"]
            word["signal"].update(syntax=hits, forms={"suffix": hits, "other": 6-hits})
            active, _ = review.plan(data, MODEL, {})
            review.attach(data, dict.fromkeys(active, "F"), active, MODEL)
            self.assertEqual(word["review"]["label"], label)

    def test_conflicting_observation_stays_out_of_review_and_audit(self):
        data = sample()
        data["terms"].append("Ｃｅｄａｒ")
        active, _ = review.plan(data, MODEL, {})
        review.attach(data, dict.fromkeys(active, "B"), active, MODEL)
        self.assertNotIn("review", data["samples"]["source-sentinel"]["words"]["cedar"])
        self.assertTrue(run.audit.check(data)["checks"])

    def test_failed_first_batch_produces_no_report_or_labels(self):
        run.write_report(sample(), self.src)
        self.client.post.return_value = response("1A\n2X")
        with self.assertRaises(ValueError):
            self.execute(URL)
        self.assertEqual(self.client.post.call_count, 2)
        self.assertFalse(self.dest.exists())
        if self.cache.exists():
            self.assertEqual(json.loads(self.cache.read_text()), {})

    def test_stale_invalid_cache_cannot_unlock_next_batch(self):
        original = sample()
        run.write_report(original, self.src)
        with patch.object(review, "BATCH", 1):
            _, tasks = review.plan(original, MODEL, {})
            first_key, _ = tasks[0][1][0]
            review.save(self.cache, {first_key: "Z"})
            self.client.post.side_effect = [response("1Z"), response("1Z"), response("1B")]
            with self.assertRaises(ValueError):
                self.execute(URL)
        self.assertEqual(self.client.post.call_count, 2)
        self.assertFalse(self.dest.exists())

    def test_no_network_on_missing_cache_or_unsafe_endpoints(self):
        run.write_report(sample(), self.src)
        for url in (None, "http://example.invalid", URL + "?query", URL + "#frag", "https://user@example.invalid"):
            with self.subTest(url=url), self.assertRaises(ValueError):
                self.execute(url)
        self.http.Client.assert_not_called()
        self.assertFalse(self.dest.exists())


if __name__ == "__main__":
    unittest.main()
