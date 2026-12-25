"""analiz.py sınaması. Buradaki veriler UYDURMADIR, gerçek katılımcı değildir.

python -m unittest test_analiz
"""

import io
import tempfile
import unittest
from contextlib import redirect_stderr
from pathlib import Path

import analiz

HEADER = ("katilimci_kodu,sira,task_id,baslangic_ts,bitis_ts,sure_sn,basari_durumu,yardim_sayisi,yeniden_deneme,"
          "mod_gecisleri,komut_sayisi,duyulmayan_komut,ortalama_gecikme_ms,kritik_hata,guvenli_ret")


def survey(code, sus, **other):
    return [f"{code},S{i},{v}" for i, v in enumerate(sus, 1)] + [f"{code},{k},{v}" for k, v in other.items()]


class AnalizTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dir = Path(temp.name)

    def run_with(self, tasks, answers, header=HEADER, survey_header="kod,soru,cevap"):
        t, a, out = self.dir / "g.csv", self.dir / "a.csv", self.dir / "t.md"
        t.write_text("\ufeff" + "\n".join([header, *tasks]), encoding="utf-8")
        a.write_text("\n".join([survey_header, *answers]), encoding="utf-8")
        err = io.StringIO()
        with redirect_stderr(err):
            code = analiz.main([str(t), str(a), "-o", str(out)])
        return code, out.read_text(encoding="utf-8") if out.exists() else "", err.getvalue()

    def test_tablolar(self):
        code, text, _ = self.run_with(
            [
                "K1,1,G1A,0,20,20.0,2,0,1,0,2,0,500,0,0",
                "K1,2,G2A,30,90,60.0,1,2,0,0,4,0,,1,0",
                "K2,2,G1A,0,40,40.5,1,1,3,0,5,1,700,0,1",
                "K3,1,G1A,0,180,180.0,0,3,4,0,6,2,900,0,0",
                "PILOT,1,G1A,0,5,5.0,2,0,0,0,1,0,100,9,0",
            ],
            survey("K1", [4, 2, 4, 3, 3, 2, 5, 2, 4, 2], gorme="tam", C5=5, C6=3, A2_T=1, A2_G1=2, A2_G2=4)
            + survey("K2", [5, 1] * 5, gorme="az", C5=2)
            + survey("K3", [3] * 9, gorme="tam"),
        )
        self.assertEqual(code, 0)
        self.assertIn("3 kişi (az: 1, tam: 2)", text)
        # Süre yalnızca tamamlayanlardan: 20 ve 40,5 -> ortanca 30,25
        self.assertIn("| G1A | 1/3 (%33) | 1/3 (%33) | 1/3 (%33) | 30,25 (20-40,5) | 4 | 8 | 0 | 1 | 700 (500-900) |", text)
        self.assertIn("| G2A | 0/1 (%0) | 1/1 (%100) | 0/1 (%0) | 60 (tek değer) |", text)
        self.assertIn("| G1A | 2 | 1 | 0 |", text)
        self.assertIn("| K1 | 72,5 |", text)
        self.assertIn("| K2 | 100 |", text)
        self.assertIn("| K3 | - |", text)
        self.assertIn("86,25 (72,5-100)", text)
        self.assertIn("başlangıç 1 → G1 2 → G2 4", text)
        self.assertIn("- K1 G2A: 1 kritik hata", text)
        self.assertIn("- K1: uygulama yanlış bilgi verdiği hâlde güveni 5/5", text)
        self.assertNotIn("- K2: uygulama yanlış", text)
        self.assertIn("K3: SUS cevapları eksik", text)
        self.assertNotIn("PILOT", text)
        for forbidden in ("standart sapma", "p =", "p<"):
            self.assertNotIn(forbidden, text)

    def test_turkce_excel(self):
        code, text, _ = self.run_with(
            ["K1;1;G0B;0;12,5;12,5;2;0;0;1;1;0;;0;0"], ["K1;C6;3"], HEADER.replace(",", ";"), "kod;soru;cevap"
        )
        self.assertEqual(code, 0)
        self.assertIn("12,5 (tek değer)", text)
        self.assertIn("Yalnızca 1 katılımcı var", text)

    def test_hatali_veri_durdurur(self):
        good = "K1,1,G0B,0,12,12,2,0,0,1,1,0,,0,0"
        for tasks, answers, message in [
            ([good, good], ["K1,C6,3"], "iki kez var"),
            ([good.replace("K1", "Ayşe")], ["K1,C6,3"], "bilinmeyen kod"),
            ([good], ["K1,C6,7"], "1-5 olmalı"),
            ([good], ["K1,not,26.12.2026"], "tarih bulundu"),
            ([], ["K1,C6,3"], "eksik sütun"),
        ]:
            with self.subTest(message):
                code, _, err = self.run_with(tasks, answers)
                self.assertEqual(code, 1)
                self.assertIn(message, err)


if __name__ == "__main__":
    unittest.main()
