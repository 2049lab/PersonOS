"""The algorithm has no lexical blacklist. Labels in the examples can be permuted."""
import math
import unittest
from collections import Counter

try:
    from . import salience
except ImportError:
    import salience


def fit(rows):
    vocab = sorted({word for _,_,text in rows for word in text.split() if word.isalpha()})
    words = {w:dict(n=sum(w in text.split() for _,_,text in rows)) for w in vocab}
    salience.fit(rows, words, lambda t, _: Counter(x for x in t.split() if x in words))
    return {k:v["signal"] for k,v in words.items()}


class SignalTests(unittest.TestCase):
    def test_name_does_not_matter(self):
        rows = [(str(i),str(i%8),("amber maple " if i%4==0 else "cedar pine " if i%4==1 else "ash bark " if i%4==2 else "sea oak ")+str(i)) for i in range(80)]
        first = fit(rows)
        self.assertEqual(first,fit(list(reversed(rows))))
        self.assertGreater(first["amber"]["linked"],0)
        for word in ("md","一会儿","不知道","cobalt"):
            changed = fit([(a,b,c.replace("amber",word)) for a,b,c in rows])
            self.assertEqual(changed[word]["linked"],first["amber"]["linked"])
            self.assertEqual(changed[word]["state"],first["amber"]["state"])

    def test_uniform_background_and_scope_size(self):
        rows = [(str(i),str(i%8),"every "+("ocean " if i%8<2 else "sun ")+str(i)) for i in range(80)]
        z=fit(rows)
        self.assertAlmostEqual(z["every"]["kl"],0)
        self.assertGreater(z["ocean"]["kl"],1)
        self.assertEqual(z["every"]["linked"],0)
        self.assertEqual(z["every"]["state"],"不足")

    def test_repeats_are_not_independent_contexts(self):
        rows = [(str(i),str(i%8),"amber maple" if i<25 else "pine "+str(i)) for i in range(80)]
        self.assertEqual(fit(rows)["amber"]["linked"],0)

    def test_one_row_per_group_cannot_distinguish_group_concentration(self):
        rows = [(str(i), str(i), ("aa ab ac ad ae af ag ah ai aj ak " if i < 12 else "other ") + str(i))
                for i in range(24)]
        row = fit(rows)["aa"]
        self.assertAlmostEqual(row["kl"], 1)
        self.assertEqual(row["state"], "不足")
        self.assertIsNone(row["pct"])
        self.assertEqual(fit(rows * 2)["aa"]["state"], "不足")

    def test_structure_precedes_calibration_and_excludes_reference_terms(self):
        for n, fields, state in [(6, 4, "结构"), (5, 4, "不足"), (6, 3, "不足")]:
            words = {"zz": dict(n=n)}
            rows = [(str(i), "unit", "file.zz" if i < fields else "zz") for i in range(n)]
            salience.fit(rows, words, lambda t, _: {"zz"})
            self.assertEqual(words["zz"]["signal"]["state"], state)

        terms = "aa ab ac ad ae af ag ah ai aj ak".split()
        rows = [(str(i), str(i % 3), " ".join(terms) + " file.zz " + str(i)) for i in range(12)]
        words = {term: dict(n=len(rows)) for term in terms + ["zz"]}
        salience.fit(rows, words, lambda t, _: words.keys())
        self.assertEqual(words["zz"]["signal"]["state"], "结构")
        self.assertEqual(words["aa"]["signal"]["peers"], 10)

    def test_usable_distribution_splits_repeated_text_across_distinct_groups(self):
        long = "amber " + " ".join("z" + chr(97+i//26) + chr(97+i%26) for i in range(60))
        rows = [("1", "red", "amber one"), ("2", "red", "amber one"), ("3", "blue", "amber one"),
                ("4", "red", "amber two"), ("5", "blue", "pine"), ("6", "green", "other"),
                ("7", "red", long)]
        row = fit(rows)["amber"]
        self.assertEqual(row, fit(rows[::-1])["amber"])
        self.assertEqual(row["support"], 2)
        self.assertAlmostEqual(row["support_kl"], .75 + .25 * math.log2(2/3))
        self.assertAlmostEqual(row["kl"], .8 * math.log2(7/5) + .2 * math.log2(7/10))
        self.assertIsNone(fit(rows)["zaa"]["support_kl"])

    def test_repetition_does_not_change_peer_percentile(self):
        rows = [(str(i), str(i % 3), term + " " + str(i))
                for term in ("amber", "aa ab ac ad ae af ag ah ai aj ak") for i in range(12)]
        repeated = fit(rows + [rows[0]] * 30)
        self.assertNotEqual(repeated["amber"]["kl"], repeated["aa"]["kl"])
        self.assertEqual(repeated["amber"]["pct"], .5)
        self.assertEqual(repeated["amber"]["pct"], fit(rows)["amber"]["pct"])

    def test_syntax_and_form_are_observations(self):
        self.assertEqual(salience.form("zz","zz"),"alone")
        self.assertEqual(salience.form("zz","zz好吧"),"first")
        self.assertEqual(salience.form("zz","file.zz"),"suffix")
        self.assertEqual(salience.form("zz",'{"zz": 1}'),"field")
        self.assertEqual(salience.form("zz","later zz"),"other")



class TermOrderTests(unittest.TestCase):
    def test_ambiguous_and_missing_terms_are_ranked_without_changing_visibility(self):
        words = {
            "amber": dict(n=8, nlp={"idf": 4}, signal={"pct": 0.8}, common=True),
            "spruce": dict(n=8, nlp={"idf": 4}, signal={"pct": 0.2}, common=False),
            "quartz": dict(n=8, nlp={"idf": None}, signal={"pct": None}, common=False),
            "hazel": dict(n=8, nlp={"idf": 2}, signal={"pct": 0.8}, common=False),
        }
        salience.order_terms(words)
        self.assertGreater(words["amber"]["specificity"], words["spruce"]["specificity"])
        self.assertGreater(words["amber"]["specificity"], words["hazel"]["specificity"])
        self.assertGreater(words["quartz"]["specificity"], words["spruce"]["specificity"])
        self.assertTrue(words["amber"]["common"])
        self.assertFalse(words["hazel"]["common"])

    def test_empty_reference_uses_log_frequency(self):
        words = {"ash": dict(n=10), "elm": dict(n=12)}
        salience.order_terms(words)
        self.assertGreater(words["elm"]["specificity"], words["ash"]["specificity"])
