"""python -m unittest test_currency_eval_report (ai-pipeline klasöründen)."""
import unittest

import currency_eval_report as r

HEADER = "dosya,set,gercek,yuz,durum,isik,sorun,karar,tahmin,guven,kutu_sayisi,ham_etiketler,kalite_red,gecikme_ms,hata\n"


def row(f, s, truth, outcome, pred, face="on", cond="duz", light="aydinlik", issue=""):
    return f"{f},{s},{truth},{face},{cond},{light},{issue},{outcome},{pred},0.9,1,,,{50},\n"


class ReportTest(unittest.TestCase):
    def build(self, body):
        return r.build_report(r.parse_rows("\ufeff" + HEADER + body))

    def test_perfect_run_passes(self):
        body = "".join(row(f"iyi/{c}/a{i}.jpg", "iyi", c, "kabul", c) for c in r.CLASSES for i in range(4))
        body += row("kotu/5/bulanik_1.jpg", "kotu", "5", "dusuk_guven", "5", issue="bulanik")
        body += row("negatif/fis_1.jpg", "negatif", "", "yok", "")
        rep = self.build(body)
        self.assertEqual(rep.good_total, 24)
        self.assertAlmostEqual(rep.accuracy, 1.0)
        self.assertTrue(rep.passed)
        self.assertEqual(rep.per_class["50"].f1, 1.0)

    def test_dangerous_and_rejections(self):
        body = row("iyi/5/a.jpg", "iyi", "5", "kabul", "50", light="los")
        body += row("iyi/5/b.jpg", "iyi", "5", "dusuk_guven", "5")
        body += row("iyi/20/c.jpg", "iyi", "20", "kabul", "20")
        body += row("iyi/200/d.jpg", "iyi", "200", "kabul", "20")
        body += row("coklu/x.jpg", "coklu", "", "kabul", "100")
        body += row("kotu/50/kismi_1.jpg", "kotu", "50", "kabul", "50", issue="kismi")
        rep = self.build(body)
        self.assertEqual(rep.good_total, 4)
        self.assertEqual(rep.good_correct, 1)
        self.assertEqual(rep.good_rejected, 1)
        self.assertEqual(rep.dangerous[("5", "50")], 1)
        self.assertEqual(rep.dangerous[("200", "20")], 1)
        self.assertEqual(rep.overstated, 1)
        self.assertEqual(rep.understated, 1)
        self.assertEqual(rep.matrix["5"]["red"], 1)
        self.assertEqual(rep.per_class["50"].fp, 1)
        self.assertEqual(rep.per_class["5"].recall, 0.0)
        self.assertEqual(rep.reject_sets["coklu"], [0, 1])
        self.assertEqual(rep.bad_by_issue["kismi"], [0, 1])
        self.assertEqual(len(rep.wrong), 3)  # 5->50, 200->20, çoklu kabul (kötü-doğru zararsız)
        self.assertFalse(rep.passed)
        md = r.to_markdown(rep, "x.csv")
        self.assertIn("GEÇMEDİ", md)
        self.assertIn("| 5 → 50 | 1 |", md)
        self.assertIn("| isik | los | 0 | 1 | %0.0 | 1 |", md)

    def test_errors_are_not_counted_as_rejections(self):
        rep = self.build(row("negatif/a.jpg", "negatif", "", "hata", ""))
        self.assertEqual(rep.errors, 1)
        self.assertEqual(rep.reject_sets, {})


if __name__ == "__main__":
    unittest.main()
