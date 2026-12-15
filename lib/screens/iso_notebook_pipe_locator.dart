part of 'iso_notebook_screen.dart';

String _pipeProgressText(BuildContext context, IsoPipeProgress? progress) {
  if (progress == null) return '';
  final count = '${progress.done}/${progress.total}';
  return '\n${context.tr(pl: 'Ucięto $count', en: 'Cut $count')}';
}

class _PipeLocator extends StatefulWidget {
  const _PipeLocator({required this.rows, required this.progress});
  final Map<_Seg, IsoPipeProgress> progress;
  final Map<_Seg, _CheckedPipe> rows;

  @override
  State<_PipeLocator> createState() => _PipeLocatorState();
}

class _PipeLocatorState extends State<_PipeLocator> {
  late final entries = widget.rows.entries.toList(growable: false);
  String query = '';

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    final number = int.tryParse(
        query.toUpperCase().replaceFirst(RegExp(r'^R[ -]*'), '').trim());
    final filtered = query.isNotEmpty;
    final count = !filtered
        ? entries.length
        : number != null && number >= 1 && number <= entries.length
            ? 1
            : 0;
    return SafeArea(
        child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .75,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
              child: Text(
                  pl ? 'Znajdź odcinek na szkicu' : 'Find a pipe on the sketch',
                  style: Theme.of(context).textTheme.titleLarge)),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                key: const ValueKey('iso-pipe-number'),
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: pl ? 'Numer odcinka' : 'Pipe number',
                  hintText: 'R12',
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (value) => setState(() => query = value.trim()),
              )),
          Expanded(
              child: count == 0
                  ? Center(
                      child: Text(pl
                          ? 'Brak takiego odcinka na szkicu.'
                          : 'No such pipe on this sketch.'))
                  : ListView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: count,
                      itemBuilder: (ctx, i) {
                        final index = filtered ? number! - 1 : i;
                        final entry = entries[index];
                        final pipe = entry.key, issue = entry.value.issue;
                        final summary = pipe.calc?.isReference == true
                            ? '${pl ? 'Odniesienie' : 'Reference'} ${pipe.calc!.iso}'
                            : issue == null
                                ? '${pl ? 'Do cięcia' : 'Cut length'} ${_IsoState._fmtMm(entry.value.breakdown!.cutMm)} mm'
                                : (pl ? issue.pl : issue.en);
                        return ListTile(
                          title: Text(sketchPipeLabel(index + 1)),
                          subtitle: Text('$summary${_pipeProgressText(context, widget.progress[pipe])}'),
                          trailing: const Icon(Icons.my_location_outlined),
                          onTap: () => Navigator.pop(ctx, pipe),
                        );
                      })),
        ]),
      ),
    ));
  }
}

class _LocatedPipeActions extends StatelessWidget {
  const _LocatedPipeActions(
      {required this.label, required this.progress, required this.onEdit, required this.onFit});
  final IsoPipeProgress? progress;
  final String label;
  final VoidCallback onEdit, onFit;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.primaryContainer,
      borderRadius: BorderRadius.circular(14),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 12, end: 4, top: 4, bottom: 4),
            child: Text('$label${_pipeProgressText(context, progress)}',
                style: Theme.of(context)
                    .textTheme
                    .titleSmall
                    ?.copyWith(color: colors.onPrimaryContainer)))),
        IconButton(
            icon: const Icon(Icons.edit_outlined),
            onPressed: onEdit,
            tooltip: context.tr(
                pl: 'Edytuj wymiar $label', en: 'Edit measurement $label')),
        IconButton(
            icon: const Icon(Icons.fit_screen_outlined),
            onPressed: onFit,
            tooltip:
                context.tr(pl: 'Pokaż cały szkic', en: 'Show whole sketch')),
      ]),
    );
  }
}

class _LocatedPipeHighlight extends CustomPainter {
  const _LocatedPipeHighlight(this.pipe, this.offset, this.scale, this.label);
  final _Seg pipe;
  final Offset offset;
  final double scale;
  final String label;
  @override
  void paint(Canvas canvas, Size size) {
    final a = offset + pipe.a * scale, b = offset + pipe.b * scale;
    canvas.drawLine(
        a,
        b,
        Paint()
          ..color = kGold.withValues(alpha: .35)
          ..strokeWidth = 14
          ..strokeCap = StrokeCap.round);
    final ring = Paint()
      ..color = kGold
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawCircle(a, 9, ring);
    canvas.drawCircle(b, 9, ring);
    final text = TextPainter(
        text: TextSpan(
            text: label,
            style: const TextStyle(
                fontFamily: kWorkshopFontFamily,
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: Colors.white)),
        textDirection: TextDirection.ltr)
      ..layout();
    // The axis and dimension chips occupy the middle of the pipe. Place
    // the locator along the first third, to the side of the axis chip.
    final delta = b - a;
    final length = delta.distance;
    final normal = length == 0 ? const Offset(0, 1)
        : Offset(-delta.dy, delta.dx) / length;
    final side = pipe.calc == null ? 1.0 : -1.0;
    final centre = length > 150
        ? Offset.lerp(a, b, .26)! + normal * (side * 20)
        : Offset.lerp(a, b, .5)! + normal * (side * (15 * scale + 28));
    final box = Rect.fromCenter(
        center: centre, width: text.width + 14, height: text.height + 5);
    canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(5)),
        Paint()..color = kGold);
    text.paint(canvas, centre - Offset(text.width / 2, text.height / 2));
    text.dispose();
  }

  @override
  bool shouldRepaint(_LocatedPipeHighlight old) =>
      pipe != old.pipe ||
      offset != old.offset ||
      scale != old.scale ||
      label != old.label;
}
