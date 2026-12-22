#!/usr/bin/env python3
"""TL banknot ölçüm raporu.

Uygulamadaki "Para Modeli Ölçümü" sayfasının yazdığı `para_tahminleri_*.csv`
dosyasından karışıklık matrisi, sınıf bazlı Precision / Recall / F1,
tehlikeli karışmalar (5<->50, 10<->100, 20<->200), koşul bazlı doğruluk ve
red oranlarını çıkarır; kabul ölçütünü (Aşama 2) değerlendirir.

Kullanım:
    python currency_eval_report.py para_tahminleri_2026-12-22T10-00-00.csv --out rapor/

Yalnızca standart kütüphane gerekir; matplotlib kuruluysa matris görseli de çizilir.
"""
from __future__ import annotations

import argparse
import csv
import io
import os
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass, field

CLASSES = ["5", "10", "20", "50", "100", "200"]
REJECT = "red"
DANGEROUS = {("5", "50"), ("50", "5"), ("10", "100"), ("100", "10"), ("20", "200"), ("200", "20")}

# Kabul ölçütü (docs/para-test-protokolu.md)
MIN_GOOD_ACCURACY = 0.95
MAX_WRONG_RATE = 0.005
MAX_DANGEROUS = 0
MIN_REJECT_RATE = 0.95


@dataclass
class Row:
    file: str
    set: str
    truth: str
    face: str
    condition: str
    light: str
    issue: str
    outcome: str
    predicted: str
    confidence: float | None

    @property
    def accepted(self) -> bool:
        return self.outcome == "kabul"

    @property
    def said(self) -> str:
        """Kullanıcıya söylenen değer ya da 'red'."""
        return self.predicted if self.accepted and self.predicted else REJECT


def read_rows(path: str) -> list[Row]:
    with open(path, encoding="utf-8-sig", newline="") as f:
        return parse_rows(f.read())


def parse_rows(text: str) -> list[Row]:
    rows = []
    for r in csv.DictReader(io.StringIO(text.lstrip("\ufeff"))):
        conf = r.get("guven") or ""
        rows.append(
            Row(
                file=r.get("dosya", ""),
                set=r.get("set", ""),
                truth=r.get("gercek", ""),
                face=r.get("yuz", "bilinmiyor"),
                condition=r.get("durum", "bilinmiyor"),
                light=r.get("isik", "bilinmiyor"),
                issue=r.get("sorun", ""),
                outcome=r.get("karar", ""),
                predicted=r.get("tahmin", ""),
                confidence=float(conf) if conf else None,
            )
        )
    return rows


@dataclass
class ClassStats:
    tp: int = 0
    fp: int = 0
    fn: int = 0

    @property
    def precision(self) -> float:
        return self.tp / (self.tp + self.fp) if self.tp + self.fp else 0.0

    @property
    def recall(self) -> float:
        return self.tp / (self.tp + self.fn) if self.tp + self.fn else 0.0

    @property
    def f1(self) -> float:
        p, r = self.precision, self.recall
        return 2 * p * r / (p + r) if p + r else 0.0


@dataclass
class Report:
    good_total: int = 0
    good_correct: int = 0
    good_rejected: int = 0
    wrong: list[Row] = field(default_factory=list)
    matrix: dict[str, Counter] = field(default_factory=lambda: defaultdict(Counter))
    per_class: dict[str, ClassStats] = field(default_factory=lambda: {c: ClassStats() for c in CLASSES})
    dangerous: Counter = field(default_factory=Counter)
    overstated: int = 0
    understated: int = 0
    by_condition: dict[str, dict[str, list[int]]] = field(default_factory=dict)
    reject_sets: dict[str, list[int]] = field(default_factory=dict)  # set -> [reddedilen, toplam]
    bad_by_issue: dict[str, list[int]] = field(default_factory=dict)
    accepted_should_reject: list[Row] = field(default_factory=list)
    errors: int = 0

    @property
    def accuracy(self) -> float:
        return self.good_correct / self.good_total if self.good_total else 0.0

    @property
    def wrong_rate(self) -> float:
        n = self.good_total + sum(t for _, t in self.reject_sets.values())
        return len(self.wrong) / n if n else 0.0

    @property
    def dangerous_total(self) -> int:
        return sum(self.dangerous.values())

    @property
    def reject_rate(self) -> float:
        rej = sum(r for r, _ in self.reject_sets.values())
        tot = sum(t for _, t in self.reject_sets.values())
        return rej / tot if tot else 1.0

    def verdict(self) -> list[tuple[str, bool, str]]:
        return [
            ("Net banknot doğruluğu >= %95", self.accuracy >= MIN_GOOD_ACCURACY, f"%{self.accuracy * 100:.1f}"),
            ("Yanlış tutar oranı <= %0,5", self.wrong_rate <= MAX_WRONG_RATE, f"%{self.wrong_rate * 100:.2f}"),
            ("Tehlikeli karışma = 0", self.dangerous_total <= MAX_DANGEROUS, str(self.dangerous_total)),
            ("Kötü / negatif / çoklu red >= %95", self.reject_rate >= MIN_REJECT_RATE, f"%{self.reject_rate * 100:.1f}"),
        ]

    @property
    def passed(self) -> bool:
        return self.good_total > 0 and all(ok for _, ok, _ in self.verdict())


def build_report(rows: list[Row]) -> Report:
    rep = Report()
    for r in rows:
        if r.outcome == "hata":
            rep.errors += 1
            continue
        if r.set == "iyi" and r.truth in CLASSES:
            rep.good_total += 1
            said = r.said
            rep.matrix[r.truth][said] += 1
            for key, value in (("yuz", r.face), ("durum", r.condition), ("isik", r.light)):
                bucket = rep.by_condition.setdefault(key, {}).setdefault(value, [0, 0, 0])
                bucket[1] += 1
                if said == r.truth:
                    bucket[0] += 1
                elif said != REJECT:
                    bucket[2] += 1
            if said == r.truth:
                rep.good_correct += 1
                rep.per_class[r.truth].tp += 1
            else:
                rep.per_class[r.truth].fn += 1
                if said == REJECT:
                    rep.good_rejected += 1
                else:
                    rep.per_class.setdefault(said, ClassStats()).fp += 1
                    rep.wrong.append(r)
                    if (r.truth, said) in DANGEROUS:
                        rep.dangerous[(r.truth, said)] += 1
                    if said in CLASSES:
                        if int(said) > int(r.truth):
                            rep.overstated += 1
                        else:
                            rep.understated += 1
        elif r.set in ("kotu", "negatif", "coklu"):
            bucket = rep.reject_sets.setdefault(r.set, [0, 0])
            bucket[1] += 1
            if r.set == "kotu":
                ib = rep.bad_by_issue.setdefault(r.issue or "diger", [0, 0])
                ib[1] += 1
            if r.accepted:
                rep.accepted_should_reject.append(r)
                # Kötü sette doğru kupür kabul edildiyse zararsız ama yine "reddedilmedi" sayılır.
                if r.set == "kotu" and r.predicted and r.predicted != r.truth:
                    rep.wrong.append(r)
                    if (r.truth, r.predicted) in DANGEROUS:
                        rep.dangerous[(r.truth, r.predicted)] += 1
                elif r.set != "kotu":
                    rep.wrong.append(r)
            else:
                bucket[0] += 1
                if r.set == "kotu":
                    rep.bad_by_issue[r.issue or "diger"][0] += 1
    return rep


def pct(a: int, b: int) -> str:
    return f"%{a * 100 / b:.1f}" if b else "-"


SET_NAMES = {"kotu": "Kötü kareler", "negatif": "Para olmayanlar", "coklu": "Birden fazla banknot"}


def to_markdown(rep: Report, source: str) -> str:
    out = [f"# TL Banknot Ölçüm Raporu\n\nKaynak: `{os.path.basename(source)}`\n"]
    out.append(f"**Sonuç: {'GEÇTİ' if rep.passed else 'GEÇMEDİ'}**\n")
    out.append("| Ölçüt | Durum | Değer |\n|---|---|---|")
    for name, ok, value in rep.verdict():
        out.append(f"| {name} | {'✔' if ok else '✘'} | {value} |")
    out.append(
        f"\nNet banknot: {rep.good_total} fotoğraf · doğru {rep.good_correct} · "
        f"reddedilen {rep.good_rejected} · yanlış tutar {sum(1 for w in rep.wrong if w.set == 'iyi')}"
        f" (fazla söylenen {rep.overstated}, eksik söylenen {rep.understated}) · hata {rep.errors}\n"
    )

    cols = CLASSES + [REJECT]
    out.append("## Karışıklık matrisi (satır: gerçek, sütun: söylenen)\n")
    out.append("| gerçek \\ söylenen | " + " | ".join(cols) + " | toplam |")
    out.append("|---" * (len(cols) + 2) + "|")
    for t in CLASSES:
        row = rep.matrix.get(t, Counter())
        out.append(f"| **{t}** | " + " | ".join(str(row.get(c, 0)) for c in cols) + f" | {sum(row.values())} |")

    out.append("\n## Sınıf bazında\n")
    out.append("| Kupür | Precision | Recall | F1 | Destek |\n|---|---|---|---|---|")
    for c in CLASSES:
        s = rep.per_class[c]
        out.append(f"| {c} TL | {s.precision:.3f} | {s.recall:.3f} | {s.f1:.3f} | {s.tp + s.fn} |")

    out.append("\n## Tehlikeli karışmalar\n")
    out.append("| Gerçek → söylenen | Adet |\n|---|---|")
    for a, b in sorted(DANGEROUS, key=lambda p: (int(p[0]), int(p[1]))):
        out.append(f"| {a} → {b} | {rep.dangerous.get((a, b), 0)} |")

    out.append("\n## Koşul bazında (net banknot)\n")
    out.append("| Koşul | Değer | Doğru | Toplam | Doğruluk | Yanlış tutar |\n|---|---|---|---|---|---|")
    for key in ("yuz", "durum", "isik"):
        for value, (ok, tot, wrong) in sorted(rep.by_condition.get(key, {}).items()):
            out.append(f"| {key} | {value} | {ok} | {tot} | {pct(ok, tot)} | {wrong} |")

    out.append("\n## Reddedilmesi gerekenler\n")
    out.append("| Set | Reddedilen | Toplam | Oran |\n|---|---|---|---|")
    for s, (rej, tot) in sorted(rep.reject_sets.items()):
        out.append(f"| {SET_NAMES.get(s, s)} | {rej} | {tot} | {pct(rej, tot)} |")
    if rep.bad_by_issue:
        out.append("\n| Kötü kare sorunu | Reddedilen | Toplam | Oran |\n|---|---|---|---|")
        for issue, (rej, tot) in sorted(rep.bad_by_issue.items()):
            out.append(f"| {issue} | {rej} | {tot} | {pct(rej, tot)} |")

    if rep.wrong:
        out.append("\n## Yanlış söylenen tutarlar\n")
        out.append("| Dosya | Gerçek | Söylenen | Güven |\n|---|---|---|---|")
        for w in rep.wrong:
            conf = f"{w.confidence:.2f}" if w.confidence is not None else "-"
            out.append(f"| `{w.file}` | {w.truth or '-'} | {w.predicted} | {conf} |")
    if rep.accepted_should_reject:
        out.append("\n## Reddedilmesi gerekirken kabul edilenler\n")
        for w in rep.accepted_should_reject:
            out.append(f"- `{w.file}` → {w.predicted}")
    return "\n".join(out) + "\n"


def write_matrix_csv(rep: Report, path: str) -> None:
    cols = CLASSES + [REJECT]
    with open(path, "w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["gercek"] + cols)
        for t in CLASSES:
            w.writerow([t] + [rep.matrix.get(t, Counter()).get(c, 0) for c in cols])


def plot_matrix(rep: Report, path: str) -> bool:
    try:
        import matplotlib

        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        return False
    cols = CLASSES + [REJECT]
    data = [[rep.matrix.get(t, Counter()).get(c, 0) for c in cols] for t in CLASSES]
    fig, ax = plt.subplots(figsize=(7, 5.5))
    im = ax.imshow(data, cmap="Blues")
    ax.set_xticks(range(len(cols)), [f"{c}" for c in cols])
    ax.set_yticks(range(len(CLASSES)), [f"{c} TL" for c in CLASSES])
    ax.set_xlabel("Söylenen")
    ax.set_ylabel("Gerçek")
    peak = max((v for row in data for v in row), default=0)
    for i, row in enumerate(data):
        for j, v in enumerate(row):
            danger = (CLASSES[i], cols[j]) in DANGEROUS and v > 0
            ax.text(j, i, str(v), ha="center", va="center",
                    color="red" if danger else ("white" if v > peak / 2 else "black"),
                    fontweight="bold" if danger else "normal")
    fig.colorbar(im, ax=ax)
    ax.set_title("TL banknot karışıklık matrisi")
    fig.tight_layout()
    fig.savefig(path, dpi=150)
    plt.close(fig)
    return True


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv", help="Uygulamanın yazdığı para_tahminleri_*.csv")
    ap.add_argument("--out", default="para_raporu", help="Çıktı klasörü")
    args = ap.parse_args(argv)

    rows = read_rows(args.csv)
    rep = build_report(rows)
    os.makedirs(args.out, exist_ok=True)
    md = to_markdown(rep, args.csv)
    with open(os.path.join(args.out, "para_raporu.md"), "w", encoding="utf-8") as f:
        f.write(md)
    write_matrix_csv(rep, os.path.join(args.out, "karisiklik_matrisi.csv"))
    plotted = plot_matrix(rep, os.path.join(args.out, "karisiklik_matrisi.png"))
    print(md)
    print(f"Yazıldı: {args.out}/para_raporu.md, karisiklik_matrisi.csv" + (", karisiklik_matrisi.png" if plotted else ""))
    return 0 if rep.passed else 1


if __name__ == "__main__":
    sys.exit(main())
