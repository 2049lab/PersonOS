"""The local Kristal embedder never mixes documents and query instructions."""
import http.client
import math
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import local_embeddings as encoder


class Encoder(unittest.TestCase):
    def test_warm_starts_server_without_sending_queries_and_tolerates_unavailability(self):
        model = encoder.LocalEmbeddings(Path("/missing"))
        self.assertFalse(model.warm())
        with patch.object(type(model), "installed", True), patch.object(model, "_start") as start, \
             patch.object(model, "_request", side_effect=AssertionError("Unexpected text")):
            self.assertTrue(model.warm())
            start.assert_called_once_with()
            start.side_effect = TimeoutError()
            self.assertFalse(model.warm())

    def test_bad_http_and_response_shapes_are_recoverable_provider_errors(self):
        model = encoder.LocalEmbeddings(Path("/missing"))
        for invalid in ({}, {"data": None}, {"data": [None]}, {"data": [{}]},
                        {"data": [{"index": 0, "embedding": [None] * 1024}]},
                        {"data": [{"index": True, "embedding": [1] * 1024}]}):
            with self.subTest(shape=type(invalid.get("data"))), patch.object(model, "_start"), \
                 patch.object(model, "_http", return_value=invalid):
                with self.assertRaises(ValueError):
                    model.embed(["测试"])
        for failure in (http.client.IncompleteRead(b"private"), KeyError("data"), TypeError("shape")):
            with patch.object(model, "_request", side_effect=failure):
                with self.assertRaises((OSError, ValueError)) as raised:
                    model.embed(["测试"])
                self.assertNotIn("private", str(raised.exception))

    def test_order_mrl_norm_and_query_instruction(self):
        model = encoder.LocalEmbeddings(Path("/missing"))
        raw = [{"index": i, "embedding": [float(i == 0), float(i == 1)] + [0.] * 510 + [8.] * 512}
               for i in (1, 0)]
        with patch.object(model, "_request", return_value=raw) as request:
            a, b = model.embed(["alpha", "beta"])
            self.assertEqual(request.call_args.args[0], ["alpha", "beta"])
            self.assertEqual((len(a), a[0], b[1]), (512, 1., 1.))
            model.embed(["a", "b"], query=True)
            self.assertEqual("Query: a", request.call_args.args[0][0])
            model.embed(["a", "b"], query=True, instruct="Find relevant passages")
            self.assertEqual("Instruct: Find relevant passages\nQuery: a", request.call_args.args[0][0])
            self.assertEqual(math.hypot(*a), 1.)
        for bad in (raw[:1], raw * 2, [raw[0]] * 2, [dict(index=i, embedding=[0.] * 1024) for i in range(2)]):
            with patch.object(model, "_request", return_value=bad):
                self.assertRaises(ValueError, model.embed, ["a", "b"])


if __name__ == "__main__":
    unittest.main()
