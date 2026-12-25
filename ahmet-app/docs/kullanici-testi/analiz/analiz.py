"""Kullanıcı testi verisinden tezde kullanılacak betimsel tabloları üretir.

    python analiz.py gorevler.csv anket.csv -o tablolar.md

gorevler.csv  Test Modu'nun `test_kayitlari.csv` dosyası. Kronometreyle
              düzeltilir, uygulamada olmayan G0A satırları elle eklenir.
anket.csv     `anket_sablonu.csv` biçiminde: kod, soru, cevap.

3-5 kişilik grupta ortalama, standart sapma ve p-değeri bilerek üretilmez:
ortanca, en düşük, en yüksek ve kişi kişi değerler verilir. PILOT kodlu
satırlar atlanır. Eksik veri doldurulmaz, uyarı olarak yazılır.
"""

import argparse
import csv
import re
import sys
from collections import defaultdict
from pathlib import Path
from statistics import median

TASKS = ["G0A", "G0B", "G0C", "G1A", "G1B", "G1C", "G2A", "G2B", "G2C", "G2D", "G3A", "G3B", "G3C"]
CODES = ["K1", "K2", "K3", "K4", "K5"]
SUS = [f"S{i}" for i in range(1, 11)]
PERCEPTION = {
    "C1": "Ses yönünü kolayca anladım",
    "C2": "Titreşimleri ayırt edebildim",
    "C3": "Uygulama konuşurken çevremi duymakta zorlandım (düşük iyi)",
    "C4": "Zihnim yoruldu (düşük iyi)",
    "C5": "Söylediği bilgilere güvendim",
    "C6": "Konuşma miktarı (3 = tam kararında)",
}
DATE = re.compile(r"\b(\d{1,2}[./-]\d{1,2}[./-]\d{4}|\d{4}-\d{2}-\d{2})\b")


class InputError(Exception):
    pass


def number(text):
    """"12,5" ve "12.5" aynı sayıdır; Türkçe Excel virgülle kaydeder."""
    text = (text or "").strip().replace(",", ".")
    return float(text) if text else None


def read(path, required):
    text = path.read_text(encoding="utf-8-sig")
    if DATE.search(text):
        raise InputError(f"{path.name}: tarih bulundu ({DATE.search(text)[0]}). Tarih, kodu ele verebilir; silip yeniden deneyin.")
    first = text.splitlines()[0] if text.strip() else ""
    rows = list(csv.DictReader(text.splitlines(), delimiter=";" if first.count(";") > first.count(",") else ","))
    missing = [c for c in required if not rows or c not in rows[0]]
    if missing:
        raise InputError(f"{path.name}: eksik sütun: {', '.join(missing)}")
    return rows


def load_tasks(path):
    rows = []
    for i, r in enumerate(read(path, ["katilimci_kodu", "task_id", "sira", "sure_sn", "basari_durumu"]), 2):
        code, task = r["katilimci_kodu"].strip(), r["task_id"].strip()
        if code == "PILOT":
            continue
        if code not in CODES or task not in TASKS:
            raise InputError(f"{path.name}, satır {i}: bilinmeyen kod ya da görev: {code} {task}")
        score = number(r["basari_durumu"])
        if score not in (0, 1, 2):
            raise InputError(f"{path.name}, satır {i}: basari_durumu 0, 1 ya da 2 olmalı")
        if any(x["code"] == code and x["task"] == task for x in rows):
            raise InputError(f"{path.name}, satır {i}: {code} {task} iki kez var; geçerli olanı bırakın")
        rows.append({
            "code": code, "task": task, "score": int(score), "order": number(r["sira"]), "seconds": number(r["sure_sn"]),
            **{key: number(r.get(column)) for key, column in (
                ("help", "yardim_sayisi"), ("retry", "yeniden_deneme"), ("critical", "kritik_hata"),
                ("refusal", "guvenli_ret"), ("latency", "ortalama_gecikme_ms"),
            )},
        })
    return rows


def load_survey(path):
    answers = defaultdict(dict)
    for i, r in enumerate(read(path, ["kod", "soru", "cevap"]), 2):
        code, question, value = r["kod"].strip(), r["soru"].strip(), (r["cevap"] or "").strip()
        if code == "PILOT" or not value:
            continue
        if code not in CODES:
            raise InputError(f"{path.name}, satır {i}: bilinmeyen kod: {code}")
        if question == "gorme":
            answers[code][question] = value
            continue
        n = number(value)
        if n not in (1, 2, 3, 4, 5):
            raise InputError(f"{path.name}, satır {i}: cevap 1-5 olmalı: {value}")
        answers[code][question] = int(n)
    return answers


def sus_score(a):
    """Brooke (1996). On cevaptan biri bile yoksa puan hesaplanmaz."""
    if any(q not in a for q in SUS):
        return None
    return 2.5 * sum((a[q] - 1) if i % 2 == 0 else (5 - a[q]) for i, q in enumerate(SUS))


def fmt(x):
    return f"{x:.2f}".rstrip("0").rstrip(".").replace(".", ",")


def spread(values):
    values = [v for v in values if v is not None]
    if not values:
        return "-"
    if len(values) == 1:
        return f"{fmt(values[0])} (tek değer)"
    return f"{fmt(median(values))} ({fmt(min(values))}-{fmt(max(values))})"


def share(k, n):
    return f"{k}/{n} (%{round(100 * k / n)})"


def total(rows, key):
    values = [r[key] for r in rows if r[key] is not None]
    return fmt(sum(values)) if values else "-"


def table(header, rows):
    return "\n".join(["| " + " | ".join(header) + " |", "|" + "---|" * len(header)] + ["| " + " | ".join(r) + " |" for r in rows])


def report(tasks, survey):
    codes = [c for c in CODES if c in survey or any(r["code"] == c for r in tasks)]
    if not codes:
        raise InputError("Katılımcı verisi yok (PILOT satırları sayılmaz).")
    out, warnings = [], []
    vision = defaultdict(int)
    for c in codes:
        vision[survey.get(c, {}).get("gorme", "belirtilmedi")] += 1

    out.append(f"Katılımcı: {len(codes)} kişi ({', '.join(f'{k}: {v}' for k, v in sorted(vision.items()))}).")
    if len(codes) < 3:
        warnings.append(f"Yalnızca {len(codes)} katılımcı var; kabul ölçütü 3-5 kişi.")

    out.append("\n## Tablo 1. Görev sonuçları\n")
    rows = []
    for t in TASKS:
        of = [r for r in tasks if r["task"] == t]
        if not of:
            continue
        done = [r["seconds"] for r in of if r["score"] > 0]
        rows.append([
            t, share(sum(r["score"] == 2 for r in of), len(of)), share(sum(r["score"] == 1 for r in of), len(of)),
            share(sum(r["score"] == 0 for r in of), len(of)), spread(done), total(of, "help"), total(of, "retry"),
            total(of, "critical"), total(of, "refusal"), spread([r["latency"] for r in of]),
        ])
    out.append(table(["Görev", "Yardımsız", "Yardımla", "Tamamlanamadı", "Süre, sn", "Yardım", "Yeniden deneme",
                      "Kritik hata", "Güvenli ret", "Gecikme, ms"], rows))
    out.append("\nSüre ve gecikme: ortanca (en düşük-en yüksek). Süre yalnızca tamamlanan görevlerdendir. Sayılar toplamdır.")

    out.append("\n## Tablo 2. Kişi kişi sonuç\n")
    by = {(r["code"], r["task"]): r for r in tasks}
    seen = [t for t in TASKS if any(r["task"] == t for r in tasks)]
    out.append(table(["Görev", *codes], [[t, *(str(by[c, t]["score"]) if (c, t) in by else "-" for c in codes)] for t in seen]))
    out.append("\n2: yardımsız, 1: yardımla, 0: tamamlanamadı, -: denenmedi.")
    for c in codes:
        absent = [t for t in TASKS if (c, t) not in by]
        if absent:
            warnings.append(f"{c}: kaydı olmayan görevler: {', '.join(absent)}")

    out.append("\n## Tablo 3. SUS\n")
    scores = {c: sus_score(survey.get(c, {})) for c in codes}
    out.append(table(["Katılımcı", "Puan (0-100)"], [[c, "-" if s is None else fmt(s)] for c, s in scores.items()]))
    out.append(f"\nOrtanca (en düşük-en yüksek): {spread(list(scores.values()))}. Puan yüzde değildir.")
    warnings += [f"{c}: SUS cevapları eksik, puan hesaplanmadı" for c, s in scores.items() if s is None]

    out.append("\n## Tablo 4. Algı soruları (1-5)\n")
    out.append(table(["Soru", *codes, "Ortanca (en düşük-en yüksek)"], [
        [f"{q}. {title}", *(str(survey.get(c, {}).get(q, "-")) for c in codes), spread([survey.get(c, {}).get(q) for c in codes])]
        for q, title in PERCEPTION.items()
    ]))

    out.append("\n## Tablo 5. Görev sonrası zorluk ve yorgunluk (1-5)\n")
    out.append(table(["Görev", "Zorluk", "Yorgunluk"], [
        [f"Görev {g}", *(spread([survey.get(c, {}).get(f"{q}_G{g}") for c in codes]) for q in ("A1", "A2"))] for g in range(4)
    ]))
    rows = []
    for c in codes:
        first = {}
        for r in tasks:
            if r["code"] == c and r["order"] is not None:
                g = r["task"][1]
                first[g] = min(first.get(g, r["order"]), r["order"])
        a = survey.get(c, {})
        steps = [("başlangıç", a.get("A2_T"))] + [(f"G{g}", a.get(f"A2_G{g}")) for g in sorted(first, key=first.get)]
        rows.append([c, " → ".join(f"{name} {value if value is not None else '-'}" for name, value in steps)])
    out.append("\nYorgunluğun oturum içindeki seyri, görevlerin yapıldığı sırayla:\n")
    out.append(table(["Katılımcı", "Yorgunluk"], rows))

    out.append("\n## P0 adayları\n")
    critical = [r for r in tasks if r["critical"]]
    lines = [f"- {r['code']} {r['task']}: {fmt(r['critical'])} kritik hata" for r in critical]
    for c in codes:
        trust = survey.get(c, {}).get("C5")
        if trust is not None and trust >= 4 and any(r["code"] == c for r in critical):
            lines.append(f"- {c}: uygulama yanlış bilgi verdiği hâlde güveni {trust}/5. Hatayı fark etmemiş olabilir.")
    out.append("\n".join(lines) if lines else "Kritik hata kaydı yok. Bu, uygulamanın hata yapmayacağını göstermez.")

    if warnings:
        out.append("\n## Eksik veri\n")
        out.append("\n".join(f"- {w}" for w in warnings))
    return "\n".join(out) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("gorevler", type=Path)
    parser.add_argument("anket", type=Path)
    parser.add_argument("-o", "--cikti", type=Path)
    args = parser.parse_args(argv)
    try:
        text = report(load_tasks(args.gorevler), load_survey(args.anket))
    except (InputError, OSError, ValueError) as e:
        print(f"Hata: {e}", file=sys.stderr)
        return 1
    if args.cikti:
        args.cikti.write_text(text, encoding="utf-8", newline="\n")
        print(f"Yazıldı: {args.cikti}")
    else:
        print(text)
    return 0


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    sys.exit(main())
