"""
Otomatik Excel (.xlsx) kayıt modülü (Madeni Paralar + Banknotlar).

Özellikler:
- 'Kayitlar' sayfasına zaman damgalı, tüm güncel TL kupürleri (5 kr - 200 TL)
  ve toplam tutarlı yeni satır ekler.
- 'Ozet' sayfasında dinamik Excel formülleriyle (=SUM, =COUNTA, =MAX) canlı genel özet sunar.
- Excel dosyası başka bir programda açık unutulursa (PermissionError) programı çökertmez;
  yedek CSV yazar, kuyruğa alır ve dosya kapanır kapanmaz bekleyen kayıtları aktarır.
"""

from __future__ import annotations

import csv
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional

from openpyxl import Workbook, load_workbook
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter

from config import ALL_DENOMINATIONS, DEFAULT_EXCEL_FILE, DENOM_BY_CODE, DENOM_ORDER


@dataclass
class MoneyLogRecord:
    """Excel'e yazılacak tek bir sayım kaydı."""

    date_str: str
    time_str: str
    counts: Dict[str, int]
    total_items: int
    total_tl: float

    @property
    def total_coins(self) -> int:
        return self.total_items


class ExcelMoneyLogger:
    """Madeni para + banknot sayım geçmişini biçimlendirilmiş Excel dosyasına yazar."""

    HEADERS: List[str] = (
        ["Kayıt No", "Tarih", "Saat"]
        + [d.label for d in ALL_DENOMINATIONS]
        + ["Toplam Adet", "Toplam Tutar (TL)"]
    )

    COL_WIDTHS: List[int] = (
        [10, 12, 10]
        + [8] * len(ALL_DENOMINATIONS)
        + [13, 18]
    )

    def __init__(self, excel_path: str = DEFAULT_EXCEL_FILE) -> None:
        self.excel_path = Path(excel_path)
        self.backup_csv_path = self.excel_path.with_name(f"{self.excel_path.stem}_yedek.csv")

        self._pending: List[MoneyLogRecord] = []
        self.total_saved_records: int = 0
        self.last_record: Optional[MoneyLogRecord] = None
        self.last_error: str = ""

        # Stiller
        self._header_fill = PatternFill(start_color="1F4E78", end_color="1F4E78", fill_type="solid")
        self._header_font = Font(name="Calibri", size=11, bold=True, color="FFFFFF")
        self._title_fill = PatternFill(start_color="2F5597", end_color="2F5597", fill_type="solid")
        self._title_font = Font(name="Calibri", size=13, bold=True, color="FFFFFF")
        self._zebra_fill = PatternFill(start_color="F2F6FC", end_color="F2F6FC", fill_type="solid")
        self._accent_fill = PatternFill(start_color="E2EFDA", end_color="E2EFDA", fill_type="solid")
        self._bold_font = Font(name="Calibri", size=11, bold=True)
        self._normal_font = Font(name="Calibri", size=11)
        thin = Side(border_style="thin", color="D0D7DE")
        self._border = Border(left=thin, right=thin, top=thin, bottom=thin)

        self._ensure_workbook_initialized()

    @property
    def pending_count(self) -> int:
        return len(self._pending)

    def _create_new_workbook(self) -> Workbook:
        wb = Workbook()

        # Sayfa 1: Kayitlar
        ws = wb.active
        ws.title = "Kayitlar"
        ws.append(self.HEADERS)

        for col_idx, width in enumerate(self.COL_WIDTHS, start=1):
            cell = ws.cell(row=1, column=col_idx)
            cell.fill = self._header_fill
            cell.font = self._header_font
            cell.alignment = Alignment(horizontal="center", vertical="center")
            cell.border = self._border
            ws.column_dimensions[get_column_letter(col_idx)].width = width

        ws.row_dimensions[1].height = 24
        ws.freeze_panes = "A2"
        ws.auto_filter.ref = f"A1:{get_column_letter(len(self.HEADERS))}1"

        # Sayfa 2: Ozet
        ws_sum = wb.create_sheet(title="Ozet")
        self._build_summary_sheet(ws_sum)
        return wb

    def _build_summary_sheet(self, ws_sum) -> None:
        total_items_col = get_column_letter(3 + len(ALL_DENOMINATIONS) + 1)
        total_tl_col = get_column_letter(3 + len(ALL_DENOMINATIONS) + 2)

        ws_sum.merge_cells("A1:D1")
        ws_sum["A1"] = "TL Para & Banknot Sayım Özeti (Canlı Excel Formülleri)"
        ws_sum["A1"].fill = self._title_fill
        ws_sum["A1"].font = self._title_font
        ws_sum["A1"].alignment = Alignment(horizontal="center", vertical="center")
        ws_sum.row_dimensions[1].height = 28

        metrics = [
            ("Toplam Kayıt Sayısı", "=COUNTA(Kayitlar!A2:A100000)", "0"),
            ("Kayıtlardaki Toplam Para Adedi", f"=SUM(Kayitlar!{total_items_col}2:{total_items_col}100000)", "#,##0"),
            ("Kayıtlardaki Kümülatif Tutar (TL)", f"=SUM(Kayitlar!{total_tl_col}2:{total_tl_col}100000)", '#,##0.00 "₺"'),
            (
                "En Yüksek Tek Seferlik Tutar (TL)",
                f"=IF(COUNTA(Kayitlar!{total_tl_col}2:{total_tl_col}100000)=0,0,MAX(Kayitlar!{total_tl_col}2:{total_tl_col}100000))",
                '#,##0.00 "₺"',
            ),
            ("Son Kaydedilen Tutar (TL)", 0.0, '#,##0.00 "₺"'),
        ]

        for idx, (label, formula, num_fmt) in enumerate(metrics, start=3):
            c_lbl = ws_sum.cell(row=idx, column=1, value=label)
            c_val = ws_sum.cell(row=idx, column=2, value=formula)
            c_lbl.font = self._bold_font
            c_val.font = self._bold_font
            c_val.number_format = num_fmt
            c_val.alignment = Alignment(horizontal="right", vertical="center")
            c_lbl.border = self._border
            c_val.border = self._border
            if idx == 5:
                c_lbl.fill = self._accent_fill
                c_val.fill = self._accent_fill

        # Kupür bazlı özet tablosu (5 kr -> 200 TL)
        start_row = 10
        sub_headers = ["Kupür", "Birim Değer (TL)", "Toplam Sayılan Adet", "Toplam Tutar (TL)"]
        for col_idx, h_text in enumerate(sub_headers, start=1):
            c = ws_sum.cell(row=start_row, column=col_idx, value=h_text)
            c.fill = self._header_fill
            c.font = self._header_font
            c.alignment = Alignment(horizontal="center", vertical="center")
            c.border = self._border
        ws_sum.row_dimensions[start_row].height = 22

        for i, code in enumerate(DENOM_ORDER):
            r = start_row + 1 + i
            info = DENOM_BY_CODE[code]
            log_col = get_column_letter(4 + i)

            c1 = ws_sum.cell(row=r, column=1, value=info.label)
            c2 = ws_sum.cell(row=r, column=2, value=info.value_tl)
            c3 = ws_sum.cell(row=r, column=3, value=f"=SUM(Kayitlar!{log_col}2:{log_col}100000)")
            c4 = ws_sum.cell(row=r, column=4, value=f"=B{r}*C{r}")

            c1.alignment = Alignment(horizontal="center")
            c2.number_format = '#,##0.00 "₺"'
            c3.number_format = "#,##0"
            c4.number_format = '#,##0.00 "₺"'

            for c in (c1, c2, c3, c4):
                c.font = self._normal_font
                c.border = self._border
                if i % 2 == 1:
                    c.fill = self._zebra_fill

        tot_row = start_row + 1 + len(DENOM_ORDER)
        ws_sum.cell(row=tot_row, column=1, value="GENEL TOPLAM").font = self._bold_font
        ws_sum.cell(row=tot_row, column=2, value="").border = self._border
        c_cnt = ws_sum.cell(row=tot_row, column=3, value=f"=SUM(C{start_row + 1}:C{tot_row - 1})")
        c_sum = ws_sum.cell(row=tot_row, column=4, value=f"=SUM(D{start_row + 1}:D{tot_row - 1})")
        c_cnt.number_format = "#,##0"
        c_sum.number_format = '#,##0.00 "₺"'
        for col_idx in range(1, 5):
            cell = ws_sum.cell(row=tot_row, column=col_idx)
            cell.font = self._bold_font
            cell.fill = self._accent_fill
            cell.border = self._border

        ws_sum.column_dimensions["A"].width = 38
        ws_sum.column_dimensions["B"].width = 20
        ws_sum.column_dimensions["C"].width = 22
        ws_sum.column_dimensions["D"].width = 22

    def _ensure_workbook_initialized(self) -> None:
        self.excel_path.parent.mkdir(parents=True, exist_ok=True)
        if not self.excel_path.exists():
            try:
                wb = self._create_new_workbook()
                wb.save(self.excel_path)
                self.total_saved_records = 0
                self.last_error = ""
            except PermissionError:
                self.last_error = "Excel dosyasi baska programda acik!"
            return

        try:
            wb = load_workbook(self.excel_path)
            if "Kayitlar" in wb.sheetnames:
                ws = wb["Kayitlar"]
                self.total_saved_records = max(0, ws.max_row - 1)
            wb.close()
        except Exception:
            self.total_saved_records = 0

    def _append_backup_csv(self, rec: MoneyLogRecord) -> None:
        file_exists = self.backup_csv_path.exists()
        try:
            with self.backup_csv_path.open("a", newline="", encoding="utf-8-sig") as f:
                writer = csv.writer(f, delimiter=";")
                if not file_exists:
                    writer.writerow(self.HEADERS[1:])
                writer.writerow([
                    rec.date_str,
                    rec.time_str,
                    *(rec.counts.get(code, 0) for code in DENOM_ORDER),
                    rec.total_items,
                    f"{rec.total_tl:.2f}",
                ])
        except OSError:
            pass

    def log(self, counts: Dict[str, int], total_tl: float, timestamp: Optional[datetime] = None) -> bool:
        """Yeni sayım kaydını kuyruğa ekler, CSV yedeğini yazar ve Excel'e aktarır."""
        dt = datetime.now() if timestamp is None else timestamp
        norm_counts = {code: int(counts.get(code, 0)) for code in DENOM_ORDER}
        rec = MoneyLogRecord(
            date_str=dt.strftime("%Y-%m-%d"),
            time_str=dt.strftime("%H:%M:%S"),
            counts=norm_counts,
            total_items=sum(norm_counts.values()),
            total_tl=round(float(total_tl), 2),
        )
        self.last_record = rec
        self._append_backup_csv(rec)
        self._pending.append(rec)
        return self.try_flush()

    def try_flush(self) -> bool:
        """Bekleyen kayıtları Excel dosyasına yazmayı dener."""
        if not self._pending:
            return True

        try:
            if self.excel_path.exists():
                wb = load_workbook(self.excel_path)
                if "Kayitlar" not in wb.sheetnames:
                    wb.close()
                    wb = self._create_new_workbook()
            else:
                wb = self._create_new_workbook()

            ws = wb["Kayitlar"]
            if "Ozet" not in wb.sheetnames:
                ws_sum = wb.create_sheet(title="Ozet")
                self._build_summary_sheet(ws_sum)
            else:
                ws_sum = wb["Ozet"]

            for rec in self._pending:
                next_row = ws.max_row + 1
                record_no = next_row - 1
                row_values = [
                    record_no,
                    rec.date_str,
                    rec.time_str,
                    *(rec.counts.get(code, 0) for code in DENOM_ORDER),
                    rec.total_items,
                    rec.total_tl,
                ]
                ws.append(row_values)

                is_zebra = (record_no % 2 == 0)
                for col_idx in range(1, len(self.HEADERS) + 1):
                    cell = ws.cell(row=next_row, column=col_idx)
                    cell.font = self._bold_font if col_idx == len(self.HEADERS) else self._normal_font
                    cell.border = self._border
                    if is_zebra:
                        cell.fill = self._zebra_fill

                    if col_idx == len(self.HEADERS):
                        cell.number_format = '#,##0.00 "₺"'
                        cell.alignment = Alignment(horizontal="right", vertical="center")
                    else:
                        cell.alignment = Alignment(horizontal="center", vertical="center")

                ws_sum["B7"] = rec.total_tl

            ws.auto_filter.ref = f"A1:{get_column_letter(len(self.HEADERS))}{ws.max_row}"
            wb.save(self.excel_path)
            wb.close()

            self.total_saved_records = max(0, ws.max_row - 1)
            self._pending.clear()
            self.last_error = ""
            return True

        except PermissionError:
            self.last_error = "Excel dosyasi acik! Kapatinca otomatik yazilacak."
            return False
        except Exception as exc:
            self.last_error = f"Excel yazma hatasi: {exc}"
            return False

    def read_recent_records(self, limit: int = 50) -> List[Dict[str, object]]:
        """Excel'deki kayıtlı satırları (en yeni üstte) mobil geçmiş çekmecesi için okur."""
        records: List[Dict[str, object]] = []
        if self.excel_path.exists():
            try:
                wb = load_workbook(self.excel_path, read_only=True, data_only=True)
                if "Kayitlar" in wb.sheetnames:
                    ws = wb["Kayitlar"]
                    rows = list(ws.iter_rows(min_row=2, values_only=True))
                    for row in rows[-limit:]:
                        if not row or row[0] is None:
                            continue
                        counts = {}
                        for i, code in enumerate(DENOM_ORDER):
                            val = row[3 + i] if (3 + i) < len(row) else 0
                            counts[code] = int(val or 0)
                        total_items = int(row[3 + len(DENOM_ORDER)] or sum(counts.values()))
                        total_tl = float(row[4 + len(DENOM_ORDER)] or 0.0)
                        records.append({
                            "id": int(row[0]),
                            "date": str(row[1] or ""),
                            "time": str(row[2] or ""),
                            "counts": counts,
                            "total_items": total_items,
                            "total_tl": round(total_tl, 2),
                            "pending": False,
                        })
                wb.close()
            except Exception:
                pass

        # Kuyrukta bekleyen (henüz Excel kilitli olduğu için yazılamayan) kayıtları da ekle
        next_id = (records[-1]["id"] + 1) if records else 1
        for idx, rec in enumerate(self._pending):
            records.append({
                "id": next_id + idx,
                "date": rec.date_str,
                "time": rec.time_str,
                "counts": dict(rec.counts),
                "total_items": rec.total_items,
                "total_tl": rec.total_tl,
                "pending": True,
            })

        records.reverse()
        return records[:limit]


# Geriye dönük uyumluluk takma adları
CoinLogRecord = MoneyLogRecord
ExcelCoinLogger = ExcelMoneyLogger
