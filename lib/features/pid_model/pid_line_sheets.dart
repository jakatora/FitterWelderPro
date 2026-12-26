import 'dart:convert';
import 'dart:typed_data';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../../database/local_record_owner.dart';
import '../../i18n/app_language.dart';
import '../../widgets/account_session_popup.dart';
import '../../widgets/workshop_app_bar.dart';
import 'pid_info.dart';
import 'pid_location.dart';
import 'pid_project.dart';
import 'pid_reader.dart';
import 'pid_saved_drawings.dart' show pidDisplayName;
import 'pid_sheet_code.dart';

typedef _Hit = ({int index, int ordinal, PipeTrace pipe});
typedef _Sheet = ({
  String id,
  String file,
  String? title,
  int width,
  int height,
  int turns,
  int? updated,
  List<_Hit> hits
});

/// A line number is a search key only. Never extend the path or copy a
/// direction from a different drawing. DEXPI connectors have a separate reader.
class PidLineSheets extends StatefulWidget {
  const PidLineSheets(
      {super.key,
      required this.sourceId,
      required this.owner,
      required this.pipe});
  final String sourceId;
  final LocalRecordOwner owner;
  final PipeTrace pipe;

  static String? number(PipeTrace p) {
    final i = p.info;
    final n = i.route.trim().toUpperCase();
    if (i.kind != PidKind.pipe ||
        p.length <= 0 ||
        i.routeConflict ||
        i.localRoute ||
        n.isEmpty ||
        RegExp(r'^L-\d+$|^DN\s*\d+$').hasMatch(n) ||
        n.contains('?') ||
        !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(n)) {
      return null;
    }
    return n;
  }

  @override
  State<PidLineSheets> createState() => _PidLineSheetsState();
}

class _PidLineSheetsState extends State<PidLineSheets> {
  LocalRecordOwner get owner => widget.owner;
  bool get active => mounted && owner.isCurrent;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  final results = <_Sheet>[];
  int skipped = 0, checked = 0;
  bool busy = true, failed = false, opening = false;
  String? errorKey;

  @override
  void initState() {
    super.initState();
    _search();
  }

  // A regular project open can trigger migrations and OCR. Read geometry
  // only, in chunks small enough for Android's cursor window.
  Future<_Sheet> _read(String id) async {
    owner.requireCurrent();
    final store = await PidStore.db(owner);
    final (data, meta) = await store.transaction((tx) async {
      final buf = BytesBuilder(copy: false);
      const chunk = 512 * 1024;
      while (true) {
        owner.requireCurrent();
        final row = (await tx.rawQuery(
                'SELECT d.w,d.h,d.name,t.title,d.updated,v.turns,substr(CAST(d.parts AS BLOB),?,?) piece '
                'FROM drawings d LEFT JOIN personal_titles t ON t.drawing=d.id '
                'LEFT JOIN personal_views v ON v.drawing=d.id WHERE d.id=? AND d.origin<>?',
                [buf.length + 1, chunk, id, 'dexpi']))
            .single;
        final piece = row['piece'] as Uint8List;
        buf.add(piece);
        if (buf.length > 32 * 1024 * 1024) {
          throw const FormatException('geometry size');
        }
        if (piece.length < chunk) return (buf.takeBytes(), row);
      }
    });
    owner.requireCurrent();
    final width = meta['w'] as int, height = meta['h'] as int;
    if (width <= 0 || height <= 0) throw const FormatException('page');
    final target = PidLineSheets.number(widget.pipe);
    final hits = <_Hit>[];
    final items = jsonDecode(utf8.decode(data)) as List;
    for (final (index, item) in items.indexed) {
      if (item is! Map ||
          item['route']?.toString().trim().toUpperCase() != target ||
          item['kind'] != PidKind.pipe.name) {
        continue;
      }
      final pipe = PipeTrace.read(item);
      if (PidLineSheets.number(pipe) != target) continue;
      if (pipe.x1 < 0 ||
          pipe.x2 < 0 ||
          pipe.y1 < 0 ||
          pipe.y2 < 0 ||
          pipe.x1 > width ||
          pipe.x2 > width ||
          pipe.y1 > height ||
          pipe.y2 > height) {
        throw const FormatException('outside');
      }
      hits.add((index: index, ordinal: hits.length + 1, pipe: pipe));
    }
    return (
      id: id,
      file: meta['name'] as String,
      title: meta['title'] as String?,
      width: width,
      height: height,
      turns: (meta['turns'] as int? ?? 0) % 4,
      updated: meta['updated'] as int?,
      hits: hits
    );
  }

  Future<void> _search() async {
    setState(() {
      results.clear();
      skipped = 0;
      checked = 0;
      busy = true;
      failed = false;
      errorKey = null;
    });
    try {
      if (PidLineSheets.number(widget.pipe) == null) return;
      for (final row in await PidStore.recent(owner)) {
        if (!active) return;
        final id = row['id'] as String;
        if (id == widget.sourceId ||
            row['origin'] == 'dexpi' ||
            row['origin'] == 'register') {
          continue;
        }
        try {
          final sheet = await _read(id);
          if (!active) return;
          checked++;
          if (sheet.hits.isNotEmpty) results.add(sheet);
        } catch (_) {
          if (!active) return;
          skipped++;
        }
      }
    } catch (_) {
      failed = true;
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  String _name(_Sheet sheet) =>
      pidDisplayName(context, sheet.file, sheet.title);
  String _key(_Sheet sheet, _Hit hit) => 'line-${sheet.id}-${hit.index}';

  Future<void> _show(_Sheet sheet, _Hit hit) async {
    if (opening || !active) return;
    setState(() {
      opening = true;
      errorKey = null;
    });
    try {
      final (bytes, turns) = await PidStore.comparisonImage(sheet.id, owner);
      if (!active) return;
      final current = await _read(sheet.id);
      final fresh = current.hits.singleWhere((h) => h.index == hit.index);
      if (current.turns != turns ||
          current.turns != sheet.turns ||
          current.updated != sheet.updated ||
          current.hits.length != sheet.hits.length ||
          fresh.ordinal != hit.ordinal ||
          current.width != sheet.width ||
          current.height != sheet.height ||
          current.file != sheet.file ||
          current.title != sheet.title ||
          jsonEncode(fresh.pipe.toJson()) != jsonEncode(hit.pipe.toJson())) {
        throw StateError('stale');
      }
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      ui.ImageDescriptor? descriptor;
      ui.Codec? codec;
      try {
        descriptor = await ui.ImageDescriptor.encoded(buffer);
        if (descriptor.width * descriptor.height > 16000000 ||
            (descriptor.width *
                            sheet.height /
                            (descriptor.height * sheet.width) -
                        1)
                    .abs() >
                .02) {
          throw const FormatException('image');
        }
        codec = await descriptor.instantiateCodec(targetWidth: 64);
        (await codec.getNextFrame()).image.dispose();
      } finally {
        codec?.dispose();
        descriptor?.dispose();
        buffer.dispose();
      }
      if (!mounted || !owner.isCurrent) return;
      setState(() => opening = false);
      await _browse(current, fresh, bytes);
    } catch (_) {
      if (active) errorKey = _key(sheet, hit);
    } finally {
      if (active) setState(() => opening = false);
    }
  }

  // Page through one snapshot only. Recheck the drawing before switching
  // without fetching its image or reparsing a large geometry blob on each tap.
  Future<bool> _stillCurrent(_Sheet sheet) async {
    final db = await PidStore.db(owner);
    final row = (await db.rawQuery(
            'SELECT d.updated, d.name, t.title, v.turns FROM drawings d '
            'LEFT JOIN personal_titles t ON t.drawing=d.id '
            'LEFT JOIN personal_views v ON v.drawing=d.id WHERE d.id=?',
            [sheet.id]))
        .single;
    return row['updated'] == sheet.updated &&
        row['name'] == sheet.file &&
        row['title'] == sheet.title &&
        ((row['turns'] as int? ?? 0) % 4) == sheet.turns;
  }

  Future<void> _browse(_Sheet sheet, _Hit start, Uint8List bytes) async {
    var index = start.ordinal - 1;
    var changing = false;
    final count = sheet.hits.length;
    final stale = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (_) => StatefulBuilder(builder: (dialog, refresh) {
              Future<void> move(int next) async {
                if (changing || !active || next < 0 || next >= count) return;
                refresh(() => changing = true);
                bool valid;
                try {
                  valid = await _stillCurrent(sheet);
                } catch (_) {
                  valid = false;
                }
                if (!active || !dialog.mounted) return;
                if (!valid) {
                  final route = ModalRoute.of(dialog);
                  if (route != null && route.isActive) {
                    Navigator.of(dialog).removeRoute(route, true);
                  }
                  return;
                }
                refresh(() {
                  index = next;
                  changing = false;
                });
              }

              final selected = sheet.hits[index];
              final p = selected.pipe;
              final style = Theme.of(dialog).textTheme;
              return PidPartLocation(
                  drawing: PidDrawing(sheet.width, sheet.height, bytes, [p]),
                  region:
                      Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2))
                          .inflate(5),
                  title: _name(sheet),
                  turns: sheet.turns,
                  zoomOnOpen: true,
                  area: true,
                  minVisibleSpan: count == 1
                      ? 176
                      : math.min(
                          176.0, math.min(sheet.width, sheet.height) * .5),
                  footer: SafeArea(
                      child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: count == 1 ? 1 : null,
                          child: SingleChildScrollView(
                              key: ValueKey(selected.index),
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (count > 1) ...[
                                      Row(children: [
                                        IconButton.filledTonal(
                                            key: const Key('line-hit-prev'),
                                            tooltip: tr('Poprzedni wynik',
                                                'Previous match'),
                                            onPressed: changing || index == 0
                                                ? null
                                                : () => move(index - 1),
                                            icon:
                                                const Icon(Icons.chevron_left)),
                                        Expanded(
                                            child: Semantics(
                                                liveRegion: true,
                                                child: Text(
                                                    tr('Wynik ${index + 1} z $count',
                                                        'Match ${index + 1} of $count'),
                                                    textAlign: TextAlign.center,
                                                    style: style.titleMedium))),
                                        IconButton.filledTonal(
                                            key: const Key('line-hit-next'),
                                            tooltip: tr(
                                                'Następny wynik', 'Next match'),
                                            onPressed:
                                                changing || index + 1 >= count
                                                    ? null
                                                    : () => move(index + 1),
                                            icon:
                                                const Icon(Icons.chevron_right))
                                      ]),
                                      const SizedBox(height: 8),
                                    ],
                                    Text(p.info.route,
                                        style: style.titleMedium),
                                    Text(_details(p.info)),
                                    _check(p.info,
                                        position: count > 1
                                            ? _where(sheet, selected,
                                                number: false)
                                            : null),
                                    const SizedBox(height: 6),
                                    Text(
                                        '${tr('Kod w aplikacji', 'App code')} #${pidArchiveCode(sheet.id)}',
                                        style: style.bodySmall),
                                    if (count > 1)
                                      Text(
                                          tr('Kolejność wyników nie wskazuje kierunku przepływu.',
                                              'Match order does not indicate flow direction.'),
                                          style: style.bodySmall),
                                    const SizedBox(height: 8),
                                    Text(tr(
                                        'Porównaj numery odsyłaczy i arkuszy. TO oznacza „do”, FROM oznacza „z”. Sprawdź legendę projektu.',
                                        'Compare connector and drawing numbers. Look for a TO and FROM pair and check the project legend.')),
                                  ])))));
            }));
    if (stale == true) throw StateError('stale');
  }

  String _details(PidInfo info) => [
        if (info.dn.isNotEmpty && info.dnOrigin != 'conflict')
          'DN ${info.dn}'
        else
          'DN ?',
        '${tr("Medium", "Fluid")} · ${info.pipeFluidCode.isEmpty ? "?" : info.pipeFluidCode}',
        if (info.needsReview) tr('Do sprawdzenia', 'Unverified'),
      ].join('   ');
  Widget _check(PidInfo other, {String? position}) {
    final source = widget.pipe.info;
    final issues = [
      if (other.dnOrigin == 'conflict' || source.dnOrigin == 'conflict')
        tr('Sprzeczne DN', 'Conflicting DN')
      else if (other.dn.isNotEmpty &&
          source.dn.isNotEmpty &&
          other.dn != source.dn)
        tr('Różne DN', 'Different DN'),
      if (other.pipeFluidCode.isNotEmpty &&
          source.pipeFluidCode.isNotEmpty &&
          other.pipeFluidCode != source.pipeFluidCode)
        tr('Różne kody medium', 'Different fluid codes'),
    ];
    if (issues.isEmpty) {
      return Text(position ?? tr('Porównaj odsyłacze', 'Compare connectors'));
    }
    return Text(issues.join(' · '),
        style: TextStyle(
            color: Theme.of(context).colorScheme.error,
            fontWeight: FontWeight.w600));
  }

  @override
  Widget build(BuildContext context) {
    final entries = [
      for (final sheet in results)
        for (final hit in sheet.hits) (sheet, hit)
    ];
    return Scaffold(
        appBar: workshopAppBar(context,
            leading: const BackButton(),
            title: Text(tr('Inne arkusze', 'Other sheets'))),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                        itemCount: entries.length + 1,
                        itemBuilder: (_, index) {
                          if (index == 0) return _intro(entries.length);
                          final (sheet, hit) = entries[index - 1];
                          return _item(sheet, hit);
                        })))));
  }

  Widget _intro(int count) {
    final theme = Theme.of(context);
    final style = theme.textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(widget.pipe.info.route, style: style.titleLarge),
      Text(_details(widget.pipe.info), style: style.titleMedium),
      const SizedBox(height: 10),
      Text(tr(
          'Przy końcu rury szukaj odsyłacza z numerem drugiego arkusza. Porównaj oba odsyłacze i rewizje. Sam numer linii nie potwierdza połączenia.',
          'Look for the other sheet number at the pipe end. Compare both connectors and check revisions. A line number alone does not prove a connection.')),
      const SizedBox(height: 12),
      if (busy || opening) const LinearProgressIndicator(),
      if (!busy) ...[
        if (failed || skipped > 0) ...[
          Text(
              failed
                  ? tr('Nie udało się odczytać listy arkuszy.',
                      'Could not read the sheet list.')
                  : tr('Pominięte arkusze · $skipped',
                      'Skipped sheets · $skipped'),
              style: TextStyle(color: theme.colorScheme.error)),
          TextButton(
              onPressed: opening ? null : _search,
              child: Text(tr('Spróbuj ponownie', 'Retry'))),
        ],
        if (!failed && checked > 0)
          Text(
              tr('Sprawdzone arkusze · $checked   Odcinki · $count',
                  'Sheets checked · $checked   Sections · $count'),
              style: style.titleSmall),
        if (!failed && checked == 0 && skipped == 0)
          Text(
              tr('Brakuje drugiego arkusza. Wróć do czytnika i dodaj zdjęcie lub stronę PDF z dalszym przebiegiem rury.',
                  'No other sheets yet. Return to the reader and add a photo or PDF page showing the rest of the line.'),
              style: style.titleMedium),
        if (count == 0 && !failed && checked > 0)
          Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(tr(
                  'Brak takiego numeru w odczytanych rurach na innych zdjęciach i stronach PDF. Sprawdź zapis numeru i dodaj brakujący arkusz w czytniku.',
                  'No matching pipe number was read on other photos or PDF pages. Check the number and add any missing sheet in the reader.'))),
      ],
    ]);
  }

  // Location on this sheet after rotation, independent of flow and pipe order.
  String _where(_Sheet sheet, _Hit hit, {bool number = true}) {
    final p = hit.pipe;
    var x = (p.x1 + p.x2) / (2 * sheet.width),
        y = (p.y1 + p.y2) / (2 * sheet.height);
    var w = (p.x2 - p.x1).abs(), h = (p.y2 - p.y1).abs();
    for (var i = 0; i < sheet.turns; i++) {
      (x, y) = (1 - y, x);
      (w, h) = (h, w);
    }
    final row = y < 1 / 3
        ? tr('góra', 'top')
        : y > 2 / 3
            ? tr('dół', 'bottom')
            : tr('środek', 'middle');
    final column = x < 1 / 3
        ? tr('lewa', 'left')
        : x > 2 / 3
            ? tr('prawa', 'right')
            : '';
    final axis = w > h * 2.4
        ? tr('poziomy', 'horizontal')
        : h > w * 2.4
            ? tr('pionowy', 'vertical')
            : tr('ukośny', 'diagonal');
    return [
      if (number) '${hit.ordinal}/${sheet.hits.length}',
      row,
      if (column.isNotEmpty) column,
      axis
    ].join(' · ');
  }

  Widget _item(_Sheet sheet, _Hit hit) {
    final theme = Theme.of(context);
    final style = theme.textTheme;

    final key = _key(sheet, hit);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (hit == sheet.hits.first) ...[
        const Divider(height: 24),
        Text(_name(sheet), style: style.titleMedium),
        Text(
            '${tr('Kod w aplikacji', 'App code')} #${pidArchiveCode(sheet.id)}',
            style: style.bodySmall),
      ],
      const SizedBox(height: 8),
      Material(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
              key: ValueKey(key),
              borderRadius: BorderRadius.circular(14),
              onTap: opening ? null : () => _show(sheet, hit),
              child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(children: [
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          if (sheet.hits.length > 1)
                            Text(_where(sheet, hit), style: style.labelLarge),
                          Text(_details(hit.pipe.info),
                              style: style.titleSmall),
                          _check(hit.pipe.info),
                          const SizedBox(height: 6),
                          Text(tr('Pokaż na rysunku', 'Show on drawing'),
                              style: style.labelLarge
                                  ?.copyWith(color: theme.colorScheme.primary)),
                        ])),
                    const Icon(Icons.zoom_in),
                  ])))),
      if (errorKey == key)
        Text(
            tr('Arkusz zmienił się lub jest nieczytelny. Wyszukaj ponownie.',
                'Sheet changed or unreadable. Search again.'),
            key: const Key('line-sheet-error'),
            style: TextStyle(color: theme.colorScheme.error)),
      if (errorKey == key)
        TextButton(
            onPressed: _search,
            child: Text(tr('Odśwież wyniki', 'Refresh results'))),
    ]);
  }
}
