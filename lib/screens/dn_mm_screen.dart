import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import '../widgets/fitter_size_sheet.dart';

import '../i18n/app_language.dart';
import '../assistant/core/tool_bridge.dart';
import '../data/nps_dn_od_r.dart';
import '../domain/fitter/size_query.dart';
import '../utils/clipboard_helper.dart';
import '../widgets/help_button.dart';
import '../widgets/number_field.dart';

/// Short label of the dimensional series of an OD row.
String _seriesLabel(BuildContext context, OdSeries s) => switch (s) {
      OdSeries.asme => 'ASME',
      OdSeries.en1 => 'EN s.1',
      OdSeries.asmeAndEn1 => 'ASME / EN s.1',
      OdSeries.en2 => 'EN s.2',
      OdSeries.en3 => 'EN s.3',
      OdSeries.other => context.tr(pl: 'inna', en: 'other'),
    };

class DnMmScreen extends StatefulWidget {
  const DnMmScreen({super.key, this.initialDn});
  final int? initialDn;

  @override
  State<DnMmScreen> createState() => _DnMmScreenState();
}

class _DnMmScreenState extends State<DnMmScreen>
    with ToolHandleHost<DnMmScreen> {
  final _dnCtrl = TextEditingController();
  final _mmCtrl = TextEditingController();
  final _mmFocus = FocusNode();
  final _searchFocus = FocusNode();
  final _searchCtrl = TextEditingController();
  int? _highlightedDn;
  @override
  String get toolId => 'dn_mm';
  @override
  Set<String> get supportedFields => const {'dn'};
  @override
  Future<Set<String>> apply(Map<String, Object?> fields) async {
    final dn = fields['dn'];
    if (fields.keys.any((k) => !supportedFields.contains(k))) {
      return fields.keys.toSet();
    }
    if (dn is! int || !kNpsTable.any((r) => r.dn == dn)) return {'dn'};
    if (!mounted) return fields.keys.toSet();
    setState(() {
      _dnCtrl.text = '$dn';
      _mmCtrl.clear();
      _searchCtrl.clear();
      _highlightedDn = dn;
    });
    return {};
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialDn != null) _dnCtrl.text = '${widget.initialDn}';
    _highlightedDn = widget.initialDn;
    markReady();
  }

  @override
  void dispose() {
    _dnCtrl.dispose();
    _mmCtrl.dispose();
    _searchCtrl.dispose();
    _mmFocus.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<NpsRow> _filter() {
    final q = _searchCtrl.text.trim().toLowerCase();
    int? dn = int.tryParse(_dnCtrl.text.trim());
    double? mm = parseDecimal(_mmCtrl.text);

    return kNpsTable.where((r) {
      if (dn != null && r.dn == dn) return true;
      if (mm != null && (r.odMm - mm).abs() < 0.25) return true;
      if (q.isEmpty) return dn == null && mm == null;
      // "60,3" (PL comma) must find OD 60.3 like the OD field does; `2"`,
      // `2 cale`, `DN 50` go through the shared size matcher.
      final qDot = q.replaceAll(',', '.');
      return sizeQueryMatches(q, dn: r.dn, nps: r.nps) ||
          r.odMm.toString().contains(qDot) ||
          r.rMm.toString().contains(qDot);
    }).toList();
  }

  void _clear() {
    setState(() {
      _dnCtrl.clear();
      _mmCtrl.clear();
      _searchCtrl.clear();
      _highlightedDn = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final rows = _filter();
    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(context.tr(pl: 'Średnice rur', en: 'Pipe sizes')),
        actions: [
          HelpButton(help: kHelpDnMm),
          IconButton(
              tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
              icon: const Icon(Icons.clear_all),
              onPressed: _clear),
        ],
      ),
      body: WorkspaceBody(maxWidth: 760, child: Padding(
        padding: EdgeInsets.fromLTRB(
            12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _dnCtrl,
                    keyboardType: numberKeyboard(decimal: false),
                    inputFormatters: numberInputFormatters(decimal: false),
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                        labelText: 'DN',
                        hintText: context.tr(pl: 'np. 50', en: 'e.g. 50')),
                    onChanged: (_) => setState(() => _highlightedDn = null),
                    onSubmitted: (_) => _mmFocus.requestFocus(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _mmCtrl,
                    focusNode: _mmFocus,
                    keyboardType: numberKeyboard(),
                    inputFormatters: numberInputFormatters(),
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                        labelText: 'OD [mm]',
                        hintText: context.tr(pl: 'np. 60,3', en: 'e.g. 60.3')),
                    onChanged: (_) => setState(() => _highlightedDn = null),
                    onSubmitted: (_) => _searchFocus.requestFocus(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _searchCtrl,
              focusNode: _searchFocus,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                  labelText: context.tr(
                      pl: 'Szukaj (NPS/DN/OD/R)', en: 'Search (NPS/DN/OD/R)'),
                  prefixIcon: const Icon(Icons.search)),
              onChanged: (_) => setState(() => _highlightedDn = null),
              onSubmitted: (_) => FocusScope.of(context).unfocus(),
            ),
            const SizedBox(height: 4),
            if (rows.isNotEmpty) const FitterTableHint(),
            Expanded(
              child: rows.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Text(
                          (_dnCtrl.text.trim().isEmpty &&
                                  _mmCtrl.text.trim().isEmpty &&
                                  _searchCtrl.text.trim().isEmpty)
                              ? context.tr(
                                  pl:
                                      'Wpisz DN, OD [mm] lub szukaj, aby zobaczyć wymiary.',
                                  en:
                                      'Enter DN, OD [mm], or search to see sizes.')
                              : context.tr(
                                  pl: 'Brak wyników dla podanych kryteriów.',
                                  en: 'No results for the given criteria.'),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                    )
                  : _table(context, rows),
            ),
          ],
        ),
      )),
    );
  }

  Widget _table(BuildContext context, List<NpsRow> rows) {
    String fmt(double v) => v.toStringAsFixed(v % 1 == 0 ? 0 : 2);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(builder: (context, constraints) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: constraints.maxWidth),
              child: DataTable(
              columnSpacing: 18,
              showCheckboxColumn: false,
              columns: [
                const DataColumn(label: Text('NPS')),
                const DataColumn(label: Text('DN')),
                const DataColumn(label: Text('OD [mm]')),
                const DataColumn(label: Text('R [mm]')),
                DataColumn(label: Text(context.tr(pl: 'Seria', en: 'Series'))),
              ],
              rows: [
                for (final r in rows)
                  DataRow(
                    selected: _highlightedDn == r.dn,
                    onSelectChanged: (_) => showFitterSizeSheet(context,
                      title: 'DN ${r.dn} · NPS ${r.nps}',
                      subtitle: _seriesLabel(context, r.series),
                      readings: [
                        (context.tr(pl: 'Średnica zewnętrzna (OD)', en: 'Outside diameter (OD)'), '${fmt(r.odMm)} mm'),
                        (context.tr(pl: 'Promień kolana LR (R)', en: 'LR elbow radius (R)'), '${fmt(r.rMm)} mm'),
                      ],
                      note: switch (r.series) {
                        OdSeries.en2 || OdSeries.en3 || OdSeries.other => context.tr(
                          pl: 'Promień jest orientacyjny dla tej serii. Sprawdź kartę kolana.',
                          en: 'The radius is indicative for this series. Check the elbow datasheet.'),
                        _ => null,
                      },
                    ),
                    // Long-press a reference row to copy it as a
                    // single line (e.g. into a chat/SMS to a foreman).
                    // copyToClipboard already fires Haptic.copied().
                    onLongPress: () => copyToClipboard(
                      context,
                      '${r.nps}  DN${r.dn}  OD ${fmt(r.odMm)} mm  R ${fmt(r.rMm)} mm',
                      label: 'DN/OD',
                    ),
                    cells: [
                      DataCell(Text(r.nps)),
                      DataCell(Text(r.dn.toString())),
                      DataCell(Text(fmt(r.odMm))),
                      DataCell(Text(fmt(r.rMm))),
                      DataCell(Text(_seriesLabel(context, r.series))),
                    ],
                  ),
              ],
            ),
          ),
          )),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Text(
              context.tr(
                pl: 'R — promień kolana LR (= wymiar A kolana 90°) wg ASME B16.9 / EN 10253-2 dla serii ASME i EN s.1. '
                    'Dla EN s.2 / s.3 i „inna” wartość orientacyjna — sprawdź kartę kolana. '
                    'NPS 3 1/2" to DN90.',
                en: 'R — LR elbow radius (= dimension A of the 90° elbow) per ASME B16.9 / EN 10253-2 for the ASME and EN s.1 series. '
                    'For EN s.2 / s.3 and "other" it is indicative only — check the elbow datasheet. '
                    'NPS 3 1/2" is DN90.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
