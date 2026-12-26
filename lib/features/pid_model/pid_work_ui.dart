part of 'pid_photo_reader.dart';

class _WorkTargets {
  _WorkTargets(this.reader);
  final PidPhotoReader reader;
  late final _entries = _index();
  Map<String, PhotoMark?> _index() {
    final items = <String, PhotoMark?>{};
    for (final part in reader.parts) {
      final key = PidWorkLog.partKey(part);
      // Two superimposed parts with identical geometry cannot safely share
      // completion state. Keep a former entry accessible from the list.
      items[key] = items.containsKey(key) ? null : (note: null, part: part);
    }
    for (final note in reader.notes) {
      items.putIfAbsent(
          PidWorkLog.labelKey(note), () => (note: note, part: null));
    }
    return items;
  }

  PhotoMark? lookup(String key) => _entries[key];
  String? keyOf(PhotoMark mark) {
    final key = mark.part != null
        ? PidWorkLog.partKey(mark.part!)
        : PidWorkLog.labelKey(mark.note!);
    return lookup(key) == null ? null : key;
  }
}

Rect _workRegion(PhotoMark mark) {
  final p = mark.part;
  return mark.note?.box ??
      p?.info.evidence ??
      Rect.fromPoints(Offset(p!.x1, p.y1), Offset(p.x2, p.y2)).inflate(2);
}

String _workTitle(PhotoMark mark, bool pl) {
  final info = mark.part?.info;
  if (info == null) return mark.note!.text.trim();
  if (_possibleValve(info)) return _possibleValveTitle(info, pl);
  return [
    info.noun(pl),
    if (info.tag.trim().isNotEmpty)
      info.tag
    else if (!info.routeConflict && info.route.isNotEmpty)
      info.routeLabel(pl),
    if (_searchableDn(info).isNotEmpty) 'DN\u00a0${_searchableDn(info)}',
    if (info.tag.trim().isNotEmpty)
      if (info.lineContext(info.tag, pl) case final line?) '· $line',
  ].join(' ');
}

extension on PidWorkState {
  String label(bool pl) => switch (this) {
        PidWorkState.planned => pl ? 'Do zrobienia' : 'To do',
        PidWorkState.started => pl ? 'W toku' : 'In progress',
        PidWorkState.done => pl ? 'Gotowe' : 'Done',
      };
  IconData get icon => switch (this) {
        PidWorkState.planned => Icons.radio_button_unchecked,
        PidWorkState.started => Icons.timelapse,
        PidWorkState.done => Icons.check_circle_outline,
      };
}

class _WorkButton extends StatelessWidget {
  const _WorkButton(this.entry, this.open);
  final PidWorkEntry? entry;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) {
    final saved = entry;
    if (saved == null) {
      return TextButton.icon(
          key: const ValueKey('pid-work-edit'),
          onPressed: open,
          icon: const Icon(Icons.add_task),
          label: Text(
              context.tr(pl: 'Dodaj do moich prac', en: 'Add to my work')));
    }
    return ListTile(
        key: const ValueKey('pid-work-edit'),
        contentPadding: EdgeInsets.zero,
        leading: Icon(saved.state.icon,
            color: Theme.of(context).colorScheme.primary),
        title: Text(saved.state.label(context.language == AppLanguage.pl)),
        subtitle: saved.memo.isEmpty
            ? null
            : Text(saved.memo, maxLines: 6, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.edit_outlined),
        onTap: open);
  }
}

class _WorkList extends StatelessWidget {
  const _WorkList(this.entries, this.targets, this.pl, this.export);
  final ValueChanged<List<PidWorkEntry>> export;
  final Iterable<PidWorkEntry> entries;
  final _WorkTargets targets;
  final bool pl;
  @override
  Widget build(BuildContext context) {
    final sorted = entries.toList()
      ..sort((a, b) {
        final order = a.state.index.compareTo(b.state.index);
        return order != 0 ? order : b.revision.compareTo(a.revision);
      });
    final counts = <String, int>{};
    for (final entry in sorted) {
      final mark = targets.lookup(entry.anchor);
      if (mark == null) continue;
      final title = _workTitle(mark, pl);
      counts[title] = (counts[title] ?? 0) + 1;
    }
    return SafeArea(
        child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 4, 0),
                  child: Row(children: [
                    Expanded(
                        child: Text(pl ? 'Moje prace' : 'My work',
                            style: Theme.of(context).textTheme.titleLarge)),
                    TextButton.icon(
                      key:const ValueKey('pid-work-export'),
                      onPressed:()=>export(sorted),
                      icon:const Icon(Icons.file_download_outlined),
                      label:const Text('CSV'),
                    ),
                    const CloseButton()
                  ])),
              Flexible(
                  child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: sorted.length,
                      itemBuilder: (context, index) {
                        final entry = sorted[index],
                            mark = targets.lookup(entry.anchor);
                        final title =
                            mark == null ? entry.label : _workTitle(mark, pl);
                        return ListTile(
                            key: ValueKey(('work-entry', entry.anchor)),
                            leading: Icon(entry.state.icon),
                            title: Text(title),
                            subtitle: Text(
                                [
                                  entry.state.label(pl),
                                  if (mark != null && counts[title]! > 1)
                                    _sheetPlace(_workRegion(mark).center,
                                        targets.reader.drawing, pl, turns: targets.reader.turns),
                                  if (mark == null)
                                    pl
                                        ? 'Sprawdź położenie po zmianie rysunku'
                                        : 'Check location after drawing changes',
                                  if (entry.memo.isNotEmpty) entry.memo,
                                ].join(' · '),
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis),
                            trailing: Icon(mark == null
                                ? Icons.edit_outlined
                                : Icons.my_location),
                            onTap: () => Navigator.pop(context, entry));
                      })),
            ])));
  }
}

class _WorkEditor extends StatefulWidget {
  const _WorkEditor(this.log, this.anchor, this.label, this.original);
  final PidWorkLog log;
  final String anchor, label;
  final PidWorkEntry? original;
  @override
  State<_WorkEditor> createState() => _WorkEditorState();
}

class _WorkEditorState extends State<_WorkEditor> {
  late final memo = TextEditingController(text: widget.original?.memo ?? '');
  late PidWorkState state = widget.original?.state ?? PidWorkState.planned;
  bool saving = false, conflict = false;
  String? error;
  @override
  void dispose() {
    memo.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  Future<void> save({bool remove = false}) async {
    if (saving || conflict || !widget.log.owner.isCurrent) return;
    if (remove) {
      final ok = await showOwnerBoundDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: Text(tr(
                      'Usunąć wpis z moich prac?', 'Remove this work entry?')),
                  content: Text(tr(
                      'Usuniesz notatkę i stan pracy. Rysunek pozostanie bez zmian.',
                      'This removes the note and status. The drawing stays unchanged.')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(tr('Anuluj', 'Cancel'))),
                    TextButton(
                        key: const ValueKey('pid-work-confirm'),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(tr('Usuń', 'Remove'))),
                  ]));
      if (!mounted || ok != true || !widget.log.owner.isCurrent) return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.log.write(
          widget.anchor, widget.label, remove ? null : state, memo.text,
          expected: widget.original?.revision);
      if (mounted && widget.log.owner.isCurrent) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted || !widget.log.owner.isCurrent) return;
      setState(() {
        saving = false;
        conflict = e is PidWorkConflict;
        error = conflict
            ? tr('Wpis zmienił się. Skopiuj tekst i odśwież listę.',
                'Entry changed. Copy your text and refresh the list.')
            : tr('Zapis nie powiódł się. Spróbuj ponownie.',
                'Could not save. Try again.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    return AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title:
            Text(widget.label, style: Theme.of(context).textTheme.titleLarge),
        content: SizedBox(
            width: 420,
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Prywatny wpis na tym urządzeniu',
                      'Private entry on this device')),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final item in PidWorkState.values)
                      ChoiceChip(
                          key: ValueKey('pid-work-${item.name}'),
                          label: Text(item.label(pl)),
                          selected: state == item,
                          onSelected: saving || conflict
                              ? null
                              : (_) => setState(() => state = item)),
                  ]),
                  const SizedBox(height: 12),
                  TextField(
                      key: const ValueKey('pid-work-note'),
                      controller: memo,
                      readOnly: saving || conflict,
                      minLines: 2,
                      maxLines: 5,
                      maxLength: PidWorkLog.maxLength,
                      decoration: InputDecoration(
                          labelText: tr('Notatka', 'Note'),
                          alignLabelWithHint: true,
                          border: const OutlineInputBorder())),
                  if (error != null)
                    Text(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  if (widget.original != null && !conflict)
                    TextButton.icon(
                        key: const ValueKey('pid-work-remove'),
                        onPressed: saving ? null : () => save(remove: true),
                        icon: const Icon(Icons.delete_outline),
                        label: Text(tr('Usuń wpis', 'Remove entry'))),
                ])),
        actions: [
          if (!conflict)
            TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: Text(tr('Anuluj', 'Cancel'))),
          FilledButton(
              key: const ValueKey('pid-work-save'),
              onPressed: saving
                  ? null
                  : conflict
                      ? () => Navigator.pop(context, true)
                      : () => save(),
              child: Text(
                  conflict ? tr('Odśwież', 'Refresh') : tr('Zapisz', 'Save'))),
        ]);
  }
}
