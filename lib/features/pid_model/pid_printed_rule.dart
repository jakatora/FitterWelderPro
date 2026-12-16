import 'dart:math' as math;
import 'dart:typed_data';

// Centre of a printed rule in local coordinates. Horizontal rules use x
// as the independent coordinate and vertical rules use y.
class PrintedRule {
  const PrintedRule(this.from, this.to, this.offset, this.slope);
  final int from, to, offset;
  final double slope;
  double at(double position) => offset + position * slope;
  int get length => to - from;
}

List<PrintedRule> printedRules(Uint8List gray, int w, int h, bool upright,{int? minimumLength, int limit=420, int bridgeGap=0}) {
  final along = upright ? h : w, across = upright ? w : h;
  final mask = Uint8List(along * across);
  for (var i = 0; i < along; i++) {
    for (var j = 3; j < across - 3; j++) {
      final k = upright ? i * w + j : j * w + i;
      final step = upright ? 1 : w;
      final center = gray[k];
      if (math.min(gray[k - 3 * step], gray[k + 3 * step]) >= center + 27) {
        mask[j * along + i] = 1;
      }
    }
  }
  final raw = <PrintedRule>[];
  final minimum = minimumLength ?? math.max(30, (along * .047).round());
  for (var tilt = -14; tilt <= 14; tilt++) {
    final slope = tilt * .01;
    final shift = [for (var i = 0; i < along; i += 2) (slope * i).round()];
    for (var intercept = -shift.last.abs(); intercept < across + shift.last.abs(); intercept++) {
      int first = -1, last = -1, count = 0;
      int previousStart = -1, previousEnd = -1, previousHits = 0;
      void finish() {
        final length = last - first;
        if (length >= minimum && count * 2 >= length * .83) {
          raw.add(PrintedRule(first,last,intercept,slope));
        }
        // Only the legend opts into this additional candidate. Both pieces
        // must independently support the same tangent across a short tear.
        // Keep the original runs too, so weak continuations cannot erase one.
        if (bridgeGap == 0 || length < 12 || count * 2 < length * .86) return;
        final gap = first - previousEnd;
        final span = last - previousStart;
        if (previousStart >= 0 && gap <= bridgeGap &&
            gap <= math.min(length, previousEnd - previousStart) &&
            span >= minimum * 2 && (previousHits + count) * 2 >= span * .86) {
          raw.add(PrintedRule(previousStart, last, intercept, slope));
        }
        previousStart = first;
        previousEnd = last;
        previousHits = count;
      }
      for (var i = 0; i < along; i += 2) {
        final j = intercept + shift[i ~/ 2];
        if (j >= 0 && j < across && mask[j * along + i] != 0) {
          if (first < 0) first = i;
          last = i;
          count++;
        } else if (first >= 0 && i-last >= 6) {
          finish();
          first = -1;
          count = 0;
        }
      }
      if (first >= 0) finish();
    }
  }
  raw.sort((a,b) => b.length.compareTo(a.length));
  final kept = <PrintedRule>[];
  for (final line in raw) {
    final same = kept.any((k) {
      final lo = math.max(k.from,line.from), hi = math.min(k.to,line.to);
      if (hi-lo < line.length*.53) return false;
      return (k.at(lo.toDouble())-line.at(lo.toDouble())).abs() < 4.5 &&
          (k.at(hi.toDouble())-line.at(hi.toDouble())).abs() < 4.5;
    });
    if (!same) kept.add(line);
    if (kept.length >= limit) break;
  }
  // A thin curved rule is often read as two slightly different tangents.
  // Join their covered intervals at the same height without extending a
  // ruled edge across a blank gap between two tables.
  for (var pass=0; pass<4; pass++) {
    var changed=false;
    for (var i=0;i<kept.length;i++) {
      var line=kept[i];
      for (var j=kept.length-1;j>i;j--) {
        final next=kept[j];
        if ((line.slope-next.slope).abs()>.065) continue;
        final lo=math.max(line.from,next.from), hi=math.min(line.to,next.to);
        if (lo-hi>9) continue;
        if ((line.at(lo.toDouble())-next.at(lo.toDouble())).abs()>3.4 ||
            (line.at(hi.toDouble())-next.at(hi.toDouble())).abs()>3.4) {
          continue;
        }
        final start = line.from<=next.from ? line : next;
        final end = line.to>=next.to ? line : next;
        final slope=(end.at(end.to.toDouble())-start.at(start.from.toDouble()))/(end.to-start.from);
        line=PrintedRule(start.from,end.to,(start.at(start.from.toDouble())-start.from*slope).round(),slope);
        kept[i]=line;kept.removeAt(j);changed=true;
      }
    }
    if (!changed) break;
  }
  return kept;
}

