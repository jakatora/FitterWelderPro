import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'save_or_share_pdf.dart';

import 'cut_list_csv.dart' show cutListFileStem;
import 'pdf_export_service.dart';

typedef IsoMaterialRow = ({
  int item,
  String qty,
  String description,
  String dn,
  String spec
});

class IsoPdfExport {
  static Future<PdfDelivery> export({
    required Uint8List drawingPng,
    required String projectName,
    required List<String> cutListLines,
    required List<IsoMaterialRow> bom,
    List<List<String>> routeRuns = const [],
    List<String> marks = const [],
    bool english = false,
    String? incompleteNotice,
    Rect? sharePositionOrigin,
    bool Function()? canDeliver,
  }) async {
    final now = DateTime.now();
    final bytes = await buildPdf(
      drawingPng: drawingPng,
      projectName: projectName,
      cutListLines: cutListLines,
      bom: bom,
      routeRuns: routeRuns,
      marks: marks,
      english: english,
      incompleteNotice: incompleteNotice,
      generatedAt: now,
    );
    final stem =
        cutListFileStem(projectName.trim().isEmpty ? 'ISO' : projectName);
    return saveOrSharePdf(
      bytes,
      fileName: 'ISO_${stem}_${now.microsecondsSinceEpoch}.pdf',
      subject: projectName.isEmpty ? 'ISO' : 'ISO — $projectName',
      english: english,
      sharePositionOrigin: sharePositionOrigin,
      canDeliver: canDeliver,
    );
  }

  static Future<Uint8List> buildPdf({
    required Uint8List drawingPng,
    required String projectName,
    required List<String> cutListLines,
    required List<IsoMaterialRow> bom,
    List<List<String>> routeRuns = const [],
    List<String> marks = const [],
    bool english = false,
    String? incompleteNotice,
    DateTime? generatedAt,
  }) async {
    final title = english ? 'Isometric drawing' : 'Rysunek izometryczny';
    final doc = pw.Document(
      theme: await PdfExportService.loadTheme(),
      title: projectName.isEmpty ? title : '$title — $projectName',
      author: 'Fitter Welder Pro',
    );
    final picture = pw.MemoryImage(drawingPng);
    // Reserve room for the reading order on short spools. Avoid sending
    // just the final pipe and its elbow to a second sheet of paper.
    final shortRoute = routeRuns.length == 1 && routeRuns.single.length <= 5;
    // Larger sheet area keeps ISO / CUT chips readable when the fitter prints
    // the notebook page. Short spools still leave room for the reading order.
    final maxDrawingHeight = shortRoute ? 318.0 : 430.0;
    final date = generatedAt ?? DateTime.now();
    final stamp =
        date.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
    final secondary = PdfColor.fromHex('#424950');
    final rule = PdfColor.fromHex('#A6AFB5');
    final hasSpec = bom.any((r) => r.spec != '—');
    final heading = pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold);
    final small = pw.TextStyle(fontSize: 9, color: secondary);
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      maxPages: 20 +
          cutListLines.length +
          bom.length +
          routeRuns.fold<int>(0, (count, run) => count + run.length) +
          marks.length,
      header: incompleteNotice == null ? null : (ctx) => pw.Container(
        width: double.infinity,
        margin: const pw.EdgeInsets.only(bottom: 8),
        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: pw.BoxDecoration(
          color: PdfColor.fromHex('#FFF3E5'),
          border: pw.Border.all(color: PdfColor.fromHex('#A84C12')),
        ),
        child: pw.Text(incompleteNotice,
            style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#7F3208'))),
      ),
      footer: (ctx) => pw.Container(
        margin: const pw.EdgeInsets.only(top: 9),
        padding: const pw.EdgeInsets.only(top: 5),
        decoration: pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: rule, width: .5))),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('Fitter Welder Pro · $stamp', style: small),
            pw.Text(
                '${english ? "Page" : "Strona"} ${ctx.pageNumber} / ${ctx.pagesCount}',
                style: small),
          ],
        ),
      ),
      build: (ctx) => [
        pw.Text(title,
            style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        if (projectName.trim().isNotEmpty)
          pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(projectName,
                  style: const pw.TextStyle(fontSize: 12))),
        pw.SizedBox(height: 10),
        pw.Text(
          english
              ? 'ISO and CUT dimensions on the sketch are millimetres.'
              : 'Wymiary ISO i CUT na szkicu są w milimetrach.',
          style: small,
        ),
        pw.SizedBox(height: 6),
        pw.Container(
          width: double.infinity,
          height:
              (picture.height! / picture.width! * (PdfPageFormat.a4.width - 64))
                  .clamp(80.0, maxDrawingHeight)
                  .toDouble(),
          decoration:
              pw.BoxDecoration(border: pw.Border.all(color: rule, width: .8)),
          padding: const pw.EdgeInsets.all(4),
          child: pw.Image(picture, fit: pw.BoxFit.contain),
        ),
        if (cutListLines.isNotEmpty) ...[
          pw.NewPage(freeSpace: 48),
          pw.SizedBox(height: 12),
          pw.Text(english ? 'Cut list' : 'Lista cięć', style: heading),
          pw.Divider(color: rule, thickness: .5),
          for (final line in cutListLines)
            pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 2),
                child: pw.Text(line, style: const pw.TextStyle(fontSize: 10))),
        ],
        if (bom.isNotEmpty) ...[
          pw.NewPage(freeSpace: 70),
          pw.SizedBox(height: 12),
          pw.Text(english ? 'Bill of materials' : 'Zestawienie materiałowe',
              style: heading),
          pw.SizedBox(height: 5),
          pw.TableHelper.fromTextArray(
            headers: [
              english ? 'Item' : 'Poz.',
              english ? 'Description' : 'Opis',
              'DN',
              english ? 'Quantity' : 'Ilość',
              if (hasSpec) 'Spec.'
            ],
            data: [
              for (final row in bom)
                [
                  '${row.item}',
                  row.description,
                  row.dn,
                  row.qty,
                  if (hasSpec) row.spec
                ],
            ],
            headerStyle:
                pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
            cellStyle: const pw.TextStyle(fontSize: 10),
            cellAlignment: pw.Alignment.centerLeft,
            headerAlignment: pw.Alignment.centerLeft,
            cellAlignments: {3: pw.Alignment.centerRight},
            columnWidths: const {
              0: pw.FixedColumnWidth(32),
              1: pw.FlexColumnWidth(4),
              2: pw.FlexColumnWidth(1),
              3: pw.FlexColumnWidth(1)
            },
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            border: pw.TableBorder.all(color: rule, width: .4),
          ),
        ],
        if (marks.isNotEmpty) ...[
          pw.NewPage(freeSpace: 98),
          pw.SizedBox(height: 10),
          pw.Text(english ? 'Welds and drawing marks' : 'Spoiny i oznaczenia',
              style: heading),
          pw.SizedBox(height: 4),
          for (final line in marks)
            pw.Text(line, style: pw.TextStyle(fontSize: 10)),
        ],
        if (routeRuns.isNotEmpty) ...[
          pw.NewPage(freeSpace: 48),
          pw.SizedBox(height: 10),
          pw.Text(
              english
                  ? 'Reading order along the pipes'
                  : 'Kolejność czytania trasy',
              style: heading),
          pw.Divider(color: rule, thickness: .5),
          for (final run in routeRuns.where((run) => run.isNotEmpty)) ...[
            pw.NewPage(freeSpace: 32),
            pw.Text(run.first,
                style:
                    pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
            for (final line in run.skip(1))
              pw.Text(line, style: const pw.TextStyle(fontSize: 10)),
          ],
        ],
      ],
    ));
    return doc.save();
  }
}
