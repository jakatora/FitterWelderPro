import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'package:pdfrx_engine/pdfrx_engine.dart' as pdf;
import 'pid_project.dart';

/// Positions are normalized in the same rotated and cropped PDF page that is rendered.
class PidPdfText {
  const PidPdfText(this.width, this.height, this.labels);
  final double width, height;
  final List<PidNote> labels;

  static Future<PidPdfText?> read(File source, int pageIndex) async {
    await pdf.pdfrxInitialize(tmpPath: Directory.systemTemp.path);
    final doc = await pdf.PdfDocument.openFile(source.path);
    try {
      if (pageIndex < 0 ||
          pageIndex >= doc.pages.length ||
          doc.permissions?.allowsCopying == false) {
        return null;
      }
      final page = doc.pages[pageIndex];
      final raw = await page.loadText();
      if (raw == null ||
          raw.charRects.isEmpty ||
          raw.charRects.length > 140000 ||
          page.width <= 0 ||
          page.height <= 0) {
        return null;
      }
      final runes = raw.fullText.runes;
      if (runes.length != raw.charRects.length) return null;
      final result = <PidNote>[];
      final paper = Rect.fromLTWH(0, 0, page.width, page.height);
      var current = StringBuffer();
      Rect? first, last, bounds;
      var pendingSpace = false;
      final seen = <(String, int, int)>{};
      void finish() {
        final text = current.toString().trim(), b = bounds;
        if (b != null && text.isNotEmpty && text.length <= 220 && result.length < 8000) {
          final v = last!.center - first!.center;
          final turns = v.distance < 0.1
              ? 0
              : v.dy.abs() > v.dx.abs()
                  ? (v.dy < 0 ? 1 : 3)
                  : (v.dx < 0 ? 2 : 0);
          final box = Rect.fromLTRB(b.left / page.width, b.top / page.height, b.right / page.width,
              b.bottom / page.height);
          if (seen.add((text, (box.center.dx * 18000).round(), (box.center.dy * 18000).round()))) {
            result.add(PidNote(text, box, null, turns, true));
          }
        }
        current = StringBuffer();
        first = last = bounds = null;
        pendingSpace = false;
      }

      var i = 0;
      for (final code in runes) {
        final original = raw.charRects[i++];
        if (code == 10 || code == 13) {
          finish();
          continue;
        }
        if (code == 32 || code == 9 || code == 160) {
          pendingSpace = true;
          continue;
        }
        if (code < 32 || code == 0xfffd || code == 0x00ad) continue;
        final r = original.rotate(page.rotation.index, page);
        final glyph = Rect.fromLTRB(r.left, page.height - r.top, r.right, page.height - r.bottom)
            .intersect(paper);
        if (glyph.isEmpty || !glyph.isFinite) continue;
        if (last case final prev?) {
          // Separate distant neighbouring tags even if the exporter put them on the same text line.
          final gapX = math.max(0.0, math.max(glyph.left - prev.right, prev.left - glyph.right));
          final gapY = math.max(0.0, math.max(glyph.top - prev.bottom, prev.top - glyph.bottom));
          final font = math.max(prev.longestSide, glyph.longestSide);
          if (math.max(gapX, gapY) > font * .86 || current.length > 215) finish();
        }
        if (pendingSpace && current.isNotEmpty) current.write(' ');
        pendingSpace = false;
        current.writeCharCode(code);
        first ??= glyph;
        last = glyph;
        bounds = bounds?.expandToInclude(glyph) ?? glyph;
      }
      finish();
      return result.isEmpty ? null : PidPdfText(page.width, page.height, result);
    } finally {
      await doc.dispose();
    }
  }

  /// Some native renderers can use a different page box. Do not attach unaligned labels.
  bool aligns(int widthPx, int heightPx) =>
      ((width / height) / (widthPx / heightPx) - 1).abs() < .008;
}
