part of 'pid_pipe_direction_view.dart';

/// Compare only the two ends of this stroke. Screen position is independent
/// of the storage order and does not imply a source, destination or flow.
extension _PipeEnds on _PidPipeDirectionViewState {
  Widget _endsPreview() {
    var delta = b - a;
    for (var i = 0; i < widget.turns % 4; i++) {
      delta = Offset(-delta.dy, delta.dx);
    }
    final horizontal = delta.dx.abs() >= delta.dy.abs();
    final flipped = (horizontal ? delta.dx : delta.dy) < 0;
    final labels = horizontal
        ? [tr('Lewy koniec', 'Left end'), tr('Prawy koniec', 'Right end')]
        : [tr('Górny koniec', 'Upper end'), tr('Dolny koniec', 'Lower end')];
    final page = Rect.fromLTWH(0, 0, widget.drawing.width.toDouble(),
        widget.drawing.height.toDouble());
    final span = math.min(96.0, math.max(76.0, pipe.length * .55));
    // Keep an arrow on a short pipe from appearing once in each crop.
    final extent = Rect.fromPoints(a, b);
    final shared = extent.longestSide < span * 1.4;
    final height = math.min(158.0, MediaQuery.sizeOf(context).height * .18);
    Widget preview(Offset anchor) => SizedBox(
        height: height,
        child: RotatedBox(
            quarterTurns: widget.turns,
            child: LayoutBuilder(builder: (_, box) {
              final width =
                  span * (box.maxWidth / box.maxHeight).clamp(1.0, 2.4);
              final depth =
                  span * (box.maxHeight / box.maxWidth).clamp(1.0, 2.4);
              final area = shared
                  ? extent.inflate(28)
                  : Rect.fromCenter(
                      center: anchor,
                      width: extent.width >= extent.height
                          ? math.min(width, extent.width)
                          : width,
                      height: extent.height > extent.width
                          ? math.min(depth, extent.height)
                          : depth);
              final frame = area.intersect(page);
              if (frame.isEmpty) return const SizedBox.shrink();
              final size = applyBoxFit(BoxFit.contain, frame.size, box.biggest)
                  .destination;
              return Center(child: widget.crop(frame, size.width, size.height));
            })));
    Widget tip(int index) {
      final anchor = (index == 0) != flipped ? a : b;
      final area = Rect.fromCenter(center: anchor, width: span, height: span)
          .intersect(page);
      final label = labels[index];
      if (area.isEmpty) return const SizedBox.shrink();
      final theme = Theme.of(context);
      return Material(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
              key: ValueKey('pipe-tip-$index'),
              onTap: () => showOwnerBoundDialog<void>(
                  context: context,
                  builder: (_) => PidPartLocation(
                      drawing: widget.drawing,
                      turns: widget.turns,
                      title: label,
                      zoomOnOpen: true,
                      area: true,
                      minVisibleSpan: span,
                      region: Rect.fromCircle(center: anchor, radius: 14))),
              child: Column(children: [
                if (!shared) preview(anchor),
                Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    child: Row(children: [
                      const Icon(Icons.zoom_in, size: 20),
                      const SizedBox(width: 4),
                      Expanded(
                          child: Text(label,
                              style: theme.textTheme.labelLarge,
                              textAlign: TextAlign.center)),
                    ])),
              ])));
    }

    final hint = delta.dx.abs() > delta.dy.abs() * 2.4
        ? tr('Szukaj poziomej strzałki.', 'Look for a horizontal arrow.')
        : delta.dy.abs() > delta.dx.abs() * 2.4
            ? tr('Szukaj pionowej strzałki.', 'Look for a vertical arrow.')
            : tr('Szukaj grotu wzdłuż tej rury.',
                'Look for an arrow along this pipe.');
    return Column(children: [
      if (shared) ...[
        ClipRRect(
            key: const ValueKey('pipe-shared-crop'),
            borderRadius: BorderRadius.circular(12),
            child: preview(extent.center)),
        const SizedBox(height: 6),
      ],
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: tip(0)),
        const SizedBox(width: 10),
        Expanded(child: tip(1))
      ]),
      const SizedBox(height: 10),
      Text(tr(
          '$hint Pomiń groty na innych odcinkach. W razie wątpliwości wybierz „Nieustalony”.',
          '$hint Ignore other sections. If unsure, choose “Unknown”.')),
    ]);
  }
}
