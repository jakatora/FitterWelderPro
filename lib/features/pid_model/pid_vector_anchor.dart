import 'dart:ui';

/// A compact drawing symbol and the solid polylines ending at its ports.
/// Coordinates are normalized in the displayed PDF page, including its crop and rotation.
class PidVectorAnchor {
  const PidVectorAnchor(this.tag, this.label, this.a, this.b, this.runs);
  final String tag;
  final Rect label;
  final Offset a, b;
  final List<(Offset, Offset)> runs;

  List<Object> json() => [
        tag,
        [label.left, label.top, label.right, label.bottom],
        a.dx,
        a.dy,
        b.dx,
        b.dy,
        [
          for (final (a, b) in runs) [a.dx, a.dy, b.dx, b.dy]
        ]
      ];
  factory PidVectorAnchor.read(List data) {
    final r = (data[1] as List).cast<num>();
    Offset point(List a, int i) => Offset((a[i] as num).toDouble(), (a[i + 1] as num).toDouble());
    return PidVectorAnchor(
        data[0],
        Rect.fromLTRB(r[0].toDouble(), r[1].toDouble(), r[2].toDouble(), r[3].toDouble()),
        point(data, 2),
        point(data, 4),
        [for (final seg in data[6] as List) (point(seg, 0), point(seg, 2))]);
  }
}
