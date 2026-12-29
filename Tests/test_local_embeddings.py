"""The local Kristal embedder never mixes documents and query instructions."""
import math
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import local_embeddings as encoder


class Encoder(unittest.TestCase):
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
