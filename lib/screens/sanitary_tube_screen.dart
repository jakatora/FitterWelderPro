import 'package:flutter/material.dart';

import '../data/sanitary_tube.dart';
import '../domain/fitter/size_query.dart';
import '../i18n/app_language.dart';
import '../utils/clipboard_helper.dart';
import '../widgets/number_field.dart';
import '../widgets/fitter_size_sheet.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

void _showSourceInfo(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(context.tr(
          pl: 'Wymiary i obliczenia', en: 'Dimensions and calculations')),
      content: Text(context.tr(
        pl: 'ASME BPE 2024 · DT-4-1\nRozmiar w calach oznacza średnicę zewnętrzną. Zakres od 1/4" do 6".\n\n'
            'DIN 11850 · seria 2\nDN10–DN150. DN to rozmiar nominalny. Przykładowo DN50 ma średnicę zewnętrzną 53 mm.\n\n'
            'OD, ścianka t i ID w mm\nID = OD − 2 × t\n'
            'kg/m = π × (OD − t) × t × 8 / 1000\nL/m = π × ID² / 4000\n\n'
            'Masa teoretyczna stali 316L przy gęstości 8,0 g/cm³. Pojemność dotyczy samej rury. Sprawdź wymiary i tolerancje w ateście.',
        en: 'ASME BPE 2024 · DT-4-1\nThe inch size is the outside diameter. Sizes from 1/4" to 6".\n\n'
            'DIN 11850 · series 2\nDN10–DN150. DN is the nominal size. For example, DN50 has a 53 mm outside diameter.\n\n'
            'OD, wall t and ID in mm\nID = OD − 2 × t\n'
            'kg/m = π × (OD − t) × t × 8 / 1000\nL/m = π × ID² / 4000\n\n'
            'Theoretical mass of 316L at 8.0 g/cm³. Volume includes the tube only. Check dimensions and tolerances on the mill certificate.',
      )),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))
      ],
    ),
  );
}

class SanitaryTubeScreen extends StatefulWidget {
  const SanitaryTubeScreen({super.key});
  @override
  State<SanitaryTubeScreen> createState() => _SanitaryTubeScreenState();
}

class _SanitaryTubeScreenState extends State<SanitaryTubeScreen> {
  bool _bpe = true;
  // The keyboard may move the controls into the scrolling part of the view.
  // Keep the text input connection and the current selection in that case.
  final _searchKey = GlobalKey();
  final _filter = TextEditingController();

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  bool _matches(SanitaryTube t) => sanitarySizeMatches(_filter.text,
      size: t.size, odMm: t.od, wallMm: t.wall);

  void _switch(bool bpe) {
    FocusScope.of(context).unfocus();
    setState(() => _bpe = bpe);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rows = (_bpe ? kBpeTube : kDin11850Tube).where(_matches).toList();
    final other = _bpe ? 'DIN 11850' : 'ASME BPE';
    final standard = _bpe
        ? 'ASME BPE'
        : context.tr(pl: 'DIN 11850 · seria 2', en: 'DIN 11850 · series 2');
    final hint = _bpe
        ? context.tr(pl: '2", 1½", 50,8 × 1,65', en: '2", 1½", 50.8 × 1.65')
        : context.tr(pl: 'DN50, 53 × 1,5', en: 'DN50, 53 × 1.5');
    final hasOther =
        rows.isEmpty && (_bpe ? kDin11850Tube : kBpeTube).any(_matches);
    return Scaffold(
      appBar: workshopAppBar(context,
          title: Text(context.tr(pl: 'Rury sanitarne', en: 'Sanitary tube')),
          actions: [
            IconButton(
                tooltip: context.tr(
                    pl: 'Skąd te liczby?', en: 'Where do these come from?'),
                icon: const Icon(Icons.info_outline),
                onPressed: () => _showSourceInfo(context))
          ]),
      body: WorkspaceBody(
          maxWidth: 900,
          child: LayoutBuilder(builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final compact = constraints.maxWidth / scale < 365;
            final controls = <Widget>[
              Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final bpe in [true, false])
                          ChoiceChip(
                            label: Text(bpe ? 'ASME BPE' : 'DIN 11850'),
                            selected: _bpe == bpe,
                            onSelected: (_) => _switch(bpe),
                            labelPadding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 6),
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                          ),
                      ])),
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    key: _searchKey,
                    controller: _filter,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search, size: 20),
                      labelText: context.tr(
                          pl: compact
                              ? 'Rozmiar rury'
                              : 'Rozmiar lub OD × ścianka',
                          en: compact ? 'Tube size' : 'Size or OD × wall'),
                      hintText: hint,
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      suffixIcon: _filter.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.clear),
                              tooltip: context.tr(
                                  pl: 'Wyczyść wyszukiwanie',
                                  en: 'Clear search'),
                              onPressed: () => setState(_filter.clear)),
                    ),
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => setState(() {}),
                  )),
              if (rows.isNotEmpty) ...[
                Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
                    child: Text(
                        context.tr(
                            pl:
                                '${_bpe ? 'BPE' : 'Seria 2'} · Wybierz rurę, aby obliczyć masę i pojemność odcinka.',
                            en:
                                '${_bpe ? 'BPE' : 'Series 2'} · Select a tube for total mass and volume.'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant))),
                if (!compact) const _HeaderRow(),
              ],
            ];
            final list = <Widget>[
              if (rows.isEmpty)
                Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(children: [
                      Text(
                          context.tr(
                              pl: 'Brak rozmiaru w $standard',
                              en: 'Size not found in $standard'),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium),
                      const SizedBox(height: 10),
                      if (hasOther)
                        FilledButton.tonalIcon(
                            onPressed: () => _switch(!_bpe),
                            icon: const Icon(Icons.swap_horiz),
                            label: Text(context.tr(
                                pl: 'Pokaż w $other', en: 'Show in $other')))
                      else
                        Text(
                            context.tr(
                                pl: 'Sprawdź normę i jednostki. Przykłady wyszukiwania\n$hint',
                                en: 'Check the standard and units. Try searching for\n$hint'),
                            textAlign: TextAlign.center),
                    ])),
              for (final row in rows)
                _Row(t: row, standard: standard, compact: compact),
            ];
            final scrollControls =
                compact || constraints.maxHeight / scale < 435;
            final body = ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.only(bottom: 16),
              children: [if (scrollControls) ...controls, ...list],
            );
            return scrollControls
                ? body
                : Column(children: [...controls, Expanded(child: body)]);
          })),
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow();
  @override
  Widget build(BuildContext context) {
    final colors = fitterTableColors(context);
    Widget head(String name, Color color) => Text(name,
        textAlign: TextAlign.center,
        style:
            TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700));
    return Padding(
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 6),
        child: Row(children: [
          SizedBox(
              width: 62,
              child: head(context.tr(pl: 'Rozmiar', en: 'Size'), colors.muted)),
          Expanded(child: head('OD\nmm', colors.orange)),
          Expanded(
              child: head(
                  context.tr(pl: 'Ścianka\nmm', en: 'Wall\nmm'), colors.blue)),
          Expanded(child: head('ID\nmm', colors.muted)),
          Expanded(child: head('kg/m', colors.muted)),
          Expanded(child: head('L/m', colors.green)),
        ]));
  }
}

String _number(BuildContext context, double value, [int digits = 2]) {
  final text = value.toStringAsFixed(digits);
  return context.language == AppLanguage.pl ? text.replaceAll('.', ',') : text;
}

class _Row extends StatelessWidget {
  const _Row({required this.t, required this.standard, required this.compact});
  final SanitaryTube t;
  final String standard;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final colors = fitterTableColors(context);
    final dim = '${_number(context, t.od)} × ${_number(context, t.wall)} mm';
    void details() {
      FocusScope.of(context).unfocus();
      showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        constraints: const BoxConstraints(maxWidth: 560),
        builder: (_) => _TubeSheet(t: t, standard: standard),
      );
    }

    Widget cell(double value, String label, Color color, [int digits = 2]) {
      final number = _number(context, value, digits);
      return Expanded(
          child: CopyOnLongPress(
              onTap: details,
              value: number,
              label: '${t.size} $label',
              child: Text(number,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: color,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()]))));
    }

    final title = Text(t.size,
        style: TextStyle(
            color: colors.text, fontSize: 14, fontWeight: FontWeight.w800));
    return FitterSizeRow(
      semanticLabel: context.tr(
          pl: 'Wymiary rury ${t.size}', en: '${t.size} tube dimensions'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      onTap: details,
      child: compact
          ? Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    title,
                    Text(dim, style: Theme.of(context).textTheme.bodyLarge),
                    Text('ID ${_number(context, t.id)} mm',
                        style: Theme.of(context).textTheme.bodyMedium),
                  ])),
              Icon(Icons.chevron_right, color: colors.muted),
            ])
          : Row(children: [
              SizedBox(width: 62, child: Center(child: title)),
              cell(t.od, 'OD', colors.orange),
              cell(t.wall, context.tr(pl: 'Ścianka', en: 'Wall'), colors.blue),
              cell(t.id, 'ID', colors.text),
              cell(t.massPerMeter, 'kg/m', colors.muted),
              cell(t.litresPerMeter, 'L/m', colors.green, 3),
            ]),
    );
  }
}

class _TubeSheet extends StatefulWidget {
  const _TubeSheet({required this.t, required this.standard});
  final SanitaryTube t;
  final String standard;
  @override
  State<_TubeSheet> createState() => _TubeSheetState();
}

class _TubeSheetState extends State<_TubeSheet> {
  final _length = TextEditingController(text: '1');
  bool? _copied;

  @override
  void dispose() {
    _length.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final m = parseDecimal(_length.text);
    final valid = m != null && m >= 0.001 && m <= 1000000;
    final emptyMass = context.tr(pl: 'Masa rury 316L', en: '316L tube mass');
    final volume = context.tr(pl: 'Pojemność', en: 'Volume');
    final length = context.tr(pl: 'Długość odcinka', en: 'Tube length');
    final wall = context.tr(pl: 'Ścianka', en: 'Wall');
    final readings = [
      (
        context.tr(pl: 'Średnica zewnętrzna', en: 'Outside diameter'),
        'OD ${_number(context, t.od)} mm'
      ),
      (
        wall,
        '${_number(context, t.wall)} mm${t.wallNote.isEmpty ? '' : ' · ${t.wallNote}'}'
      ),
      (
        context.tr(pl: 'Średnica wewnętrzna', en: 'Inside diameter'),
        'ID ${_number(context, t.id)} mm'
      ),
      (
        context.tr(pl: 'Masa na metr', en: 'Mass per metre'),
        '${_number(context, t.massPerMeter, 3)} kg/m'
      ),
      (
        context.tr(pl: 'Pojemność na metr', en: 'Volume per metre'),
        '${_number(context, t.litresPerMeter, 3)} L/m'
      ),
    ];
    String total(double value, String unit) {
      return value < 0.0005
          ? '< ${_number(context, 0.001, 3)} $unit'
          : '${_number(context, value, 3)} $unit';
    }

    final totals = [
      if (valid) ...[
        (emptyMass, total(t.massPerMeter * m, 'kg')),
        (volume, total(t.litresPerMeter * m, 'L')),
      ],
    ];
    final header = '${t.size} · ${widget.standard}';
    final note = context.tr(
        pl: 'Wartości teoretyczne dla samej rury, bez kształtek. Gęstość stali 316L wynosi 8,0 g/cm³.',
        en: 'Theoretical values for straight tube only, excluding fittings. 316L density is 8.0 g/cm³.');
    final current = _length.text;
    Future<void> copy() async {
      final ok = await copyToClipboard(
          context,
          [
            header,
            for (final entry in readings) '${entry.$1}: ${entry.$2}',
            '$length: ${current.trim()} m',
            for (final entry in totals) '${entry.$1}: ${entry.$2}',
            note,
          ].join('\n'),
          showFeedback: false);
      if (mounted && _length.text == current) setState(() => _copied = ok);
    }

    return SafeArea(
        top: false,
        child: Padding(
            padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom),
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(children: [
                      Expanded(
                          child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 10,
                              children: [
                            Text(t.size, style: theme.textTheme.titleLarge),
                            Text(widget.standard,
                                style: theme.textTheme.bodyMedium
                                    ?.copyWith(color: colors.onSurfaceVariant))
                          ])),
                      IconButton(
                          tooltip: MaterialLocalizations.of(context)
                              .closeButtonTooltip,
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close)),
                    ]),
                    const SizedBox(height: 6),
                    Wrap(spacing: 16, children: [
                      Text(
                          'OD ${_number(context, t.od)} × ${_number(context, t.wall)} mm',
                          style: theme.textTheme.titleMedium),
                      Text('ID ${_number(context, t.id)} mm',
                          style: theme.textTheme.titleMedium),
                    ]),
                    const SizedBox(height: 18),
                    TextField(
                      key: const ValueKey('tube-length'),
                      controller: _length,
                      keyboardType: numberKeyboard(),
                      inputFormatters: numberInputFormatters(signed: true),
                      selectAllOnFocus: true,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                          labelText: length,
                          suffixText: 'm',
                          errorMaxLines: 3,
                          errorText: valid
                              ? null
                              : context.tr(
                                  pl: 'Podaj od 0,001 do 1 000 000 m',
                                  en: 'Enter 0.001 to 1,000,000 m')),
                      onChanged: (_) => setState(() => _copied = null),
                    ),
                    if (valid) ...[
                      const SizedBox(height: 12),
                      DecoratedBox(
                          decoration: BoxDecoration(
                              color: colors.primaryContainer,
                              borderRadius: BorderRadius.circular(14)),
                          child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: LayoutBuilder(builder: (context, c) {
                                final wide = c.maxWidth /
                                            MediaQuery.textScalerOf(context)
                                                .scale(14) *
                                            14 >=
                                        310 &&
                                    m < 10000;
                                return Wrap(
                                    spacing: 8,
                                    runSpacing: 12,
                                    children: [
                                      for (final (label, value) in totals)
                                        SizedBox(
                                            width: wide
                                                ? (c.maxWidth - 8) / 2
                                                : c.maxWidth,
                                            child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(label,
                                                      style: theme
                                                          .textTheme.bodyMedium
                                                          ?.copyWith(
                                                              color: colors
                                                                  .onPrimaryContainer)),
                                                  Text(value,
                                                      style: theme
                                                          .textTheme.titleLarge
                                                          ?.copyWith(
                                                              color: colors
                                                                  .onPrimaryContainer,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700)),
                                                ])),
                                    ]);
                              }))),
                    ],
                    const SizedBox(height: 12),
                    FilledButton.icon(
                        onPressed: valid ? copy : null,
                        icon: Icon(_copied == true
                            ? Icons.check
                            : Icons.copy_all_outlined),
                        label: Text(_copied == true
                            ? context.tr(pl: 'Skopiowano', en: 'Copied')
                            : context.tr(
                                pl: 'Kopiuj zestawienie',
                                en: 'Copy readings'))),
                    if (_copied == false)
                      Text(
                          context.tr(
                              pl: 'Schowek jest niedostępny. Spróbuj ponownie.',
                              en: 'Clipboard unavailable. Try again.'),
                          style: TextStyle(color: colors.error)),
                    const SizedBox(height: 10),
                    for (final (label, value) in readings) ...[
                      Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              spacing: 8,
                              children: [
                                Text(label, style: theme.textTheme.bodyMedium),
                                Text(value, style: theme.textTheme.titleMedium),
                              ])),
                      const Divider(),
                    ],
                    const SizedBox(height: 8),
                    Text(note,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: colors.onSurfaceVariant)),
                  ]),
            )));
  }
}
