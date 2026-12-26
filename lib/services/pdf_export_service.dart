import '../utils/decimal_input_text.dart';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'save_or_share_pdf.dart';

import '../models/project.dart';
import '../models/scan_sheet.dart';
import '../models/segment.dart';
import '../services/bar_nesting.dart';
import '../services/cut_list_csv.dart' show cutListFileStem;
import '../services/cut_list_summary.dart';
import '../services/heat_traceability.dart' show HeatReportRow;

// ─── Kolory PDF ────────────────────────────────────────────────────────────
// The cut list is PRINTED — usually on a worn mono laser in the workshop —
// and pinned next to the saw. The old screen palette (#E8ECF0 text, dark
// card fills, orange accents) came out as invisible light grey on white paper
// and burned toner on solid blocks. Everything here is dark ink on bare
// paper: text in black / dark grey, structure in thin lines, no fills.
final PdfColor _kInk = PdfColors.black;
final PdfColor _kInkMuted = PdfColor.fromHex('#404040');
final PdfColor _kRule = PdfColor.fromHex('#555555');

const double _kHairline = 0.6;
const double _kRuleStrong = 1.2;

class PdfExportService {
  /// Generuje CUT LIST jako PDF i udostępnia przez share sheet.
  ///
  /// [sharePositionOrigin] anchors the share popover on iPad.
  static Future<PdfDelivery> exportCutList({
    required Project project,
    required List<Segment> segments,
    bool english = false,
    Rect? sharePositionOrigin,
    bool Function(BarPiece)? isCut,
    bool Function()? canDeliver,
    List<HeatReportRow> heatRows = const [],
  }) async {
    if (canDeliver?.call() == false) return const PdfDelivery(false);
    final now = DateTime.now();
    final bytes = await buildCutListPdf(
      project: project,
      segments: segments,
      english: english,
      generatedAt: now,
      isCut: isCut,
      heatRows: heatRows,
    );
    if (bytes.length < 100) throw StateError('Incomplete cut-list PDF');
    final prefix = isCut == null ? 'CutList' : 'CutList_Progress';
    final name = '${prefix}_${cutListFileStem(project.name ?? '')}_'
        '${now.millisecondsSinceEpoch}.pdf';
    return saveOrSharePdf(bytes,
        fileName: name,
        english: english,
        subject:
            '${english ? 'Cut list' : 'Lista cięć'} — ${project.name ?? ''}',
        sharePositionOrigin: sharePositionOrigin,
        canDeliver: canDeliver);
  }

  /// Builds the cut-list PDF (A4) and returns its bytes. No file, no share
  /// sheet — so it can be checked in tests.
  ///
  /// Text is set in the bundled Roboto (full Latin-2): the `pdf` package's
  /// default Helvetica is Latin-1 only, so ą/ć/ę/ł/ń/ś/ź/ż in project names
  /// and headings came out as empty boxes.
  ///
  /// [heatRows] (heat numbers per place, `heatReportRows`) are printed as a
  /// traceability table after the segment list when there are any.
  static Future<Uint8List> buildCutListPdf({
    required Project project,
    required List<Segment> segments,
    bool english = false,
    DateTime? generatedAt,
    List<HeatReportRow> heatRows = const [],
    bool Function(BarPiece)? isCut,
    @visibleForTesting pw.ThemeData? theme,
  }) async {
    final doc = pw.Document(theme: theme ?? await loadTheme());
    final t = _Tr(english);
    final stamp = _stamp(generatedAt ?? DateTime.now());

    // Grupowanie wg średnicy + ścianki i sumy — wspólna, testowalna funkcja
    // (ta sama co ekran i CSV).
    final summary = summarizeCutList(
      segments: segments,
      stockLengthMm: finiteOr(project.stockLengthMm, 6000),
      sawKerfMm: finiteOr(project.sawKerfMm, 1),
      joinGapMm: finiteOr(project.gapMm, 0),
    );

    // Resolve each mark once for both the counter and the bar rows. Equal
    // lengths need not be the same segment or the same part of a split.
    final done = Set<BarPiece>.identity();
    var total = 0;
    if (isCut != null) {
      for (final group in summary.groups) {
        for (final bar in group.plans) {
          for (final piece in bar.pieces) {
            total++;
            if (isCut(piece)) done.add(piece);
          }
        }
      }
    }

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      maxPages: 20 + segments.length + heatRows.length + summary.totalBars,
      margin: const pw.EdgeInsets.all(32),
      header: (ctx) => _buildHeader(project, ctx.pageNumber, ctx.pagesCount, t),
      footer: (_) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 6),
        child: pw.Text(
          'Fitter Welder Pro  ·  $stamp',
          style: pw.TextStyle(fontSize: 8, color: _kInkMuted),
        ),
      ),
      build: (ctx) => [
        _buildSummaryBlock(project, summary, t),
        if (done.isNotEmpty)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 6),
            child: pw.Text(
              '${t("X = ucięte", "X = cut")}  ${done.length} / $total'
              '    ·    ${t("Stan na", "As of")} $stamp',
              style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
            ),
          ),
        if (project.gapMm > 0)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 5),
            child: pw.Text(
              '${t("Szczelina projektu", "Project weld gap")} '
              '${decimalDisplayText(project.gapMm, stripTrailingZero: true)} mm',
              style: pw.TextStyle(fontSize: 9, color: _kInkMuted),
            ),
          ),
        if (summary.splitCuts.isNotEmpty) ...[
          pw.SizedBox(height: 10),
          for (final piece in summary.splitCuts)
            _buildWarning(project, piece, t),
        ],
        pw.SizedBox(height: 16),
        for (final group in summary.groups)
          ..._buildGroupBlock(group, project, t, done),
        pw.SizedBox(height: 8),
        ..._buildSegmentTable(segments, summary, t),
        if (heatRows.isNotEmpty) ...[
          pw.SizedBox(height: 14),
          ..._buildHeatTable(heatRows, t),
        ],
      ],
    ));

    return doc.save();
  }

  /// Embedded workshop fonts shared by cut lists and isometric drawings.
  static Future<pw.ThemeData> loadTheme() async {
    final regular =
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    // Roboto-Bold.ttf ships in assets/fonts/; the fallback keeps export
    // working if the asset is ever missing from a build.
    pw.Font bold = regular;
    try {
      bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    } catch (_) {
      // Asset not bundled — keep regular.
    }
    return pw.ThemeData.withFont(
      base: regular,
      bold: bold,
      italic: regular,
      boldItalic: bold,
      fontFallback: [
        pw.Font.ttf(await rootBundle.load('assets/fonts/WorkshopMath.ttf')),
        pw.Font.ttf(await rootBundle.load('assets/fonts/WorkshopSymbols.ttf')),
      ],
    );
  }

  static String _stamp(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} '
        '${two(d.hour)}:${two(d.minute)}';
  }

  // ── Nagłówek strony ──────────────────────────────────────────────────────
  static pw.Widget _buildHeader(Project p, int page, int pages, _Tr t) {
    // Line / ISO + revision / client / class on every page (schema v22): a
    // sheet that has come loose from the stack still says which job it is.
    final identity = p.identity.summary(english: t.english);
    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 12),
      padding: const pw.EdgeInsets.only(bottom: 6),
      decoration: pw.BoxDecoration(
        border: pw.Border(
          bottom: pw.BorderSide(color: _kInk, width: _kRuleStrong),
        ),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(t.english ? 'CUT LIST' : 'LISTA CIĘĆ',
                    style: pw.TextStyle(
                        fontSize: 16,
                        fontWeight: pw.FontWeight.bold,
                        color: _kInk)),
                // Project name identifies the sheet once it is pinned on the
                // wall — dark ink, same size as the section titles.
                pw.Text(p.name ?? '',
                    style: pw.TextStyle(
                        fontSize: 12,
                        fontWeight: pw.FontWeight.bold,
                        color: _kInk)),
                if (cutSheetCaption(p.printedSheet, english: t.english, edited: p.sheetEdited) case final caption?)
                  pw.Text(caption,
                      style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: _kInk)),
                if (p.scanOmissions case final skipped?)
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(vertical: 3),
                    child: pw.Text(
                      skipped.description(english: t.english, compact: true),
                      style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: _kInk),
                    ),
                  ),
                if (identity.isNotEmpty)
                  pw.Text(identity,
                      style: pw.TextStyle(fontSize: 9, color: _kInk)),
              ],
            ),
          ),
          pw.Text('$page / $pages',
              style: pw.TextStyle(fontSize: 9, color: _kInkMuted)),
        ],
      ),
    );
  }

  // ── Blok podsumowania ────────────────────────────────────────────────────
  static pw.Widget _buildSummaryBlock(
      Project p, CutListSummary summary, _Tr t) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _kInk, width: 0.8),
      ),
      child: pw.Row(
        children: [
          _summaryCell(t('Materiał', 'Material'), p.materialGroup),
          _summaryCell(t('Sztanga', 'Stock'),
              '${decimalDisplayText(p.stockLengthMm, stripTrailingZero: true)} mm'),
          _summaryCell(
              t('Rzaz', 'Kerf'), '${decimalDisplayText(p.sawKerfMm)} mm'),
          _summaryCell(t('Segmenty', 'Segments'), '${summary.segmentCount}'),
          _summaryCell(t('Sztangi', 'Bars'), '${summary.totalBars}'),
          _summaryCell(t('Rura netto', 'Net pipe'),
              t.netMetres(summary.totalNetMm)),
          _summaryCell(
              t('Pozostało', 'Offcuts'), '${summary.wastePct.toStringAsFixed(1)}%'),
        ],
      ),
    );
  }

  static pw.Widget _summaryCell(String label, String value) => pw.Expanded(
        child: pw.Column(children: [
          pw.Text(value,
              style: pw.TextStyle(
                  fontSize: 12, fontWeight: pw.FontWeight.bold, color: _kInk)),
          pw.Text(label, style: pw.TextStyle(fontSize: 8, color: _kInkMuted)),
        ]),
      );

  // ── Ostrzeżenia: cięcie dłuższe niż sztanga ──────────────────────────────
  static pw.Widget _buildWarning(Project p, BarPiece piece, _Tr t) {
    // Thick left rule + thin frame: stands out on a mono print without a
    // filled (toner) background.
    return pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: pw.BoxDecoration(
        border: pw.Border(
          left: pw.BorderSide(color: _kInk, width: 3),
          top: pw.BorderSide(color: _kInk, width: 0.8),
          right: pw.BorderSide(color: _kInk, width: 0.8),
          bottom: pw.BorderSide(color: _kInk, width: 0.8),
        ),
      ),
      child: pw.Text(
        '${t('UWAGA', 'WARNING')}: ${oversizeCutWarning(
          piece,
          stockLengthMm: p.stockLengthMm,
          english: t.english,
        )}',
        style: pw.TextStyle(fontSize: 10, color: _kInk),
      ),
    );
  }

  // ── Blok grupy rur ────────────────────────────────────────────────────────
  // Tables must be direct MultiPage children to continue on the next page.
  static List<pw.Widget> _buildGroupBlock(
      CutListGroup g, Project project, _Tr t, Set<BarPiece> done) {
    final netMm = g.netPipeMm;
    final offcuts = formatCutMm(g.offcutMm);
    final kerf = formatCutMm(g.sawLossMm(project.stockLengthMm));
    final pieceCount = g.plans.fold<int>(0, (n, bar) => n + bar.pieces.length);
    final barCount = g.plans.length;
    final title = 'Ø${decimalDisplayText(g.diameterMm)} × '
        '${decimalDisplayText(g.wallMm)} mm  ·  '
        '${t.pieces(pieceCount)}  ·  ${t.bars(barCount)}';

    return [
      pw.Container(
        width: double.infinity,
        padding: const pw.EdgeInsets.only(bottom: 3),
        decoration: pw.BoxDecoration(
          border: pw.Border(
            bottom: pw.BorderSide(color: _kInk, width: _kRuleStrong),
          ),
        ),
        child: pw.Text(title,
            style: pw.TextStyle(
                fontSize: 11, fontWeight: pw.FontWeight.bold, color: _kInk)),
      ),
      pw.SizedBox(height: 4),
      pw.Table(
        border: pw.TableBorder(
          horizontalInside: pw.BorderSide(color: _kRule, width: _kHairline),
          bottom: pw.BorderSide(color: _kRule, width: _kHairline),
        ),
        columnWidths: const {
          0: pw.FixedColumnWidth(44),
          1: pw.FlexColumnWidth(),
          2: pw.FixedColumnWidth(40),
          3: pw.FixedColumnWidth(84),
        },
        children: [
          pw.TableRow(
            repeat: true,
            decoration: pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: _kInk, width: 0.8),
              ),
            ),
            children: [
              _head(t('Sztanga', 'Bar')),
              _head(t('Części (segment: mm)', 'Pieces (segment: mm)')),
              _head(t('Cięcia', 'Cuts')),
              _head(t('Zostaje', 'Remaining')),
            ],
          ),
          for (var i = 0; i < g.plans.length; i++)
            ..._barRows(i, g.plans[i], project, done),
        ],
      ),
      pw.SizedBox(height: 4),
      pw.Text(
        t(
          'Netto: ${t.netMetres(netMm)}  ·  '
              'Pozostało: $offcuts mm  ·  Rzaz łącznie: $kerf mm',
          'Net: ${t.netMetres(netMm)}  ·  '
              'Offcuts: $offcuts mm  ·  Saw loss: $kerf mm',
        ),
        style: pw.TextStyle(fontSize: 9, color: _kInkMuted),
      ),
      pw.SizedBox(height: 14),
    ];
  }

  static Iterable<pw.TableRow> _barRows(
      int index, BarPlan bar, Project project, Set<BarPiece> done) sync* {
    // A single table row cannot span two sheets. Keep short cuts from one
    // stock bar together in bounded batches and show its totals only once.
    const batchSize = 16;
    for (var start = 0; start < bar.pieces.length; start += batchSize) {
      final pieces = bar.pieces.skip(start).take(batchSize).toList();
      yield _barRow(index, bar, project, pieces, done, first: start == 0);
    }
  }

  static pw.TableRow _barRow(
      int index, BarPlan bar, Project project, List<BarPiece> pieces,
      Set<BarPiece> done, {required bool first}) {
    final wastePct = project.stockLengthMm > 0
        ? (bar.remainingMm / project.stockLengthMm * 100)
        : 0.0;
    return pw.TableRow(
      verticalAlignment: pw.TableCellVerticalAlignment.middle,
      children: [
        _cell('${index + 1}', size: 11, bold: true),
        // Pieces are the numbers the saw operator reads: largest type on the
        // page, each prefixed with its segment tag (S03, S03 (1/2)) and an
        // box left empty for the saw operator until the piece is cut.
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          child: pw.Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              for (var i = 0; i < pieces.length; i++)
                pw.Row(
                  mainAxisSize: pw.MainAxisSize.min,
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    if (i > 0) ...[
                      pw.Text('+',
                          style: pw.TextStyle(fontSize: 11, color: _kInk)),
                      pw.SizedBox(width: 6),
                    ],
                    _tickBox(done.contains(pieces[i])),
                    pw.SizedBox(width: 4),
                    pw.Text(formatBarPiece(pieces[i]),
                        style: pw.TextStyle(fontSize: 11, color: _kInk)),
                  ],
                ),
            ],
          ),
        ),
        _cell(first ? '${bar.cutsCount}' : ''),
        _cell(first
            ? '${formatCutMm(bar.remainingMm)} mm '
                '(${wastePct.toStringAsFixed(0)}%)'
            : ''),
      ],
    );
  }

  /// Keep unchecked boxes empty for marking on the workshop printout.
  static pw.Widget _tickBox(bool cut) => pw.Container(
        alignment: pw.Alignment.center,
        child: cut
            ? pw.Text('X', style: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold))
            : null,
        width: 9,
        height: 9,
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: _kInk, width: 0.8),
        ),
      );

  // ── Numery wytopów ───────────────────────────────────────────────────────
  static List<pw.Widget> _buildHeatTable(List<HeatReportRow> rows, _Tr t) {
    return [
      pw.Text(
          t('NUMERY WYTOPÓW (IDENTYFIKOWALNOŚĆ)',
              'HEAT NUMBERS (TRACEABILITY)'),
          style: pw.TextStyle(
              fontSize: 11, fontWeight: pw.FontWeight.bold, color: _kInk)),
      pw.SizedBox(height: 6),
      pw.Table(
        border: pw.TableBorder.all(color: _kRule, width: _kHairline),
        columnWidths: const {
          0: pw.FixedColumnWidth(80),
          1: pw.FlexColumnWidth(2),
          2: pw.FlexColumnWidth(2),
        },
        children: [
          pw.TableRow(
            repeat: true,
            decoration: pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: _kInk, width: 0.8),
              ),
            ),
            children: [
              _head('Segment'),
              _head(t('Element', 'Item')),
              _head(t('Wytop', 'Heat')),
            ],
          ),
          for (final r in rows)
            pw.TableRow(children: [
              _cell(r.segments, bold: true),
              _cell(r.place),
              _cell(r.heats, size: 10, bold: true),
            ]),
        ],
      ),
    ];
  }

  // ── Tabela segmentów ─────────────────────────────────────────────────────
  static List<pw.Widget> _buildSegmentTable(
      List<Segment> segments, CutListSummary summary, _Tr t) {
    if (segments.isEmpty) return [];
    // Segment → bar numbers, looked up per diameter/wall group (bar numbers
    // restart in every group).
    final barsFor = <String, String>{};
    for (final g in summary.groups) {
      g.barsByLabel.forEach((label, bars) {
        barsFor['${cutGroupKey(g.diameterMm, g.wallMm)}|$label'] =
            bars.join(', ');
      });
    }
    // A piece mark (`S03 SP02-03`) needs room; plain `S03` keeps the old
    // narrow column so an unlabelled list prints exactly as before.
    final labelled = segments.any((s) => s.label != null);
    return [
      pw.Text(t('LISTA SEGMENTÓW', 'SEGMENT LIST'),
          style: pw.TextStyle(
              fontSize: 11, fontWeight: pw.FontWeight.bold, color: _kInk)),
      pw.SizedBox(height: 6),
      pw.Table(
        border: pw.TableBorder.all(color: _kRule, width: _kHairline),
        columnWidths: {
          0: pw.FixedColumnWidth(labelled ? 96 : 48),
          1: pw.FixedColumnWidth(58),
          2: pw.FlexColumnWidth(2),
          3: pw.FixedColumnWidth(54),
          4: pw.FixedColumnWidth(54),
          5: pw.FixedColumnWidth(48),
        },
        children: [
          pw.TableRow(
            repeat: true,
            decoration: pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: _kInk, width: 0.8),
              ),
            ),
            children: [
              _head('Segment'),
              _head('Ø×t'),
              _head('ISO'),
              _head('ISO mm'),
              _head('CUT mm'),
              _head(t('Sztanga', 'Bar')),
            ],
          ),
          ...segments.map((s) {
            final label = segmentLabel(s);
            return pw.TableRow(
              children: [
                _cell(label, bold: true),
                _cell('${decimalDisplayText(s.diameterMm)}×'
                    '${decimalDisplayText(s.wallThicknessMm)}'),
                _cell(s.isoExpr),
                _cell(formatCutMm(s.isoMm)),
                _cell(formatCutMm(s.cutMm), size: 10, bold: true),
                _cell(barsFor[
                        '${cutGroupKey(s.diameterMm, s.wallThicknessMm)}|$label'] ??
                    '—'),
              ],
            );
          }),
        ],
      ),
    ];
  }

  static pw.Widget _head(String text) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        child: pw.Text(text,
            style: pw.TextStyle(
                fontSize: 8, fontWeight: pw.FontWeight.bold, color: _kInk)),
      );

  static pw.Widget _cell(String text, {double size = 9, bool bold = false}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        child: pw.Text(text,
            style: pw.TextStyle(
              fontSize: size,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: _kInk,
            )),
      );
}

/// PL/EN picker for the PDF (no BuildContext here) plus the PL plural forms
/// used in group titles.
class _Tr {
  final bool english;
  const _Tr(this.english);

  String call(String pl, String en) => english ? en : pl;

  // Keep the 0.1 mm resolution of the cut list in both totals.
  String netMetres(double mm) {
    final text = formatNetMetres(mm);
    return '${english ? text : text.replaceAll('.', ',')} m';
  }

  String pieces(int n) => english
      ? (n == 1 ? '1 piece' : '$n pieces')
      : '$n ${_pl(n, 'część', 'części', 'części')}';

  String bars(int n) => english
      ? (n == 1 ? '1 bar' : '$n bars')
      : '$n ${_pl(n, 'sztanga', 'sztangi', 'sztang')}';

  static String _pl(int n, String one, String few, String many) {
    if (n == 1) return one;
    final mod10 = n % 10;
    final mod100 = n % 100;
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) return few;
    return many;
  }
}
