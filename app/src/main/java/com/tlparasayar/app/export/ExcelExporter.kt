package com.tlparasayar.app.export

import android.content.Context
import com.tlparasayar.app.domain.model.CountBatchEntry
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.roundToLong

/**
 * Generates a native .xlsx (Office Open XML) Excel workbook from counted banknote batches
 * without external heavyweight libraries.
 */
class ExcelExporter(private val context: Context) {

    fun export(entries: List<CountBatchEntry>): File {
        val exportDir = File(context.cacheDir, "exports").apply { mkdirs() }
        val fileStamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.getDefault()).format(Date())
        val outFile = File(exportDir, "TL_Para_Sayim_$fileStamp.xlsx")

        val sheetXml = buildSheetXml(entries)

        ZipOutputStream(FileOutputStream(outFile)).use { zip ->
            writeZipEntry(zip, "[Content_Types].xml", CONTENT_TYPES_XML)
            writeZipEntry(zip, "_rels/.rels", RELS_XML)
            writeZipEntry(zip, "xl/workbook.xml", WORKBOOK_XML)
            writeZipEntry(zip, "xl/_rels/workbook.xml.rels", WORKBOOK_RELS_XML)
            writeZipEntry(zip, "xl/styles.xml", STYLES_XML)
            writeZipEntry(zip, "xl/worksheets/sheet1.xml", sheetXml)
        }

        return outFile
    }

    private fun writeZipEntry(zip: ZipOutputStream, name: String, content: String) {
        zip.putNextEntry(ZipEntry(name))
        zip.write(content.toByteArray(Charsets.UTF_8))
        zip.closeEntry()
    }

    private fun buildSheetXml(entries: List<CountBatchEntry>): String {
        val timeFmt = SimpleDateFormat("dd.MM.yyyy HH:mm:ss", Locale("tr", "TR"))
        val sb = StringBuilder(4096)

        sb.append(
            """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <cols>
    <col min="1" max="1" width="8" customWidth="1"/>
    <col min="2" max="2" width="21" customWidth="1"/>
    <col min="3" max="3" width="18" customWidth="1"/>
    <col min="4" max="15" width="13" customWidth="1"/>
    <col min="16" max="17" width="18" customWidth="1"/>
  </cols>
  <sheetData>
"""
        )

        // Header row (Row 1)
        val headers = listOf(
            "Sıra",
            "Tarih / Saat",
            "Kayıt Türü",
            "5 Kr",
            "10 Kr",
            "25 Kr",
            "50 Kr",
            "1 TL",
            "5 TL (Madeni)",
            "5 TL (Kağıt)",
            "10 TL",
            "20 TL",
            "50 TL",
            "100 TL",
            "200 TL",
            "Küme Toplamı (TL)",
            "Kasa Toplamı (TL)"
        )
        appendRow(sb, rowIndex = 1, styleId = 1, values = headers.map { CellVal.Text(it) })

        var total005 = 0
        var total010 = 0
        var total025 = 0
        var total050 = 0
        var total1 = 0
        var total5Coin = 0
        var total5Note = 0
        var total10 = 0
        var total20 = 0
        var total50 = 0
        var total100 = 0
        var total200 = 0
        var grandTotal = 0.0

        entries.forEachIndexed { idx, entry ->
            val rowNum = idx + 2
            val coins = entry.coinCounts
            val notes = if (entry.banknoteCounts.isNotEmpty() || coins.isNotEmpty()) {
                entry.banknoteCounts
            } else {
                entry.countsByAmount
            }

            val c005 = coins[0.05] ?: 0
            val c010 = coins[0.10] ?: 0
            val c025 = coins[0.25] ?: 0
            val c050 = coins[0.50] ?: 0
            val c1 = coins[1.0] ?: 0
            val c5Coin = coins[5.0] ?: 0
            val c5Note = notes[5.0] ?: 0
            val c10 = notes[10.0] ?: 0
            val c20 = notes[20.0] ?: 0
            val c50 = notes[50.0] ?: 0
            val c100 = notes[100.0] ?: 0
            val c200 = notes[200.0] ?: 0

            total005 += c005
            total010 += c010
            total025 += c025
            total050 += c050
            total1 += c1
            total5Coin += c5Coin
            total5Note += c5Note
            total10 += c10
            total20 += c20
            total50 += c50
            total100 += c100
            total200 += c200
            grandTotal += entry.batchTotal

            val modeLabel = if (entry.isAutoCaptured) "Otomatik (3.5 sn)" else "Manuel"
            val rowCells = listOf(
                CellVal.Number(entry.index.toDouble()),
                CellVal.Text(timeFmt.format(Date(entry.timestampMillis))),
                CellVal.Text(modeLabel),
                CellVal.Number(c005.toDouble()),
                CellVal.Number(c010.toDouble()),
                CellVal.Number(c025.toDouble()),
                CellVal.Number(c050.toDouble()),
                CellVal.Number(c1.toDouble()),
                CellVal.Number(c5Coin.toDouble()),
                CellVal.Number(c5Note.toDouble()),
                CellVal.Number(c10.toDouble()),
                CellVal.Number(c20.toDouble()),
                CellVal.Number(c50.toDouble()),
                CellVal.Number(c100.toDouble()),
                CellVal.Number(c200.toDouble()),
                CellVal.Number(entry.batchTotal),
                CellVal.Number(entry.cumulativeTotal)
            )
            appendRow(sb, rowIndex = rowNum, styleId = 0, values = rowCells)
        }

        // Grand Total row
        val summaryRowNum = entries.size + 2
        val summaryCells = listOf(
            CellVal.Text(""),
            CellVal.Text("GENEL TOPLAM"),
            CellVal.Text("${entries.size} Küme"),
            CellVal.Number(total005.toDouble()),
            CellVal.Number(total010.toDouble()),
            CellVal.Number(total025.toDouble()),
            CellVal.Number(total050.toDouble()),
            CellVal.Number(total1.toDouble()),
            CellVal.Number(total5Coin.toDouble()),
            CellVal.Number(total5Note.toDouble()),
            CellVal.Number(total10.toDouble()),
            CellVal.Number(total20.toDouble()),
            CellVal.Number(total50.toDouble()),
            CellVal.Number(total100.toDouble()),
            CellVal.Number(total200.toDouble()),
            CellVal.Number(grandTotal),
            CellVal.Number(entries.lastOrNull()?.cumulativeTotal ?: grandTotal)
        )
        appendRow(sb, rowIndex = summaryRowNum, styleId = 1, values = summaryCells)

        sb.append("  </sheetData>\n</worksheet>\n")
        return sb.toString()
    }

    private sealed interface CellVal {
        data class Text(val value: String) : CellVal
        data class Number(val value: Double) : CellVal
    }

    private fun appendRow(
        sb: StringBuilder,
        rowIndex: Int,
        styleId: Int,
        values: List<CellVal>
    ) {
        sb.append("    <row r=\"").append(rowIndex).append("\">\n")
        values.forEachIndexed { colIdx, cellVal ->
            val colRef = ('A' + colIdx)
            val cellRef = "$colRef$rowIndex"
            when (cellVal) {
                is CellVal.Text -> {
                    sb.append("      <c r=\"").append(cellRef)
                        .append("\" s=\"").append(styleId)
                        .append("\" t=\"inlineStr\"><is><t>")
                        .append(escapeXml(cellVal.value))
                        .append("</t></is></c>\n")
                }
                is CellVal.Number -> {
                    val rounded = (cellVal.value * 100.0).roundToLong() / 100.0
                    val numStr = if (rounded % 1.0 == 0.0) {
                        rounded.roundToLong().toString()
                    } else {
                        String.format(Locale.US, "%.2f", rounded)
                    }
                    sb.append("      <c r=\"").append(cellRef)
                        .append("\" s=\"").append(styleId)
                        .append("\"><v>").append(numStr).append("</v></c>\n")
                }
            }
        }
        sb.append("    </row>\n")
    }

    private fun escapeXml(input: String): String {
        return input
            .replace("&", "&amp;")
            .replace("<", "&lt;")
            .replace(">", "&gt;")
            .replace("\"", "&quot;")
            .replace("'", "&apos;")
    }

    companion object {
        private const val CONTENT_TYPES_XML = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
</Types>"""

        private const val RELS_XML = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>"""

        private const val WORKBOOK_XML = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="Sayım Detayı" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>"""

        private const val WORKBOOK_RELS_XML = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>"""

        private const val STYLES_XML = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <fills count="3">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFD9F2E6"/></patternFill></fill>
  </fills>
  <borders count="1">
    <border><left/><right/><top/><bottom/><diagonal/></border>
  </borders>
  <cellStyleXfs count="1">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
  </cellStyleXfs>
  <cellXfs count="2">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>
  </cellXfs>
</styleSheet>"""
    }
}
