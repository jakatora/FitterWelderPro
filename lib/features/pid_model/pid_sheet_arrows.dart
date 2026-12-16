part of 'pid_photo_reader.dart';

typedef _ArrowChoice = void Function(PipeTrace section, Rect box);

/// Only stored marks that still need a decision. A pipe without an arrow
/// does not constitute a reading. Never connect strokes by their line ID.
class PidSheetArrows extends StatelessWidget {
  const PidSheetArrows({
    super.key,
    required this.drawing,
    required this.parts,
    required this.turns,
    required this.onChoose,
  });
  final PidDrawing drawing;
  final List<PipeTrace> parts;
  final int turns;
  final void Function(PipeTrace section, Rect box) onChoose;

  static Rect? region(PipeTrace p, PidDrawing drawing) {
    final mark = p.info.flowMark;
    if (p.info.kind != PidKind.pipe ||
        !p.length.isFinite ||
        p.length <= 0 ||
        mark == null ||
        mark.visible) {
      return null;
    }
    final sheet = Rect.fromLTWH(
        0, 0, drawing.width.toDouble(), drawing.height.toDouble());
    final centre = mark.position(Offset(p.x1, p.y1), Offset(p.x2, p.y2));
    final box = mark.evidence ?? Rect.fromCircle(center: centre, radius: 7);
    if (!box.isFinite || box.isEmpty || !sheet.overlaps(box)) return null;
    return box;
  }

  static String _line(PidInfo info) =>
      info.localRoute || RegExp(r'^L-\d+$').hasMatch(info.route)
          ? ''
          : _searchableRoute(info);

  static String caption(PidInfo info, String fallback) {
    final line = _line(info);
    final dn = _searchableDn(info);
    return [
      if (line.isNotEmpty && line.length <= 18) line else fallback,
      if (dn.isNotEmpty && dn.length <= 4) 'DN $dn',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    final hits = <_PhotoHit>[];
    for (final section in parts) {
      final box = region(section, drawing);
      if (box == null) continue;
      final info = section.info;
      final name = _line(info);
      final pos =
          Offset(box.center.dx / drawing.width, box.center.dy / drawing.height);
      final place = switch (turns % 4) {
        1 => Offset(1 - pos.dy, pos.dx),
        2 => Offset(1 - pos.dx, 1 - pos.dy),
        3 => Offset(pos.dy, 1 - pos.dx),
        _ => pos,
      };
      hits.add(_PhotoHit(
          (note: null, part: section),
          name.isNotEmpty
              ? name
              : pl
                  ? 'Bez numeru linii'
                  : 'No line number',
          box,
          info.pipeFluidCode,
          arrowPlace: place));
    }
    hits.sort((a, b) {
      final row = a.arrowPlace!.dy.compareTo(b.arrowPlace!.dy);
      return row != 0 ? row : a.arrowPlace!.dx.compareTo(b.arrowPlace!.dx);
    });
    return _PhotoSearch(hits, drawing, '', const [], onArrow: onChoose);
  }
}

/// Distinguish two occurrences of the same line label in one sheet sector.
class _ArrowLocator extends StatelessWidget {
  const _ArrowLocator(this.point);
  final Offset point;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    return Container(
      width: 44,
      height: 34,
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          color: theme.surfaceContainerHighest,
          border: Border.all(color: theme.outline)),
      alignment: Alignment((point.dx * 2 - 1).clamp(-1.0, 1.0),
          (point.dy * 2 - 1).clamp(-1.0, 1.0)),
      child: Icon(Icons.circle, size: 11, color: theme.primary),
    );
  }
}
