import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'iso_dimension_dots.dart' show IsoDotLine;

typedef IsoMark = ({Offset a, Offset b, Offset label});

IsoMark? readIsoMark(Map? envelope, Map? raw) {
  final xy = raw?['dimensionLine'];
  if (xy is! List ||
      xy.length != 6 ||
      !xy.every((x) => x is num && x.isFinite && x >= 0)) {
    return null;
  }
  final size = envelope?['isoInputSize'];
  final result = envelope?['result'];
  if (result is! Map || result['segments'] is! List) return null;
  final pixels =
      envelope?['isoVerifiedPixelMarks'] == true ||
      (result['segments'] as List).whereType<Map>().any((s) {
        final v = s['dimensionLine'];
        return v is List && v.length == 6 && v.any((x) => x is num && x > 1000);
      });
  if (pixels &&
      (size is! List ||
          size.length != 2 ||
          !size.every((n) => n is int && n > 0 && n <= 4096))) {
    return null;
  }
  final width = pixels ? (size[0] as int) : 1000,
      height = pixels ? (size[1] as int) : 1000;
  for (int i = 0; i < 6; i++) {
    if ((xy[i] as num) > (i.isEven ? width : height)) return null;
  }
  Offset point(int i) =>
      Offset((xy[i] as num) / width, (xy[i + 1] as num) / height);
  final a = point(0), b = point(2), c = point(4);
  final d = b - a;
  if (d.distance < .012) return null;
  final t = ((c - a).dx * d.dx + (c - a).dy * d.dy) / d.distanceSquared;
  if (t < -.1 || t > 1.1 || (a + d * t - c).distance > .14) return null;
  return (a: a, b: b, label: c);
}

/// Adjacent lengths in one dimension chain have one shared dot and extend
/// in opposite directions. Do not equate parallel, nested or crossing lines.
bool shareIsoChainDot(IsoMark left, IsoMark right) {
  final shortest =
      math.min((left.a - left.b).distance, (right.a - right.b).distance);
  final tolerance = math.min(.003, shortest * .05);
  for (final (p, farP) in [(left.a, left.b), (left.b, left.a)]) {
    for (final (q, farQ) in [(right.a, right.b), (right.b, right.a)]) {
      if ((p - q).distance > tolerance) continue;
      final u = farP - p, v = farQ - q;
      if (u.dx * v.dx + u.dy * v.dy < -.985 * u.distance * v.distance) {
        return true;
      }
    }
  }
  return false;
}

/// A pair of witness points cannot certify two different runs. Work from
/// the original marks, independent of edited lengths, list order and OCR
/// availability. Never use a matching number alone to pick a winner.
Set<String> sharedIsoMarks(Map? envelope) {
  final hash = envelope?['isoSourceHash'];
  final result = envelope?['result'];
  if (hash is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
      result is! Map ||
      result['segments'] is! List) {
    return const {};
  }
  final discarded = envelope?['isoUnlocatedPrints'];
  final marks = <String, IsoMark>{};
  final repeated = <String>{};
  for (final row in (result['segments'] as List).whereType<Map>()) {
    final id = row['id'];
    if (id is! String ||
        id.isEmpty ||
        row['auxiliary'] == true ||
        (discarded is List && discarded.contains(id))) {
      continue;
    }
    final mark = readIsoMark(envelope, row);
    if (mark == null) continue;
    // Allow rounding and small annotation drift, but never confuse
    // short chained dimensions that have only one dot in common.
    for (final other in marks.entries) {
      final v = other.value;
      final shortest =
          math.min((mark.b - mark.a).distance, (v.b - v.a).distance);
      final limit = math.min(.006, shortest * .10);
      bool near(Offset p, Offset q) => (p - q).distance <= limit;
      if (other.key != id &&
          (near(mark.a, v.a) && near(mark.b, v.b) ||
              near(mark.a, v.b) && near(mark.b, v.a))) {
        repeated.addAll([id, other.key]);
      }
    }
    marks[id] = mark;
  }
  return Set.unmodifiable(repeated);
}

/// A fitter-verified location, stored only with local edits. It can focus
/// the original photo but never supplies a length or a confidence score.
class IsoPrintLink {
  const IsoPrintLink(this.hash, this.mm, this.mark);
  final String hash;
  final double mm;
  final IsoMark mark;

  List<Object> encode(String id) => [
    id,
    hash,
    mm,
    mark.a.dx,
    mark.a.dy,
    mark.b.dx,
    mark.b.dy,
    mark.label.dx,
    mark.label.dy,
  ];

  static IsoPrintLink? restore(
    Object? raw,
    String id,
    String? hash,
    double mm,
  ) {
    if (raw is! List ||
        raw.length != 9 ||
        raw[0] != id ||
        hash == null ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        raw[1] != hash ||
        raw[2] != mm ||
        !mm.isFinite ||
        mm <= 0 ||
        !raw.skip(3).every((n) => n is num && n.isFinite && n >= 0 && n <= 1)) {
      return null;
    }
    Offset point(int i) =>
        Offset((raw[i] as num).toDouble(), (raw[i + 1] as num).toDouble());
    final a = point(3), b = point(5), label = point(7);
    final d = b - a, v = label - a;
    if (d.distance < .012) return null;
    final along = (v.dx * d.dx + v.dy * d.dy) / d.distanceSquared;
    if (along < -.1 || along > 1.1 || (v - d * along).distance > .14) {
      return null;
    }
    return IsoPrintLink(hash, mm, (a: a, b: b, label: label));
  }

  bool sameLine(IsoMark other) {
    bool near(Offset a, Offset b) => (a - b).distance < .012;
    return near(mark.label, other.label) ||
        near(mark.a, other.a) && near(mark.b, other.b) ||
        near(mark.a, other.b) && near(mark.b, other.a);
  }
}

/// Local visual bookmark only. No ink, OCR confidence or inferred direction.
/// Persist both strokes so reopening doesn't require a new recognition pass.
class IsoManualSpan {
  const IsoManualSpan(this.hash, this.span, this.pipe);
  final String hash;
  final IsoDotLine span, pipe;

  List<Object> encode(String id, double mm) => [
    id, hash, mm,
    for (final p in [span.a, span.b, pipe.a, pipe.b]) ...[p.dx, p.dy],
  ];

  static IsoManualSpan? restore(Object? raw, String id, String? hash, double mm) {
    if (raw is! List || raw.length != 11 || id.isEmpty || raw[0] != id ||
        hash == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        raw[1] != hash || raw[2] != mm || !mm.isFinite || mm <= 0 ||
        !raw.skip(3).every((n) => n is num && n.isFinite && n >= 0 && n <= 1)) {
      return null;
    }
    Offset point(int i) =>
        Offset((raw[i] as num).toDouble(), (raw[i + 1] as num).toDouble());
    final line = (a: point(3), b: point(5));
    final pipe = (a: point(7), b: point(9));
    final d = line.b - line.a, r = pipe.b - pipe.a;
    if (d.distance < .012 || r.distance < .012 ||
        (d.dx * r.dx + d.dy * r.dy).abs() < .95 * d.distance * r.distance ||
        (line.a + line.b - pipe.a - pipe.b).distance < .002) {
      return null;
    }
    return IsoManualSpan(hash, line, pipe);
  }

  bool matches(IsoDotLine other) {
    bool near(Offset a, Offset b) => (a - b).distance < .004;
    return near(span.a, other.a) && near(span.b, other.b) ||
        near(span.a, other.b) && near(span.b, other.a);
  }
}
