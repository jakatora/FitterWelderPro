/// PDF owijkowy 1:1: 1 mm = 72/25,4 pt, bez skalowania.
///
/// Gdy obwód nie mieści się na jednej kartce, generator tnie owijkę na
/// ponumerowane arkusze A4/A3 z zakładką klejenia i krzyżykami pasowania.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'wrap_around_template_math.dart';

const double kPdfMm = PdfPageFormat.mm;

enum WrapPaper {
  a4,
  a3,
}

class WrapPaperSpec {
  final WrapPaper paper;
  final String label;
  final PdfPageFormat pageFormat;
  final double plotWidthMm;
  final double plotHeightMm;

  const WrapPaperSpec({
    required this.paper,
    required this.label,
    required this.pageFormat,
    required this.plotWidthMm,
    required this.plotHeightMm,
  });

  static final a4 = WrapPaperSpec(
    paper: WrapPaper.a4,
    label: 'A4',
    pageFormat: PdfPageFormat.a4.landscape,
    // A4 poziomo 297×210, margines 8 mm, nagłówek i stopka z linijką 100 mm.
    plotWidthMm: 260,
    plotHeightMm: 140,
  );

  static final a3 = WrapPaperSpec(
    paper: WrapPaper.a3,
    label: 'A3',
    pageFormat: PdfPageFormat.a3.landscape,
    plotWidthMm: 380,
    plotHeightMm: 220,
  );

  static WrapPaperSpec of(WrapPaper paper) =>
      paper == WrapPaper.a3 ? a3 : a4;
}

class WrapPdfTile {
  final int index;
  final int column;
  final int row;
  final double startX;
  final double endX;
  final double startY;
  final double endY;

  const WrapPdfTile({
    required this.index,
    required this.column,
    required this.row,
    required this.startX,
    required this.endX,
    required this.startY,
    required this.endY,
  });
}

class WrapPdfLayout {
  static const overlapMm = 8.0;
  static const headroomMm = 12.0;
  static const maxTiles = 80;

  final WrapPaperSpec paper;
  final double stripLengthMm;
  final double stripHeightMm;
  final int columns;
  final int rows;
  final List<WrapPdfTile> tiles;

  WrapPdfLayout._({
    required this.paper,
    required this.stripLengthMm,
    required this.stripHeightMm,
    required this.columns,
    required this.rows,
    required this.tiles,
  });

  factory WrapPdfLayout.fromTemplate(
    WrapTemplate template, {
    WrapPaper paper = WrapPaper.a4,
  }) {
    final spec = WrapPaperSpec.of(paper);
    final stripH = math.max(1.0, template.maxYMm) + headroomMm;
    return WrapPdfLayout.area(
      stripLengthMm: template.circumferenceMm,
      stripHeightMm: stripH,
      paper: spec,
    );
  }

  factory WrapPdfLayout.area({
    required double stripLengthMm,
    required double stripHeightMm,
    required WrapPaperSpec paper,
  }) {
    final columns = _count(stripLengthMm, paper.plotWidthMm);
    final rows = _count(stripHeightMm, paper.plotHeightMm);
    if (columns * rows > maxTiles) {
      throw ArgumentError(
          'Template needs ${columns * rows} tiles; limit is $maxTiles');
    }
    final tiles = <WrapPdfTile>[];
    var index = 0;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < columns; c++) {
        tiles.add(WrapPdfTile(
          index: index++,
          column: c,
          row: r,
          startX: c * (paper.plotWidthMm - overlapMm),
          endX: math.min(
              c * (paper.plotWidthMm - overlapMm) + paper.plotWidthMm,
              stripLengthMm),
          startY: r * (paper.plotHeightMm - overlapMm),
          endY: math.min(
              r * (paper.plotHeightMm - overlapMm) + paper.plotHeightMm,
              stripHeightMm),
        ));
      }
    }
    return WrapPdfLayout._(
      paper: paper,
      stripLengthMm: stripLengthMm,
      stripHeightMm: stripHeightMm,
      columns: columns,
      rows: rows,
      tiles: List.unmodifiable(tiles),
    );
  }

  static int _count(double length, double tile) {
    if (!length.isFinite || !tile.isFinite || tile <= overlapMm) return 1;
    return math.max(1, ((length - overlapMm) / (tile - overlapMm)).ceil());
  }

  static int sheetCount(WrapTemplate template, {WrapPaper paper = WrapPaper.a4}) {
    try {
      return WrapPdfLayout.fromTemplate(template, paper: paper).tiles.length;
    } on ArgumentError {
      return maxTiles + 1;
    }
  }

  /// Strony PDF: okładka z tabelą + kafle 1:1.
  static int pageCount(WrapTemplate template, {WrapPaper paper = WrapPaper.a4}) =>
      1 + sheetCount(template, paper: paper);
}

int countPdfPages(Uint8List bytes) {
  final text = String.fromCharCodes(bytes);
  return RegExp(r'/Type\s*/Page[^s]').allMatches(text).length;
}

Future<Uint8List> buildWrapAroundPdf(
  WrapTemplate template, {
  required pw.Font font,
  required pw.Font bold,
  required bool en,
  required DateTime generatedAt,
  WrapPaper paper = WrapPaper.a4,
  int? dn,
}) async {
  if (!template.isValid) {
    throw ArgumentError('Cannot print an invalid wrap template');
  }
  final layout = WrapPdfLayout.fromTemplate(template, paper: paper);
  final doc = pw.Document(theme: pw.ThemeData.withFont(base: font, bold: bold));
  final ink = PdfColor.fromHex('#17252A');
  final accent = PdfColor.fromHex('#C2410C');
  final grid = PdfColor.fromHex('#C7CDD0');
  String tr(String pl, String e) => en ? e : pl;
  String dim(double v, {int d = 1}) {
    final s = v.toStringAsFixed(d);
    return en ? s : s.replaceAll('.', ',');
  }

  String two(int v) => v.toString().padLeft(2, '0');
  final stamp = '${generatedAt.year}-${two(generatedAt.month)}-'
      '${two(generatedAt.day)} ${two(generatedAt.hour)}:${two(generatedAt.minute)}';

  pw.Widget text(String s, {double size = 9, PdfColor? color, bool b = false}) =>
      pw.Text(s,
          style: pw.TextStyle(
            fontSize: size,
            color: color ?? ink,
            fontWeight: b ? pw.FontWeight.bold : pw.FontWeight.normal,
          ));

  final title = switch (template.input.mode) {
    WrapMode.miter =>
      tr('Owijka 1:1 — cięcie skośne', '1:1 wrap — miter cut'),
    WrapMode.saddle =>
      tr('Owijka 1:1 — siodło rura w rurę', '1:1 wrap — branch saddle'),
    WrapMode.segmentedBend =>
      tr('Owijka 1:1 — kolano segmentowe', '1:1 wrap — segmented bend'),
  };

  final meta = _metaLines(template, tr, dim, dn);

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(12 * kPdfMm),
    build: (_) => [
      text('FITTER WELDER PRO', size: 11, color: accent, b: true),
      text(title, size: 18, b: true),
      text(stamp, size: 8),
      pw.SizedBox(height: 8),
      for (final line in meta) text(line, size: 10),
      pw.SizedBox(height: 8),
      text(
        tr('Sprawdź miarką przed cięciem — drukuj 100% (bez skalowania)',
            'Check with a ruler before cutting — print 100% (no scaling)'),
        size: 11,
        color: accent,
        b: true,
      ),
      pw.SizedBox(height: 6),
      _calibrationSquare(tr, text),
      pw.SizedBox(height: 10),
      text(tr('Tabela rzędnych do trasowania ręcznego',
          'Ordinate table for marking without a printer'),
          size: 12, color: accent, b: true),
      pw.SizedBox(height: 4),
      pw.Table(
        border: pw.TableBorder.all(color: grid, width: 0.4),
        children: [
          pw.TableRow(
            decoration: pw.BoxDecoration(color: PdfColor.fromHex('#F3EDE9')),
            children: [
              _cell(tr('Kąt', 'Angle'), text, head: true),
              _cell(tr('Oznaczenie', 'Mark'), text, head: true),
              _cell(tr('x obwód (mm)', 'x arc (mm)'), text, head: true),
              _cell(tr('y (mm)', 'y (mm)'), text, head: true),
            ],
          ),
          for (final s in template.stations)
            pw.TableRow(children: [
              _cell('${dim(s.phiDeg, d: 1)}°', text),
              _cell(s.mark, text),
              _cell(dim(s.xMm, d: 2), text),
              _cell(dim(s.yMm, d: 2), text),
            ]),
        ],
      ),
      pw.SizedBox(height: 10),
      text(tr('Druk i sklejanie', 'Print and assemble'),
          size: 12, color: accent, b: true),
      pw.SizedBox(height: 3),
      text(tr(
          'Kafle 1:1: ${layout.tiles.length} ark. ${layout.paper.label} '
              '(${layout.columns} × ${layout.rows}). Zakładka ${dim(WrapPdfLayout.overlapMm, d: 0)} mm.',
          '1:1 tiles: ${layout.tiles.length} ${layout.paper.label} sheets '
              '(${layout.columns} × ${layout.rows}). Overlap ${dim(WrapPdfLayout.overlapMm, d: 0)} mm.')),
      text(tr(
          '1. Drukuj strony 2+ w rozmiarze rzeczywistym (100%), bez dopasowania do strony.',
          '1. Print pages 2+ at actual size (100%), fit-to-page off.')),
      text(tr(
          '2. Zmierz kwadrat 50 × 50 mm i odcinek 100 mm. Jeśli nie wychodzi, drukarka skaluje.',
          '2. Measure the 50 × 50 mm square and the 100 mm bar. If they are off, the printer is scaling.')),
      text(tr(
          '3. Sklej arkusze po krzyżykach pasowania i zakładce, nie po brzegu papieru.',
          '3. Join sheets on the registration marks and overlap, not on the paper edge.')),
      text(tr(
          '4. Owiń pasek wokół rury: 0° GÓRA, 90° BOK, 180° DÓŁ, 270° BOK. X mierz po obwodzie.',
          '4. Wrap the strip: 0° TOP, 90° SIDE, 180° BOTTOM, 270° SIDE. Measure X along the circumference.')),
      text(tr(
          '5. Linia bazowa Y = 0 jest prostopadła do osi rury. Gruba linia to cięcie.',
          '5. Baseline Y = 0 is square to the pipe axis. The heavy line is the cut.')),
      pw.SizedBox(height: 8),
      text(
        tr(
            'Geometria powierzchni bez ukosowania, szczeliny i rzazu. Sprawdź dopasowanie na materiale przed cięciem.',
            'Surface geometry without bevel, gap or kerf. Check the fit on the material before cutting.'),
        size: 8,
      ),
    ],
  ));

  final landscape = layout.paper.pageFormat.landscape;
  for (final tile in layout.tiles) {
    doc.addPage(pw.Page(
      pageFormat: landscape,
      margin: const pw.EdgeInsets.all(8 * kPdfMm),
      build: (_) => pw.Stack(children: [
        pw.Positioned(
          left: 0,
          top: 0,
          right: 0,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              text(
                'FITTER WELDER PRO | ${tr('Arkusz', 'Sheet')} ${tile.index + 1}/${layout.tiles.length}'
                ' | ${layout.paper.label} | 1:1 / 100%',
                size: 11,
                color: accent,
                b: true,
              ),
              text(
                'X ${dim(tile.startX)}–${dim(tile.endX)} mm  |  '
                'Y ${dim(tile.startY)}–${dim(tile.endY)} mm  |  '
                '${tr('zakładka', 'overlap')} ${dim(WrapPdfLayout.overlapMm, d: 0)} mm',
                size: 8,
              ),
              text(meta.take(2).join('  ·  '), size: 8),
            ],
          ),
        ),
        pw.Positioned(
          left: 0,
          top: 18 * kPdfMm,
          child: pw.SizedBox(
            width: layout.paper.plotWidthMm * kPdfMm,
            height: layout.paper.plotHeightMm * kPdfMm,
            child: pw.CustomPaint(
              size: PdfPoint(
                layout.paper.plotWidthMm * kPdfMm,
                layout.paper.plotHeightMm * kPdfMm,
              ),
              painter: (canvas, size) =>
                  _drawTile(canvas, template, layout, tile, ink, accent, grid),
            ),
          ),
        ),
        pw.Positioned(
          left: 0,
          top: (18 + layout.paper.plotHeightMm + 4) * kPdfMm,
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.SizedBox(
                width: 100 * kPdfMm,
                height: 10 * kPdfMm,
                child: pw.CustomPaint(
                  size: PdfPoint(100 * kPdfMm, 8 * kPdfMm),
                  painter: (canvas, size) => _ruler100(canvas, ink),
                ),
              ),
              pw.SizedBox(width: 4 * kPdfMm),
              text('100 mm', size: 8),
              pw.SizedBox(width: 8 * kPdfMm),
              text(
                tr('Sprawdź miarką przed cięciem — drukuj 100% (bez skalowania)',
                    'Check with a ruler before cutting — print 100% (no scaling)'),
                size: 8,
                color: accent,
                b: true,
              ),
            ],
          ),
        ),
      ]),
    ));
  }

  return doc.save();
}

pw.Widget _cell(String s, pw.Widget Function(String, {double size, PdfColor? color, bool b}) text,
    {bool head = false}) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 2, horizontal: 4),
    child: text(s, size: 8, b: head),
  );
}

pw.Widget _calibrationSquare(
  String Function(String, String) tr,
  pw.Widget Function(String, {double size, PdfColor? color, bool b}) text,
) {
  return pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.center,
    children: [
      pw.SizedBox(
        width: 50 * kPdfMm,
        height: 50 * kPdfMm,
        child: pw.CustomPaint(
          size: PdfPoint(50 * kPdfMm, 50 * kPdfMm),
          painter: (canvas, size) => _square50(
            canvas,
            PdfColor.fromHex('#17252A'),
            PdfColor.fromHex('#C2410C'),
          ),
        ),
      ),
      pw.SizedBox(width: 8),
      pw.Expanded(
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            text(tr('Kwadrat kalibracyjny 50 × 50 mm', 'Calibration square 50 × 50 mm'),
                size: 11, b: true),
            text(tr(
                'Sprawdź miarką przed cięciem — drukuj 100% (bez skalowania)',
                'Check with a ruler before cutting — print 100% (no scaling)')),
            pw.SizedBox(height: 6),
            pw.SizedBox(
              width: 100 * kPdfMm,
              height: 8 * kPdfMm,
              child: pw.CustomPaint(
                size: PdfPoint(100 * kPdfMm, 8 * kPdfMm),
                painter: (canvas, size) =>
                    _ruler100(canvas, PdfColor.fromHex('#17252A')),
              ),
            ),
            text('100 mm', size: 8),
          ],
        ),
      ),
    ],
  );
}

List<String> _metaLines(
  WrapTemplate t,
  String Function(String, String) tr,
  String Function(double, {int d}) dim,
  int? dn,
) {
  final i = t.input;
  final dnText = dn == null ? '' : 'DN$dn · ';
  final lines = <String>[
    '$dnText OD ${dim(t.wrapOdMm, d: 2)} mm'
        '${i.wallMm > 0 ? ' · t ${dim(i.wallMm, d: 2)} mm' : ''}'
        '${t.insideDiameterMm < t.wrapOdMm ? ' · ID ${dim(t.insideDiameterMm, d: 2)} mm' : ''}',
    '${tr('Obwód', 'Circumference')} π·OD = ${dim(t.circumferenceMm, d: 2)} mm'
        ' · y min ${dim(t.minYMm, d: 2)} / max ${dim(t.maxYMm, d: 2)} mm',
  ];
  switch (i.mode) {
    case WrapMode.miter:
      lines.add(
          '${tr('Kąt cięcia α od prostopadłej', 'Cut angle α from square')} ${dim(i.cutAngleDeg, d: 2)}°'
          '${i.marginMm > 0 ? ' · ${tr('naddatek', 'allowance')} ${dim(i.marginMm)} mm' : ''}');
      break;
    case WrapMode.saddle:
      lines.add(
          '${tr('Kolektor OD', 'Header OD')} ${dim(i.headerOdMm, d: 2)} mm'
          ' · ${tr('kąt wpięcia', 'branch angle')} ${dim(i.saddleAngleDeg, d: 1)}°'
          ' · ${tr('przesunięcie', 'offset')} ${dim(i.offsetMm, d: 2)} mm');
      lines.add(i.cutDiameter == WrapCutDiameter.inside
          ? tr('Cięcie po średnicy wewnętrznej gałęzi (przylga kolektora).',
              'Cut on the branch inside diameter (fit to the header).')
          : tr('Cięcie po średnicy zewnętrznej gałęzi.',
              'Cut on the branch outside diameter.'));
      break;
    case WrapMode.segmentedBend:
      final b = t.bend!;
      lines.add(
          '${tr('Kolano', 'Bend')} ${dim(i.bendAngleDeg, d: 1)}° · '
          '${tr('spoiny', 'welds')} ${i.welds} · R ${dim(i.radiusMm, d: 1)} mm · '
          '${tr('kąt cięcia', 'cut angle')} ${dim(b.cutAngleDeg, d: 2)}°');
      lines.add(
          '${tr('Półsegment oś / gardło / grzbiet', 'Half-segment centre / throat / heel')}: '
          '${dim(b.halfCentreMm)} / ${dim(b.halfThroatMm)} / ${dim(b.halfHeelMm)} mm');
      if (b.midCentreMm != null) {
        lines.add(
            '${tr('Segment środkowy', 'Middle segment')} × ${b.midCount}: '
            '${dim(b.midCentreMm!)} / ${dim(b.midThroatMm!)} / ${dim(b.midHeelMm!)} mm');
      }
  }
  return lines;
}

void _square50(PdfGraphics canvas, PdfColor ink, PdfColor accent) {
  canvas.setColor(accent);
  canvas.setLineWidth(1.1);
  canvas.drawRect(0, 0, 50 * kPdfMm, 50 * kPdfMm);
  canvas.strokePath();
  canvas.setColor(ink);
  canvas.setLineWidth(0.4);
  canvas.drawLine(0, 25 * kPdfMm, 50 * kPdfMm, 25 * kPdfMm);
  canvas.drawLine(25 * kPdfMm, 0, 25 * kPdfMm, 50 * kPdfMm);
  canvas.strokePath();
}

void _ruler100(PdfGraphics canvas, PdfColor ink) {
  canvas.setColor(ink);
  canvas.setLineWidth(0.7);
  canvas.drawLine(0, 3 * kPdfMm, 100 * kPdfMm, 3 * kPdfMm);
  canvas.strokePath();
  for (var i = 0; i <= 100; i += 10) {
    final tick = i % 50 == 0 ? 2.2 : 1.2;
    canvas.drawLine(i * kPdfMm, (3 - tick) * kPdfMm, i * kPdfMm, (3 + tick) * kPdfMm);
    canvas.strokePath();
  }
}

void _cross(PdfGraphics canvas, double x, double y, PdfColor color) {
  canvas.setColor(color);
  canvas.setLineWidth(0.7);
  canvas.drawLine(x - 3 * kPdfMm, y, x + 3 * kPdfMm, y);
  canvas.drawLine(x, y - 3 * kPdfMm, x, y + 3 * kPdfMm);
  canvas.strokePath();
}

void _drawTile(
  PdfGraphics canvas,
  WrapTemplate template,
  WrapPdfLayout layout,
  WrapPdfTile tile,
  PdfColor ink,
  PdfColor accent,
  PdfColor grid,
) {
  final w = (tile.endX - tile.startX) * kPdfMm;
  final h = (tile.endY - tile.startY) * kPdfMm;
  canvas.saveContext();
  canvas.drawRect(0, 0, w, h);
  canvas.clipPath();

  canvas.setColor(grid);
  for (final step in [10.0, 50.0]) {
    canvas.setLineWidth(step == 50 ? 0.5 : 0.15);
    for (var x = (tile.startX / step).ceil() * step; x <= tile.endX + 1e-9; x += step) {
      canvas.drawLine((x - tile.startX) * kPdfMm, 0, (x - tile.startX) * kPdfMm, h);
    }
    for (var y = (tile.startY / step).ceil() * step; y <= tile.endY + 1e-9; y += step) {
      canvas.drawLine(0, (y - tile.startY) * kPdfMm, w, (y - tile.startY) * kPdfMm);
    }
    canvas.strokePath();
  }

  // Osie 0/90/180/270.
  for (final phi in const [0.0, 90.0, 180.0, 270.0, 360.0]) {
    final x = template.circumferenceMm * phi / 360.0;
    if (x < tile.startX - 1e-9 || x > tile.endX + 1e-9) continue;
    canvas.setColor(accent);
    canvas.setLineWidth(0.7);
    canvas.drawLine((x - tile.startX) * kPdfMm, 0, (x - tile.startX) * kPdfMm, h);
    canvas.strokePath();
  }

  // Zakładka klejenia.
  canvas.setColor(ink);
  canvas.setLineWidth(0.6);
  canvas.setLineDashPattern([3, 2]);
  const ov = WrapPdfLayout.overlapMm;
  if (tile.column > 0) {
    canvas.drawLine(ov * kPdfMm, 0, ov * kPdfMm, h);
  }
  if (tile.column < layout.columns - 1) {
    canvas.drawLine(w - ov * kPdfMm, 0, w - ov * kPdfMm, h);
  }
  if (tile.row > 0) {
    canvas.drawLine(0, ov * kPdfMm, w, ov * kPdfMm);
  }
  if (tile.row < layout.rows - 1) {
    canvas.drawLine(0, h - ov * kPdfMm, w, h - ov * kPdfMm);
  }
  canvas.strokePath();
  canvas.setLineDashPattern();

  // Linia bazowa Y = 0.
  if (tile.startY <= 0 && tile.endY >= 0) {
    canvas.setColor(ink);
    canvas.setLineWidth(1.0);
    canvas.drawLine(0, (0 - tile.startY) * kPdfMm, w, (0 - tile.startY) * kPdfMm);
    canvas.strokePath();
  }

  // Linia cięcia 1:1.
  canvas.setColor(accent);
  canvas.setLineWidth(0.9);
  var first = true;
  final steps = math.max(1, ((tile.endX - tile.startX) * 2).ceil());
  for (var s = 0; s <= steps; s++) {
    final xx = s == steps ? tile.endX : tile.startX + s * 0.5;
    final yy = template.yAtArc(xx);
    final px = (xx - tile.startX) * kPdfMm;
    final py = (yy - tile.startY) * kPdfMm;
    if (first) {
      canvas.moveTo(px, py);
      first = false;
    } else {
      canvas.lineTo(px, py);
    }
  }
  canvas.strokePath();
  canvas.restoreContext();

  canvas.setColor(ink);
  canvas.setLineWidth(0.6);
  canvas.drawRect(0, 0, w, h);
  canvas.strokePath();

  _cross(canvas, 0, 0, accent);
  _cross(canvas, w, 0, accent);
  _cross(canvas, 0, h, accent);
  _cross(canvas, w, h, accent);
  if (tile.column > 0) {
    _cross(canvas, ov * kPdfMm, 0, ink);
    _cross(canvas, ov * kPdfMm, h, ink);
  }
  if (tile.column < layout.columns - 1) {
    _cross(canvas, w - ov * kPdfMm, 0, ink);
    _cross(canvas, w - ov * kPdfMm, h, ink);
  }
}
