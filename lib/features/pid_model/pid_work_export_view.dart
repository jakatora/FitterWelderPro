part of 'pid_photo_reader.dart';

enum _ExportResult { saved, refresh }

class _WorkExportView extends StatefulWidget {
  const _WorkExportView(
      this.entries, this.targets, this.log, this.pl, this.current);
  final List<PidWorkEntry> entries;
  final _WorkTargets targets;
  final PidWorkLog log;
  final bool pl;
  final bool Function() current;
  @override
  State<_WorkExportView> createState() => _WorkExportState();
}

class _WorkExportState extends State<_WorkExportView> {
  final selected = <String>{};
  final includeNotes = <String>{};
  bool preview = false, busy = false, stale = false;
  String? error;
  String tr(String pl, String en) => widget.pl ? pl : en;
  late final eligible = {
    for (final entry in widget.entries)
      if (located(entry)) entry.anchor
  };

  bool located(PidWorkEntry entry) {
    final mark = widget.targets.lookup(entry.anchor);
    if (mark == null) return false;
    final drawing = widget.targets.reader.drawing;
    final point = _workRegion(mark).center;
    return point.isFinite &&
        drawing.width > 0 &&
        drawing.height > 0 &&
        point.dx >= 0 &&
        point.dy >= 0 &&
        point.dx <= drawing.width &&
        point.dy <= drawing.height;
  }

  String percent(double value) {
    final n = value.toStringAsFixed(1);
    return widget.pl ? n.replaceAll('.', ',') : n;
  }

  String get previousWarning => widget.log.sheet == '$reviewedSheetHash-sheet-v1'
      ? tr('Poprzedni odczyt zdjęcia · sprawdź strzałkę',
          'Previous photo reading · check the arrow')
      : tr('Poprzedni odczyt DEXPI · sprawdź oryginał',
          'Previous DEXPI reading · check the original');

  Widget itemTitle(PidWorkEntry entry, String title, {TextStyle? style}) {
    final text = Text(title, style: style);
    if (!widget.log.previousReading(widget.targets.lookup(entry.anchor)!.part)) {
      return text;
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      text,
      Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        decoration: BoxDecoration(
            color: colors.tertiaryContainer,
            borderRadius: BorderRadius.circular(8)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.warning_amber_rounded,
              size: 18, color: colors.onTertiaryContainer),
          const SizedBox(width: 6),
          Flexible(child: Text(previousWarning,
              style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onTertiaryContainer, fontWeight: FontWeight.w600))),
        ]),
      ),
    ]);
  }

  PidWorkRow row(PidWorkEntry entry, {bool csv = false}) {
    final mark = widget.targets.lookup(entry.anchor)!;
    final drawing = widget.targets.reader.drawing;
    final point = _workRegion(mark).center;
    final info = mark.part?.info;
    final turns = widget.targets.reader.turns % 4;
    final zone = _sheetPlace(point, drawing, widget.pl, turns: turns);
    final pos = _viewPoint(Offset(point.dx / drawing.width, point.dy / drawing.height),
        const Size(1, 1), turns);
    final x = percent(100 * pos.dx);
    final y = percent(100 * pos.dy);
    final rotation = switch (turns) {
      1 => tr('90° w prawo', '90° clockwise'),
      2 => '180°',
      3 => tr('90° w lewo', '90° counterclockwise'),
      _ => '',
    };
    final part = mark.part;
    final flow = info?.flowMark;
    final title = [
      _workTitle(mark, widget.pl),
      if (csv && widget.log.previousReading(part)) previousWarning,
      if (flow?.source == PidFlowSource.unreadable)
        tr('Kierunek nieustalony', 'Direction unknown')
      else if (part != null && flow != null && flow.source == PidFlowSource.user)
        '${tr('Kierunek na arkuszu', 'Direction on sheet')} · ${flow.direction(Offset(part.x1,part.y1), Offset(part.x2,part.y2), widget.pl, turns: turns)} (${tr('wpis użytkownika','user entry')})',
    ].join(' · ');
    final uncertain = info?.needsReview == true;
    return (
      title: uncertain
          ? '$title · ${tr('do sprawdzenia', 'needs review')}'
          : title,
      place: [
        '$zone · X\u00a0$x% · Y\u00a0$y%',
        if (rotation.isNotEmpty) "${tr('Obrót widoku', 'View rotation')} $rotation",
      ].join(' · '),
      status: entry.state.label(widget.pl),
      fluid: info == null || info.pipeFluidCode.isEmpty ? '' :
          info.pipeReference != null ? info.pipeFluidCode :
          '${info.pipeFluidCode} (${info.fluidSource(widget.pl)})',
      note: includeNotes.contains(entry.anchor) ? entry.memo : '',
    );
  }

  void toggle(PidWorkEntry entry, bool? enabled) {
    setState(() {
      if (enabled == true) {
        selected.add(entry.anchor);
      } else {
        selected.remove(entry.anchor);
        includeNotes.remove(entry.anchor);
      }
    });
  }

  Future<void> save(List<PidWorkEntry> entries) async {
    if (busy || !preview || entries.isEmpty) return;
    setState(() {
      busy = true;
      error = null;
    });
    final reader = widget.targets.reader;
    final expected = <String, ({int revision, String signature})>{};
    for (final entry in entries) {
      final mark = widget.targets.lookup(entry.anchor)!;
      expected[entry.anchor] = (
        revision: entry.revision,
        signature: mark.part == null
            ? mark.note!.text.trim()
            : PidWorkLog.partSignature(mark.part!)
      );
    }
    try {
      final saved = await savePidWorkCsv(entries.map((e) => row(e, csv: true)).toList(),
          polish: widget.pl,
          current: () => mounted && widget.current(),
          verify: () => widget.log.checkExport(
              expected, reader.drawing.width, reader.drawing.height));
      if (!mounted) return;
      if (!widget.current()) throw const PidWorkConflict();
      if (saved) {
        Navigator.pop(context, _ExportResult.saved);
      } else {
        setState(() => busy = false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        stale = e is PidWorkConflict;
        error = stale
            ? tr('Dane się zmieniły. Otwórz ponownie rysunek i sprawdź wpisy.',
                'Data changed. Reopen the drawing and check the entries.')
            : tr('Nie udało się zapisać CSV. Spróbuj ponownie.',
                'Could not save CSV. Try again.');
      });
    }
  }

  String placed(PidWorkRow data) {
    // At large font sizes keep both coordinates together under the zone.
    final width = math.min(720.0, MediaQuery.sizeOf(context).width);
    if (width >= 420 * MediaQuery.textScalerOf(context).scale(1)) {
      return data.place;
    }
    return data.place.replaceFirst(' · X', '\nX');
  }

  Widget option(PidWorkEntry entry) {
    final id = entry.anchor;
    final active = selected.contains(id);
    final valid = eligible.contains(id);
    final data = valid ? row(entry) : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CheckboxListTile(
        key: ValueKey(('pid-export-row', id)),
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: EdgeInsets.zero,
        title: data == null ? Text(entry.label) : itemTitle(entry, data.title),
        subtitle: Text(data == null
            ? tr('Brak pewnego położenia. Pominięto wpis.',
                'Location unconfirmed. Entry excluded.')
            : '${data.status} · ${placed(data)}'),
        value: active,
        onChanged: valid ? (value) => toggle(entry, value) : null,
      ),
      if (active && entry.memo.isNotEmpty)
        CheckboxListTile(
          key: ValueKey(('pid-export-note', id)),
          contentPadding: const EdgeInsets.only(left: 18),
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(tr('Dołącz notatkę', 'Include note')),
          subtitle:
              Text(entry.memo, maxLines: 3, overflow: TextOverflow.ellipsis),
          value: includeNotes.contains(id),
          onChanged: (enabled) => setState(() {
            if (enabled == true) {
              includeNotes.add(id);
            } else {
              includeNotes.remove(id);
            }
          }),
        ),
      const Divider(),
    ]);
  }

  Widget summary(PidWorkEntry entry) {
    final data = row(entry);
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          itemTitle(entry, data.title, style: Theme.of(context).textTheme.titleMedium),
          Text(placed(data)),
          Text(data.status),
          if (data.fluid.isNotEmpty)
            Text('${tr('Kod medium', 'Fluid code')} · ${data.fluid}'),
          if (data.note.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(tr('Notatka', 'Note'),
                style: Theme.of(context).textTheme.labelLarge),
            Text(data.note.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ')),
          ],
          const Divider(),
        ]));
  }

  void back() {
    if (busy) return;
    if (stale) {
      Navigator.pop(context, _ExportResult.refresh);
      return;
    }
    if (preview) {
      setState(() {
        preview = false;
        error = null;
      });
      return;
    }
    Navigator.pop(context);
  }

  Widget header(int count) {
    final all = selected.length == eligible.length && eligible.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      Text(
          preview
              ? tr('Pozycje · $count   Notatki · ${includeNotes.length}',
                  'Items · $count   Notes · ${includeNotes.length}')
              : tr('Wybierz pozycje', 'Select items'),
          style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4),
      Text(preview
          ? tr(
              'X i Y liczone od lewego górnego rogu arkusza. Plik nie zawiera zdjęcia.',
              'X and Y start at the top left of the sheet. No photo is included.')
          : tr('Notatki pozostają prywatne, chyba że je zaznaczysz.',
              'Notes stay private unless you select them.')),
      if (!preview)
        TextButton(
            onPressed: eligible.isEmpty
                ? null
                : () => setState(() {
                      if (all) {
                        selected.clear();
                        includeNotes.clear();
                      } else {
                        selected.addAll(eligible);
                      }
                    }),
            child: Text(all
                ? tr('Odznacz wszystko', 'Clear selection')
                : tr('Zaznacz wszystko', 'Select all'))),
      const Divider(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final items = preview
        ? widget.entries.where((e) => selected.contains(e.anchor)).toList()
        : widget.entries;
    final color = Theme.of(context).colorScheme;
    return PopScope(
        canPop: !busy && !preview,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) back();
        },
        child: Scaffold(
            appBar: AppBar(
                leading: IconButton(
                    onPressed: busy ? null : back,
                    icon: Icon(preview ? Icons.arrow_back : Icons.close),
                    tooltip:
                        preview ? tr('Wróć', 'Back') : tr('Zamknij', 'Close')),
                title: Text(preview
                    ? tr('Podgląd CSV', 'CSV preview')
                    : tr('Wykaz prac', 'Work report'))),
            body: SafeArea(
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: Column(children: [
                          Expanded(
                              child: ListView.builder(
                                  key: ValueKey(('pid-export-items', preview)),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16),
                                  itemCount: items.length + 1,
                                  itemBuilder: (context, index) {
                                    if (index == 0) return header(items.length);
                                    final entry = items[index - 1];
                                    return preview
                                        ? summary(entry)
                                        : option(entry);
                                  })),
                          if (error != null)
                            Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16),
                                child: Text(error!,
                                    style: TextStyle(color: color.error))),
                          Padding(
                              padding: const EdgeInsets.all(12),
                              child: SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    key: const ValueKey('pid-export-next'),
                                    onPressed: busy || selected.isEmpty
                                        ? null
                                        : stale
                                            ? back
                                            : preview
                                                ? () => save(items)
                                                : () => setState(
                                                    () => preview = true),
                                    icon: Icon(stale
                                        ? Icons.refresh
                                        : preview
                                            ? Icons.file_download_outlined
                                            : Icons.visibility_outlined),
                                    label: Text(stale
                                        ? tr('Odśwież', 'Refresh')
                                        : preview
                                            ? tr('Zapisz CSV', 'Save CSV')
                                            : tr('Podgląd · ${selected.length}',
                                                'Preview · ${selected.length}')),
                                  ))),
                        ]))))));
  }
}
