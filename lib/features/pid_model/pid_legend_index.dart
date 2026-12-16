import '../../widgets/workshop_app_bar.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../i18n/app_language.dart';
import 'pid_info.dart';
import 'pid_legend_cells.dart';
import 'pid_legend_reading.dart';
import '../../widgets/account_session_popup.dart';
import 'pid_project.dart' show readLegendCaptions;

typedef LegendValveChoice = ({String original, ValveType type});

const _reviewedPhotos = {
  'db78c25a9920203c1a324f2127e1680b3f7042383d612acbc91124ce35525a94',
  // JPEG stored by PidDetailPhoto, using the same unrotated pixels.
  '74ea742e1729e349e503f3aefa3afadecd6d5568c3f372b579cb2a068e54b0ee',
};

String _foldLegend(String s) => s
    .toLowerCase()
    .replaceAll('ß', 'ss')
    .replaceAll('ä', 'a')
    .replaceAll('ü', 'u')
    .replaceAll('ö', 'o')
    .replaceAll('ł', 'l')
    .replaceAll('ś', 's')
    .replaceAll('ć', 'c')
    .replaceAll('ó', 'o')
    .replaceAll('ą', 'a')
    .replaceAll('ę', 'e')
    .replaceAll('ż', 'z')
    .replaceAll('ź', 'z')
    .replaceAll('ń', 'n')
    .replaceAll(RegExp(r'[^a-z0-9]'), '');

typedef _Selection = ({String label, LegendValveChoice? choice});

class _Entry {
  _Entry(this.cell, List<String> words, {bool verified = false})
      : source = LegendReading(words, reviewed: verified);
  final PidLegendCell cell;
  final LegendReading source;
  String? manual;
  LegendReading get reading =>
      manual == null ? source : LegendReading([manual!]);
}

class PidLegendIndex extends StatefulWidget {
  const PidLegendIndex(
      {super.key,
      required this.bytes,
      required this.turns,
      this.originalPreview,
      this.canIdentify = false,
      this.readText});
  final Future<List<List<String>>> Function(List<Uint8List>)? readText;
  final Uint8List bytes;
  final int turns;
  final Widget Function(BoxConstraints)? originalPreview;
  final bool canIdentify;
  @override
  State<PidLegendIndex> createState() => _PidLegendIndexState();
}

class _PidLegendIndexState extends State<PidLegendIndex> {
  late final Future<List<_Entry>> entries = read();
  final query = TextEditingController();
  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  String tr(String p, String e) => context.tr(pl: p, en: e);
  Future<List<_Entry>> read() async {
    final key = await compute(_hash, widget.bytes);
    if (_reviewedPhotos.contains(key)) {
      final schema = jsonDecode(
              await rootBundle.loadString('assets/pid/reviewed_legend.json'))
          as Map;
      final cells = await compute(readReviewedLegend,
          (widget.bytes, (schema['rows'] as List).cast<Map>()));
      return [for (final c in cells) _Entry(c, c.labels, verified: true)];
    }
    final cells =
        await compute(readPidLegendCells, (widget.bytes, widget.turns));
    // The photographed rows remain usable when local text recognition is unavailable.
    var captions = const <List<String>>[];
    if (mounted && cells.isNotEmpty) {
      try {
        final images = [for (final c in cells) c.image];
        captions = widget.readText == null
            ? await readLegendCaptions(images,
                dividers: [for (final c in cells) c.divider])
            : await widget.readText!(images);
      } on Exception {
        // Keep all printed rows available even if a local OCR worker fails.
      }
    }
    return [
      for (final (i, c) in cells.indexed)
        _Entry(c, captions.length == cells.length ? captions[i] : const [])
    ];
  }

  static String _hash(Uint8List data) => sha256.convert(data).toString();
  String section(String group) => switch (group) {
        'equipment' => tr('Urządzenia', 'Equipment'),
        'valves' => tr('Armatura', 'Valves and fittings'),
        'drives' => tr('Napędy', 'Actuators'),
        'joints' => tr('Połączenia', 'Connections'),
        'misc' => tr('Pozostałe oznaczenia', 'Other symbols'),
        _ => ''
      };
  Future<void> detail(_Entry e) async {
    FocusScope.of(context).unfocus();
    final selected = await showOwnerBoundDialog<_Selection>(
        context: context,
        builder: (_) =>
            _InspectRow(e, widget.canIdentify, widget.originalPreview));
    if (!mounted || selected == null) return;
    if (selected.choice case final choice?) {
      Navigator.pop(context, choice);
    } else {
      setState(() {
        e.manual = selected.label.isEmpty ? null : selected.label;
        query.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(tr('Symbole z legendy', 'Drawing legend symbols'))),
            body: SafeArea(
                child: FutureBuilder<List<_Entry>>(
                    future: entries,
                    builder: (ctx, snapshot) {
                      if (snapshot.hasError) {
                        return Center(
                            child: Padding(
                                padding: const EdgeInsets.all(18),
                                child: Text(tr(
                                    'Nie udało się odczytać tabeli. Otwórz zdjęcie legendy i powiększ wybrany symbol.',
                                    'The table could not be read. Open the legend photo and zoom in on the symbol.'))));
                      }
                      final rows = snapshot.data;
                      if (rows == null) {
                        return Center(
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 16),
                              Text(tr(
                                  'Odczytywanie legendy…', 'Reading legend…'))
                            ]));
                      }
                      if (rows.isEmpty) {
                        return Center(
                            child: Padding(
                                padding: const EdgeInsets.all(18),
                                child: Text(tr(
                                    'Brak czytelnych wierszy tabeli. Możesz obrócić zdjęcie lub zaznaczyć tekst na legendzie.',
                                    'No clear table rows. You can rotate the photo or select text on the legend.'))));
                      }
                      final q = _foldLegend(query.text);
                      final filtered = rows
                          .where((r) =>
                              q.isEmpty ||
                              [
                                ...r.reading.searchTerms,
                                ...r.source.words,
                                r.reading.title(pl),
                                section(r.cell.group)
                              ].any((s) => _foldLegend(s).contains(q)))
                          .toList();
                      return Center(
                          child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 720),
                              child: Column(children: [
                                Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 12, 16, 8),
                                    child: TextField(
                                        controller: query,
                                        key: const Key('legend-search'),
                                        onChanged: (_) => setState(() {}),
                                        decoration: InputDecoration(
                                            prefixIcon:
                                                const Icon(Icons.search),
                                            suffixIcon: query.text.isEmpty
                                                ? null
                                                : IconButton(
                                                    tooltip:
                                                        tr('Wyczyść', 'Clear'),
                                                    icon:
                                                        const Icon(Icons.close),
                                                    onPressed: () =>
                                                        setState(query.clear)),
                                            labelText: tr('Szukaj w legendzie',
                                                'Search legend')))),
                                if (filtered.isEmpty)
                                  Expanded(
                                      child: Center(
                                          child: Text(tr(
                                              'Brak pasujących pozycji',
                                              'No matching entries'))))
                                else
                                  Expanded(
                                      child: ListView.builder(
                                          itemCount: filtered.length,
                                          itemBuilder: (_, i) {
                                            final e = filtered[i],
                                                reading = e.reading,
                                                t = reading.title(pl),
                                                group = e.cell.group;
                                            return Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.stretch,
                                                children: [
                                                  if (group.isNotEmpty &&
                                                      (i == 0 ||
                                                          group !=
                                                              filtered[i - 1]
                                                                  .cell
                                                                  .group))
                                                    Padding(
                                                        padding:
                                                            const EdgeInsets
                                                                .fromLTRB(
                                                                16, 14, 16, 6),
                                                        child: Text(
                                                            section(group),
                                                            style: Theme.of(ctx)
                                                                .textTheme
                                                                .titleMedium)),
                                                  ListTile(
                                                      key: ValueKey(
                                                          'legend-row-${rows.indexOf(e)}'),
                                                      contentPadding:
                                                          const EdgeInsets.symmetric(
                                                              horizontal: 12,
                                                              vertical: 6),
                                                      leading: SizedBox(
                                                          width: 80,
                                                          height: 52,
                                                          child: ClipRRect(
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                      5),
                                                              child: ColoredBox(
                                                                  color: const Color(
                                                                      0xffdee0e3),
                                                                  child: Image.memory(
                                                                      e.cell
                                                                          .symbol,
                                                                      fit: BoxFit
                                                                          .contain,
                                                                      filterQuality:
                                                                          FilterQuality
                                                                              .medium)))),
                                                      title: Text(t.isNotEmpty
                                                          ? t
                                                          : reading.conflicting
                                                              ? tr('Różne odczyty', 'Conflicting readings')
                                                              : reading.original.isEmpty
                                                                  ? tr('Wiersz legendy', 'Printed legend row')
                                                                  : reading.original),
                                                      subtitle: e.manual != null
                                                          ? Text(tr('Wpisano ręcznie', 'Entered manually'))
                                                          : reading.conflicting || !reading.exact && !reading.reviewed
                                                              ? Text(tr('Sprawdź na zdjęciu', 'Check photo'))
                                                              : t.isNotEmpty && reading.original != t
                                                                  ? Text(reading.original)
                                                                  : null,
                                                      trailing: const Icon(Icons.chevron_right),
                                                      onTap: () => detail(e)),
                                                  const Divider(height: 1)
                                                ]);
                                          }))
                              ])));
                    }))));
  }
}

/// The meanings explain alternative readings, never a choice of valve.
/// To proceed, the fitter must still compare the row and enter its caption.
class _ConflictingCaptions extends StatelessWidget {
  const _ConflictingCaptions(this.words, this.pl);
  final List<String> words;
  final bool pl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      key: const Key('legend-alternatives'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.colorScheme.surfaceContainerLow,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(context.tr(pl: 'Możliwe odczyty', en: 'Possible readings'),
              style: theme.textTheme.titleSmall),
          for (final (i, word) in words.indexed) ...[
            if (i == 0)
              const SizedBox(height: 8)
            else
              const Divider(height: 20),
            SelectableText(word, style: theme.textTheme.bodyLarge),
            Builder(builder: (context) {
              final meaning = LegendReading([word]).title(pl);
              if (meaning == word) return const SizedBox.shrink();
              return Text(
                  meaning.isEmpty
                      ? context.tr(
                          pl: 'Brak dokładnego dopasowania',
                          en: 'No exact match')
                      : meaning,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant));
            }),
          ]
        ]),
      ),
    );
  }
}

class _InspectRow extends StatefulWidget {
  const _InspectRow(this.row, this.canIdentify, this.preview);
  final _Entry row;
  final bool canIdentify;
  final Widget Function(BoxConstraints)? preview;
  @override
  State<_InspectRow> createState() => _InspectRowState();
}

class _InspectRowState extends State<_InspectRow> {
  late final input = TextEditingController(text: widget.row.manual);
  bool zoom = false;
  final photoKey = GlobalKey();

  void toggleZoom() {
    FocusScope.of(context).unfocus();
    setState(() => zoom = !zoom);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final photo = photoKey.currentContext;
      if (photo != null) {
        Scrollable.ensureVisible(photo,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
      }
    });
  }
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  Widget build(BuildContext context) {
    final e = widget.row;
    final style = Theme.of(context).textTheme;
    final pl = context.language == AppLanguage.pl;
    final source = e.source;
    final typed = input.text.trim();
    final current = typed.isEmpty ? source : LegendReading([typed]);
    final title = current.title(pl);
    final confirmed = current.valve;
    final printed = Image.memory(e.cell.image,
        fit: BoxFit.contain,
        width: double.infinity,
        semanticLabel: tr('Wiersz legendy', 'Printed legend row'));
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(tr('Sprawdź symbol', 'Check symbol'))),
            body: SafeArea(
                child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 620),
                        child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (widget.preview case final preview?) ...[
                                    Text(
                                        tr('Symbol na schemacie',
                                            'Symbol on drawing'),
                                        style: style.titleSmall),
                                    SizedBox(
                                        height: 100,
                                        child: LayoutBuilder(
                                            builder: (_, bounds) =>
                                                preview(bounds))),
                                    const SizedBox(height: 12)
                                  ],
                                  Text(
                                      tr('Wiersz legendy',
                                          'Printed legend row'),
                                      style: style.titleSmall),
                                  const SizedBox(height: 6),
                                  Material(
                                      key: photoKey,
                                      color: Colors.white,
                                      clipBehavior: Clip.antiAlias,
                                      borderRadius: BorderRadius.circular(10),
                                      child: SizedBox(
                                          height: zoom ? 210 : 108,
                                          child: InteractiveViewer(
                                              key: ValueKey(zoom),
                                              maxScale: 8,
                                              child: zoom
                                                  ? Image.memory(e.cell.symbol,
                                                      semanticLabel: tr(
                                                          'Symbol z legendy',
                                                          'Legend symbol'),
                                                      height: 204,
                                                      fit: BoxFit.contain)
                                                  : printed))),
                                  Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                          key: const Key('legend-enlarge'),
                                          icon: Icon(zoom
                                              ? Icons.zoom_out
                                              : Icons.zoom_in),
                                          onPressed: toggleZoom,
                                          label: Text(zoom
                                              ? tr('Cały wiersz', 'Fit row')
                                              : tr('Powiększ symbol',
                                                  'Enlarge symbol')))),
                                  if (source.conflicting)
                                    _ConflictingCaptions(source.words, pl)
                                  else if (source.original.isNotEmpty)
                                    SelectableText(source.original,
                                        style: style.bodyLarge),
                                  if (!source.reviewed) ...[
                                    const SizedBox(height: 8),
                                    Text(source.conflicting
                                        ? tr(
                                            'Odczyty się różnią. Przepisz nazwę z legendy, aby sprawdzić symbol.',
                                            'The readings disagree. Type the printed name to check the symbol.')
                                        : !source.exact
                                            ? tr(
                                                'Nie udało się potwierdzić nazwy. Przepisz ją z legendy.',
                                                'Name not recognized. Type the caption from the legend.')
                                            : tr(
                                                'Porównaj odczyt z wydrukiem. W razie potrzeby popraw nazwę.',
                                                'Check against the printed row. Correct the caption if necessary.')),
                                    const SizedBox(height: 16),
                                    TextField(
                                        key: const Key('legend-caption'),
                                        controller: input,
                                        maxLength: 170,
                                        maxLines: 2,
                                        minLines: 1,
                                        autocorrect: false,
                                        enableSuggestions: false,
                                        onChanged: (_) => setState(() {}),
                                        decoration: InputDecoration(
                                            labelText: tr('Nazwa z legendy',
                                                'Printed name'),
                                            counterText: '',
                                            suffixIcon: input.text.isEmpty
                                                ? null
                                                : IconButton(
                                                    tooltip:
                                                        tr('Wyczyść', 'Clear'),
                                                    icon:
                                                        const Icon(Icons.close),
                                                    onPressed: () => setState(
                                                        input.clear)))),
                                  ],
                                  const SizedBox(height: 14),
                                  if (title.isNotEmpty)
                                    Text(title,
                                        key: const Key("legend-meaning"),
                                        style: style.titleLarge)
                                  else if (typed.isNotEmpty)
                                    Text(tr(
                                        'Brak dokładnego dopasowania w słowniku.',
                                        'No exact dictionary match.')),
                                  if (typed.isNotEmpty || e.manual != null) ...[
                                    const SizedBox(height: 10),
                                    Text(
                                        widget.canIdentify && confirmed != null
                                            ? tr('Na liście zmiana jest tymczasowa. Typ zaworu zapiszesz po porównaniu.',
                                                'The list is temporary. You can save the valve type after comparing.')
                                            : tr('Poprawka będzie widoczna do zamknięcia listy. Zdjęcie pozostaje bez zmian.',
                                                'The correction lasts until you close the list. The photo stays unchanged.'),
                                        style: style.bodySmall),
                                    OutlinedButton(
                                        key: const Key('legend-apply-caption'),
                                        onPressed: () =>
                                            Navigator.pop<_Selection>(context,
                                                (label: typed, choice: null)),
                                        child: Text(typed.isEmpty
                                            ? tr('Przywróć odczyt',
                                                'Restore reading')
                                            : tr('Pokaż na liście',
                                                'Show in list'))),
                                  ],
                                  if (widget.canIdentify &&
                                      confirmed != null) ...[
                                    const SizedBox(height: 12),
                                    FilledButton(
                                        key: const Key('legend-use'),
                                        onPressed: () =>
                                            Navigator.pop<_Selection>(context, (
                                              label: typed,
                                              choice: (
                                                original: current.original,
                                                type: confirmed
                                              )
                                            )),
                                        child: Text(tr('Porównaj z zaworem',
                                            'Compare with valve')))
                                  ]
                                ])))))));
  }
}
