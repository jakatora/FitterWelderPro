import 'dart:math' as math;

import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import '../widgets/fitter_size_sheet.dart';

import '../i18n/app_language.dart';

import '../data/nps_dn_od_r.dart';
import '../domain/fitter/size_query.dart';
import '../domain/fitter/pipe_size_lookup.dart' show odSeriesForDn;
import '../utils/clipboard_helper.dart';
import '../widgets/help_button.dart';
import '../widgets/number_field.dart';
import '../widgets/field_caption.dart';

/// Short label of the dimensional series of an OD row.
String _seriesLabel(BuildContext context, OdSeries s) => switch (s) {
      OdSeries.asme => 'ASME',
      OdSeries.en1 => 'EN s.1',
      OdSeries.asmeAndEn1 => 'ASME / EN s.1',
      OdSeries.en2 => 'EN s.2',
      OdSeries.en3 => 'EN s.3',
      OdSeries.other => context.tr(pl: 'inna', en: 'other'),
    };

enum _SizeSearch { marking, diameter, circumference }

class DnMmScreen extends StatefulWidget {
  const DnMmScreen({super.key, this.initialDn});
  final int? initialDn;

  @override
  State<DnMmScreen> createState() => _DnMmScreenState();
}

class _DnMmScreenState extends State<DnMmScreen> {
  final _query = TextEditingController();
  _SizeSearch _mode = _SizeSearch.marking;
  int? _highlightedDn;

  @override
  void initState() {
    super.initState();
    if (widget.initialDn != null) _query.text = '${widget.initialDn}';
    _highlightedDn = widget.initialDn;
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  double? get _measuredOd {
    final value = parseDecimal(_query.text);
    if (value == null || !value.isFinite || value <= 0) return null;
    return _mode == _SizeSearch.circumference ? value / math.pi : value;
  }

  List<NpsRow> _filter() {
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) return kNpsTable;
    if (_mode != _SizeSearch.marking) {
      final od = _measuredOd;
      if (od == null) return [];
      // 0.25 mm is the search window on OD, not a manufacturing tolerance.
      return kNpsTable.where((r) => (r.odMm - od).abs() <= 0.25).toList()
        ..sort((a, b) => (a.odMm - od).abs().compareTo((b.odMm - od).abs()));
    }
    final dn =
        markedDn(q) ?? (RegExp(r'^\d+$').hasMatch(q) ? int.tryParse(q) : null);
    List<NpsRow> bySeries(List<NpsRow> rows) {
      if (rows.length < 2 || rows.any((r) => r.dn != rows.first.dn)) {
        return rows;
      }
      final order = odSeriesForDn(rows.first.dn).map((v) => v.odMm).toList();
      return rows
        ..sort(
            (a, b) => order.indexOf(a.odMm).compareTo(order.indexOf(b.odMm)));
    }

    if (dn != null) {
      final exact = kNpsTable.where((r) => r.dn == dn).toList();
      if (exact.isNotEmpty) return bySeries(exact);
    }
    final radius = RegExp(r'^r\s*(\d+(?:[.,]\d+)?)\s*(?:mm)?$').firstMatch(q);
    if (radius != null) {
      final value = parseDecimal(radius[1]);
      return kNpsTable.where((r) => r.rMm == value).toList();
    }
    return bySeries(kNpsTable
        .where((r) => sizeQueryMatches(q, dn: r.dn, nps: r.nps, odMm: r.odMm))
        .toList());
  }

  void _clear() => setState(() {
        _query.clear();
        _highlightedDn = null;
      });

  void _select(_SizeSearch mode) {
    if (_mode == mode) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _mode = mode;
      _query.clear();
      _highlightedDn = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final rows = _filter();
    // An inch OD converted to mm can lie just outside the measurement
    // window (e.g. 24 in = 609.6 mm). Never label it as an exact match.
    final near = _mode != _SizeSearch.marking && rows.isEmpty
        ? b169RowForOd(_measuredOd ?? 0)
        : null;
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(pl: 'Średnice rur', en: 'Pipe sizes')),
        actions: [
          HelpButton(help: kHelpDnMm),
          IconButton(
              tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
              icon: const Icon(Icons.clear_all),
              onPressed: _clear),
        ],
      ),
      body: WorkspaceBody(
          maxWidth: 760,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
            child: ListView(
              children: [
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final (mode, label) in [
                    (_SizeSearch.marking, 'DN / NPS'),
                    (_SizeSearch.diameter, 'OD'),
                    (
                      _SizeSearch.circumference,
                      context.tr(pl: 'Obwód', en: 'Circumference')
                    ),
                  ])
                    ChoiceChip(
                        label: Text(label),
                        selected: _mode == mode,
                        onSelected: (_) => _select(mode)),
                ]),
                const SizedBox(height: 8),
                FieldCaption(
                    label: switch (_mode) {
                      _SizeSearch.marking => context.tr(
                          pl: 'Oznaczenie lub wymiar', en: 'Marking or size'),
                      _SizeSearch.diameter => context.tr(
                          pl: 'Średnica zewnętrzna', en: 'Outside diameter'),
                      _SizeSearch.circumference => context.tr(
                          pl: 'Obwód zmierzony taśmą',
                          en: 'Measured circumference'),
                    },
                    builder: (caption, _) => TextField(
                          controller: _query,
                          keyboardType: _mode == _SizeSearch.marking
                              ? TextInputType.text
                              : numberKeyboard(),
                          inputFormatters: _mode == _SizeSearch.marking
                              ? null
                              : numberInputFormatters(),
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            labelText: caption,
                            hintText: switch (_mode) {
                              _SizeSearch.marking => context.tr(
                                  pl: 'DN50, 2", Ø60,3', en: 'DN50, 2", Ø60.3'),
                              _SizeSearch.diameter => '60.3',
                              _SizeSearch.circumference => '189.4',
                            },
                            suffixText:
                                _mode == _SizeSearch.marking ? null : 'mm',
                            prefixIcon: const Icon(Icons.search),
                          ),
                          onChanged: (_) =>
                              setState(() => _highlightedDn = null),
                          onSubmitted: (_) => FocusScope.of(context).unfocus(),
                        )),
                if (_mode == _SizeSearch.circumference)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(_measuredOd == null
                        ? context.tr(
                            pl: 'Zmierz obwód rury bez izolacji.',
                            en: 'Measure around the bare pipe.')
                        : context.tr(
                            pl: 'Średnica z pomiaru ≈ ${_measuredOd!.toStringAsFixed(2).replaceAll(".", ",")}\u00a0mm',
                            en: 'Measured outside diameter ≈ ${_measuredOd!.toStringAsFixed(2)}\u00a0mm')),
                  ),
                if (_mode != _SizeSearch.marking &&
                    _query.text.isNotEmpty &&
                    rows.length > 1)
                  Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(context.tr(
                          pl: 'Pasuje kilka wymiarów. Sprawdź serię w dokumentacji.',
                          en: 'Several sizes match. Check the series in the documentation.'))),
                const SizedBox(height: 4),
                if (rows.isNotEmpty) ...[
                  const FitterTableHint(),
                  _table(context, rows),
                ] else if (near != null) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(context.tr(
                      pl: 'Poza zakresem ±0,25 mm. Najbliższy wymiar do sprawdzenia w dokumentacji',
                      en: 'Outside ±0.25 mm. Nearest size to check against the drawing',
                    )),
                  ),
                  _table(context, [near], suggestion: true),
                ] else
                  Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text(_mode == _SizeSearch.marking
                          ? context.tr(
                              pl: 'Brak wyników. Spróbuj DN50, Ø60,3 lub R 76.',
                              en: 'No match. Try DN50, Ø60.3 or R 76.')
                          : context.tr(
                              pl: 'Brak wymiaru w tabeli w zakresie ±0,25 mm średnicy OD.',
                              en: 'No listed size within ±0.25 mm of the measured OD.'))),
              ],
            ),
          )),
    );
  }

  Widget _table(BuildContext context, List<NpsRow> rows,
      {bool suggestion = false}) {
    String seriesText(NpsRow row) {
      final label = _seriesLabel(context, row.series);
      if (!suggestion) return label;
      return context.tr(
        pl: '$label · Propozycja do sprawdzenia. Pomiar OD ≈ ${_measuredOd!.toStringAsFixed(2).replaceAll(".", ",")} mm.',
        en: '$label · Check this candidate. Measured OD ≈ ${_measuredOd!.toStringAsFixed(2)} mm.',
      );
    }

    String reading(double v) {
      final text = v.toString().replaceFirst(RegExp(r'\.0$'), '');
      return context.language == AppLanguage.pl
          ? text.replaceAll('.', ',')
          : text;
    }

    String fmt(double v) => v.toStringAsFixed(v % 1 == 0 ? 0 : 2);
    void details(NpsRow r) {
      FocusScope.of(context).unfocus();
      showFitterSizeSheet(
        context,
        title: 'DN ${r.dn} · NPS ${r.nps}',
        subtitle: seriesText(r),
        readings: [
          (
            context.tr(
                pl: 'Średnica zewnętrzna (OD)', en: 'Outside diameter (OD)'),
            '${reading(r.odMm)} mm'
          ),
          (
            switch (r.series) {
              OdSeries.en1 =>
                context.tr(pl: 'Promień R · EN 3D', en: 'Radius R · EN 3D'),
              OdSeries.asme ||
              OdSeries.asmeAndEn1 =>
                context.tr(pl: 'Promień R · LR 90°', en: 'Radius R · LR 90°'),
              _ => context.tr(
                  pl: 'Promień orientacyjny', en: 'Approximate radius'),
            },
            '${r.hasB169Elbows ? '' : '≈ '}${reading(r.rMm)} mm'
          ),
        ],
        note: switch (r.series) {
          OdSeries.en2 || OdSeries.en3 || OdSeries.other => context.tr(
              pl: 'Promień jest orientacyjny dla tej serii. Sprawdź kartę kolana.',
              en: 'The radius is indicative for this series. Check the elbow datasheet.'),
          OdSeries.en1 => context.tr(
              pl: 'EN 10253-2 · model 3D. Sprawdź oznaczenie kolana na rysunku.',
              en: 'EN 10253-2 · model 3D. Check the elbow marking on the drawing.'),
          OdSeries.asme || OdSeries.asmeAndEn1 => context.tr(
              pl: 'OD wg ASME B36.10M. R to wymiar A kolana LR 90° wg ASME B16.9 w tabeli metrycznej.',
              en: 'OD per ASME B36.10M. R is dimension A for a 90° LR elbow in the ASME B16.9 metric table.'),
        },
      );
    }

    void copy(NpsRow r) {
      copyToClipboard(
        context,
        '${r.nps}  DN${r.dn}  OD ${fmt(r.odMm)} mm  R ${r.hasB169Elbows ? '' : '≈ '}${fmt(r.rMm)} mm · ${seriesText(r)}',
        label: 'DN/OD',
      );
    }

    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final compact = MediaQuery.sizeOf(context).width < 560 * scale;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (compact)
          for (final r in rows)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 4),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: ValueKey('pipe-od-${r.odMm}'),
                onTap: () => details(r),
                onLongPress: () => copy(r),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(children: [
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('DN${r.dn} · NPS ${r.nps}',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 3),
                        Text('Ø${reading(r.odMm)} mm',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(
                                    color:
                                        Theme.of(context).colorScheme.primary,
                                    fontWeight: FontWeight.w700)),
                        if (_mode == _SizeSearch.marking &&
                            _query.text
                                .trimLeft()
                                .toLowerCase()
                                .startsWith('r'))
                          Text(
                              'R ${r.hasB169Elbows ? '' : '≈ '}${fmt(r.rMm)} mm'),
                        Text(_seriesLabel(context, r.series),
                            style: Theme.of(context).textTheme.bodyMedium),
                      ],
                    )),
                    const Icon(Icons.chevron_right),
                  ]),
                ),
              ),
            )
        else
          LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints:
                          BoxConstraints(minWidth: constraints.maxWidth),
                      child: DataTable(
                        columnSpacing: 18,
                        showCheckboxColumn: false,
                        columns: [
                          const DataColumn(label: Text('NPS')),
                          const DataColumn(label: Text('DN')),
                          const DataColumn(label: Text('OD [mm]')),
                          DataColumn(
                              label:
                                  Text(context.tr(pl: 'Seria', en: 'Series'))),
                          const DataColumn(label: Text('R [mm]')),
                        ],
                        rows: [
                          for (final r in rows)
                            DataRow(
                              selected: _highlightedDn == r.dn,
                              onSelectChanged: (_) => details(r),
                              // Long-press a reference row to copy it as a
                              // single line (e.g. into a chat/SMS to a foreman).
                              // copyToClipboard already fires Haptic.copied().
                              onLongPress: () => copy(r),
                              cells: [
                                DataCell(Text(r.nps)),
                                DataCell(Text(r.dn.toString())),
                                DataCell(Text(fmt(r.odMm))),
                                DataCell(Text(_seriesLabel(context, r.series))),
                                DataCell(Text(fmt(r.rMm))),
                              ],
                            ),
                        ],
                      ),
                    ),
                  )),
        ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(context.tr(
              pl: 'Jak czytać promień kolana R?',
              en: 'What is elbow radius R?')),
          childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
          children: [
            Text(
              context.tr(
                pl: 'Dla ASME podajemy wymiar A kolana LR 90° wg B16.9, dla EN s.1 promień R modelu 3D wg EN 10253-2. '
                    'Model EN 3D różni się od ASME 3D. Wymiary z tabel metrycznych mogą się różnić od przeliczeń z cali. '
                    'Dla pozostałych serii sprawdź promień w karcie kolana.',
                en: 'ASME uses dimension A of a 90° LR elbow per B16.9. EN series 1 uses the radius R of model 3D per EN 10253-2. '
                    'EN model 3D differs from ASME 3D. Metric tables may differ from inch conversions. '
                    'For other series check the elbow datasheet.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            )
          ],
        ),
      ],
    );
  }
}
