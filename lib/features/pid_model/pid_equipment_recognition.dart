part of 'pid_project.dart';

typedef _FramedEquipment = ({PipeTrace part, Rect frame, TraceInk ink});

// A tag can also appear in a schedule. Require a closed symbol with the
// internal crossed plate channels or the multiple parallel tubes of a bundle.
List<_FramedEquipment> _exchangerSymbols(
    List<PipeTrace> lines, List<PidNote> notes, img.Image page) {
  final tags = notes
      .where((n) => RegExp(r'^(?:HX|HE|WT|H|E)[- ]?\d{1,5}[A-Z]?$', caseSensitive: false)
          .hasMatch(n.text.trim()))
      .toList();
  if (tags.isEmpty) return [];
  final found = <_FramedEquipment>[];
  final rails = lines
      .where((t) => t.length >= 25 && (t.ink == TraceInk.red || t.ink == TraceInk.monochrome))
      .toList();
  for (final (i, a) in rails.indexed) {
    final vertical = (a.y2 - a.y1).abs() > (a.x2 - a.x1).abs();
    for (final b in rails.skip(i + 1)) {
      if (a.ink != b.ink || (a.length - b.length).abs() > a.length * .12) continue;
      final box = Rect.fromPoints(Offset(a.x1, a.y1), Offset(a.x2, a.y2))
          .expandToInclude(Rect.fromPoints(Offset(b.x1, b.y1), Offset(b.x2, b.y2)));
      final long = vertical ? box.height : box.width, short = vertical ? box.width : box.height;
      if (short < 12 ||
          long / short < 1.55 ||
          long / short > 6 ||
          long > a.length * 1.08 ||
          (vertical ? (b.x2 - b.x1).abs() : (b.y2 - b.y1).abs()) > 3) {
        continue;
      }
      final labels =
          tags.where((n) => box.inflate(math.min(43, long * .62)).contains(n.box.center)).toList();
      if (labels.length != 1 || found.any((s) => s.part.info.tag == labels.single.text)) continue;
      Offset pos(double u, double v) => Offset(
          box.left + (vertical ? v : u) * box.width, box.top + (vertical ? u : v) * box.height);
      bool mark(Offset p, [int tolerance = 1]) {
        for (var x = p.dx.round() - tolerance; x <= p.dx.round() + tolerance; x++) {
          for (var y = p.dy.round() - tolerance; y <= p.dy.round() + tolerance; y++) {
            if (x < 0 || y < 0 || x >= page.width || y >= page.height) continue;
            final c = page.getPixel(x, y);
            if (a.ink == TraceInk.red
                ? c.r - c.g > 20 && c.r - c.b > 20
                : c.r < 154 && c.g < 154 && c.b < 154) {
              return true;
            }
          }
        }
        return false;
      }

      if (![.20, .40, .60, .80].every((f) => mark(pos(0, f)) && mark(pos(1, f)))) continue;
      final crossed = [0.0, .08, .14].any((inset) {
        var hit = 0;
        for (final f in [.16, .29, .41, .59, .71, .84]) {
          final u = inset + (1 - 2 * inset) * f;
          if (mark(pos(u, f))) hit++;
          if (mark(pos(u, 1 - f))) hit++;
        }
        return hit >= 11;
      });
      var stripes = 0, last = false;
      for (var v = 2; v < short - 2; v++) {
        final stroke = [.26, .36, .46, .56, .66].every((u) => mark(pos(u, v / short), 0));
        if (stroke && !last) stripes++;
        last = stroke;
      }
      final PidKind kind;
      if (crossed && stripes < 3) {
        kind = PidKind.plateExchanger;
      } else if (stripes >= 3) {
        kind = PidKind.tubeExchanger;
      } else {
        continue;
      }
      final n = labels.single, start = pos(0, .5), end = pos(1, .5);
      found.add((
        part: PipeTrace(
            start.dx,
            start.dy,
            end.dx,
            end.dy,
            TraceInk.symbol,
            PidInfo(
                kind: kind,
                tag: n.text.trim().toUpperCase(),
                evidence: box.expandToInclude(n.box))),
        frame: box,
        ink: a.ink
      ));
    }
  }
  return found;
}

List<_FramedEquipment> _tankSymbols(List<PipeTrace> lines, List<PidNote> notes, img.Image page) {
  final labels = notes
      .where((n) =>
          RegExp(r'^(?:TK|T|V|B)[- ]?\d{1,5}[A-Z]?$', caseSensitive: false).hasMatch(n.text.trim()))
      .toList();
  if (labels.isEmpty) return [];
  final walls = lines
      .where((t) =>
          t.length >= 28 &&
          (t.x2 - t.x1).abs() < 3 &&
          (t.ink == TraceInk.red || t.ink == TraceInk.monochrome))
      .toList();
  final result = <_FramedEquipment>[];
  for (final n in labels) {
    final options = <_FramedEquipment>[];
    for (final a
        in walls.where((w) => w.x1 < n.box.left && w.y1 < n.box.top && w.y2 > n.box.bottom)) {
      for (final b in walls.where((w) => w.x1 > n.box.right && w.ink == a.ink)) {
        final width = b.x1 - a.x1;
        if (width < 24 ||
            a.length / width < .85 ||
            a.length / width > 5 ||
            (a.y1 - b.y1).abs() > math.max(3, a.length * .05) ||
            (a.y2 - b.y2).abs() > math.max(3, a.length * .05)) {
          continue;
        }
        bool ink(double x, double y) {
          for (var xx = x.round() - 1; xx <= x.round() + 1; xx++) {
            for (var yy = y.round() - 1; yy <= y.round() + 1; yy++) {
              if (xx < 0 || yy < 0 || xx >= page.width || yy >= page.height) continue;
              final c = page.getPixel(xx, yy);
              if (a.ink == TraceInk.red
                  ? c.r - c.g > 24 && c.r - c.b > 24
                  : c.r < 150 && c.g < 150 && c.b < 150) {
                return true;
              }
            }
          }
          return false;
        }

        double? curve(double left, double right, int sign) {
          for (var sag = 4; sag <= width * .32; sag++) {
            final hits = [.12, .25, .40, .5, .6, .75, .88]
                .where((f) =>
                    ink(a.x1 + width * f, left + (right - left) * f + sign * sag * 4 * f * (1 - f)))
                .length;
            if (hits >= 6) return sag.toDouble();
          }
          return null;
        }

        final top = curve(a.y1, b.y1, -1), bottom = curve(a.y2, b.y2, 1);
        if (top == null || bottom == null) continue;
        final box =
            Rect.fromLTRB(a.x1, math.min(a.y1, b.y1) - top, b.x1, math.max(a.y2, b.y2) + bottom);
        options.add((
          part: PipeTrace(box.left, box.center.dy, box.right, box.center.dy, TraceInk.symbol,
              PidInfo(kind: PidKind.tank, tag: n.text.trim().toUpperCase(), evidence: box)),
          frame: box,
          ink: a.ink
        ));
      }
    }
    if (options.length == 1) result.add(options.single);
  }
  return result;
}
