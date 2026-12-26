part of 'iso_dimension_dots.dart';

// A short return at the end of a measured run can have less than a
// full shaft sample between the arrows and digits. Start from the turn
// and find the second heavy leg before looking for a dimension.
void _terminalBends(
    Map<IsoDotLine, IsoGap> gaps,
    int w,
    int h,
    bool Function(Offset) dark,
    Set<IsoDotLine> compact,
    List<Offset> dots,
    Set<IsoDotLine> headers) {
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  final measured = gaps.entries.toList();
  for (final entry in measured) {
    if (!compact.contains(entry.key) || headers.contains(entry.key)) continue;
    final run = entry.value.pipe;
    final a = px(run.a), b = px(run.b);
    if ((a - b).distance < 250) continue;
    for (final (start, end) in [(a, b), (b, a)]) {
      final e = (end - start) / (end - start).distance;
      if (measured.any((p) =>
          p.key != entry.key &&
          [p.value.pipe.a, p.value.pipe.b]
              .any((q) => (px(q) - end).distance < 12))) {
        continue;
      }
      final side = Offset(-e.dy, e.dx);
      final matches = <({IsoDotLine span, IsoGap gap})>[];
      for (final k in [-.5, .5]) {
        for (final sign in [-1, 1]) {
          final u = e * k + side * (sign * math.sqrt(.75));
          final n = Offset(-u.dy, u.dx);
          final offsets = <int>[];
          for (int i = -12; i <= 12; i++) {
            if ([28.0, 39.0, 55.0, 73.0, 88.0]
                .every((t) => dark(end + e * i.toDouble() + u * t))) {
              offsets.add(i);
            }
          }
          if (offsets.length < 4 ||
              offsets.length > 11 ||
              offsets.last - offsets.first + 1 != offsets.length) {
            continue;
          }
          final corner = end + e * ((offsets.last + offsets.first) / 2);
          bool solid(Offset p) => dark(p) && dark(p + n) && dark(p - n);
          int length = 20;
          while (length <= 232 && solid(corner + u * length.toDouble())) {
            length++;
          }
          if (length < 104 ||
              length > 224 ||
              !_connectedIsoBend(corner, e, -u, dark)) {
            continue;
          }
          if ([for (int j = 8; j <= 30; j++) j]
              .any((j) => solid(corner + u * (length + j).toDouble()))) {
            continue;
          }
          // An elbow does not continue as a thick crossing on the far
          // side of either axis. Reject detached leaders and tee branches.
          bool thick(Offset p, Offset normal) =>
              dark(p) &&
              dark(p + normal) &&
              dark(p - normal) &&
              dark(p + normal * 2) &&
              dark(p - normal * 2);
          var crossing = false;
          for (int i = 14; i < 39; i++) {
            if (thick(corner - u * i.toDouble(), n) ||
                thick(corner + e * i.toDouble(), side)) {
              crossing = true;
              break;
            }
          }
          if (crossing) continue;
          int lastInk = 0, firstInk = 0;

          for (int j = 18; j < 130; j++) {
            final p = corner + e * j.toDouble();
            if (dark(p) || dark(p + side) || dark(p - side)) {
              if (firstInk == 0) firstInk = j;
              lastInk = j;
            } else if (lastInk > 0 && j - lastInk >= 3) {
              break;
            }
          }
          if (lastInk < 42 || lastInk > 125) continue;
          final candidates =
              <({double score, Offset x, Offset y, _PrintGap label})>[];
          for (int j = 2; j <= 11; j++) {
            final v = e * (lastInk - j).toDouble();
            final x = corner + v;
            if (firstInk < v.distance * .2 ||
                firstInk > v.distance * .55 ||
                !_compactHead(x, u, dark)) {
              continue;
            }
            bool thin(Offset p) =>
                (dark(p) || dark(p + side) || dark(p - side)) &&
                !(dark(p + side * 3) && dark(p - side * 3));
            bool connected = true;
            for (int t = firstInk; t < v.distance - 6; t++) {
              if (!thin(corner + e * t.toDouble())) {
                connected = false;
                break;
              }
            }
            if (!connected) continue;
            for (int q = -5; q <= 4; q++) {
              final y = x + u * (length + q).toDouble();
              if (!_compactHead(y, -u, dark)) continue;
              final label = _compactPrint(x, y, dark, shortTail: true);
              if (label == null ||
                  _jointBetween(dots, x, y, label.halfWidth, label.shift)) {
                continue;
              }
              final mid = (x + y) / 2 + u * label.shift;
              if (_degreeCenter(mid, u, label.halfWidth, dark, reach: 16) !=
                      null ||
                  _possiblyClippedNumber(
                      _inlineGlyphs(mid, u, label.halfWidth, dark))) {
                continue;
              }
              double score = 0;
              bool complete = true;
              // The last printed pixels may carry the tie-in symbol.
              // Require an uninterrupted thin extension up to its shoulder.
              for (int t = 8; t < v.distance - 12; t++) {
                final p = y - e * t.toDouble();
                if (!thin(p)) {
                  complete = false;
                  break;
                }
                if (dark(p)) score += 1;
              }
              if (!complete || score < (v.distance - 15) * .6) continue;
              candidates.add((score: score, x: x, y: y, label: label));
            }
          }
          if (candidates.isEmpty) continue;
          candidates.sort((a, b) => b.score.compareTo(a.score));
          final best = candidates.first;
          final span = (a: unit(best.x), b: unit(best.y));
          final pipe = (a: unit(corner), b: unit(corner + (best.y - best.x)));
          matches.add((
            span: span,
            gap: (
              pipe: pipe,
              halfWidth: best.label.halfWidth,
              shift: best.label.shift,
              compact: true
            )
          ));
        }
      }
      if (matches.length == 1 && gaps.length < 40) {
        gaps.putIfAbsent(matches.first.span, () => matches.first.gap);
      }
    }
  }
}
