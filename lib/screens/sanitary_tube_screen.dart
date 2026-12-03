import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import '../widgets/fitter_size_sheet.dart';
import '../assistant/core/tool_bridge.dart';

import '../data/sanitary_tube.dart';
import '../i18n/app_language.dart';
import '../theme/app_theme.dart' show kTextMut;
import '../utils/clipboard_helper.dart';

const _kCard = Color(0xFFFFFFFF);
const _kBorder = Color(0xFFD8E3DD);
const _kOrange = Color(0xFF09695E);
const _kBlue = Color(0xFF316781);
const _kGreen = Color(0xFF256949);
const _kMuted = kTextMut; // token motywu (kontrast ≥ 4,5:1)

void _showSourceInfo(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: _kCard,
      title: Text(context.tr(
          pl: 'Źródło wymiarów i wzory', en: 'Dimension source & formulas')),
      content: SingleChildScrollView(
        child: Text(
          context.tr(
            pl: 'ASME BPE / ASTM A270 — rura calowa hygenic (1/2"–6"), '
                'wymiar = OD imperialny, ścianki klasy A270 std.\n\n'
                'DIN 11850 — rura metryczna mleczarska, seria II '
                '(domyślnie), OD w mm.\n\n'
                'Wzory tabelaryczne:\n'
                '  ID = OD − 2·wall\n'
                '  kg/m = π · (OD − wall) · wall · ρ / 1000\n'
                '     gdzie ρ = 8.0 g/cm³ (stal 316L, EN 10088-1)\n'
                '  L/m = π · ID² / 4000  (ID w mm → litry)\n\n'
                'Tolerancje OD/ścianki wg normy — sprawdź atest rury '
                'przed obliczeniem wsadu spawalniczego.',
            en: 'ASME BPE / ASTM A270 — imperial hygienic tube '
                '(1/2"–6"), sized by imperial OD, A270 standard wall.\n\n'
                'DIN 11850 — metric dairy tube, series II (default), '
                'OD in mm.\n\n'
                'Table formulas:\n'
                '  ID = OD − 2·wall\n'
                '  kg/m = π · (OD − wall) · wall · ρ / 1000\n'
                '     where ρ = 8.0 g/cm³ (316L stainless, EN 10088-1)\n'
                '  L/m = π · ID² / 4000  (ID in mm → litres)\n\n'
                'OD/wall tolerances per the standard — check the mill '
                'cert before sizing weld consumables.',
          ),
          style: const TextStyle(fontSize: 12, height: 1.4),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(context.tr(pl: 'OK', en: 'OK')),
        ),
      ],
    ),
  );
}

/// Sanitary / hygienic TUBE lookup — the table a food & pharma fitter actually
/// works to (OD-based, not Schedule). Long-press any value to copy it.
class SanitaryTubeScreen extends StatefulWidget {
  const SanitaryTubeScreen({super.key});

  @override
  State<SanitaryTubeScreen> createState() => _SanitaryTubeScreenState();
}

class _SanitaryTubeScreenState extends State<SanitaryTubeScreen>
    with ToolHandleHost<SanitaryTubeScreen> {
  String? _assistantSize;
  @override
  String get toolId => 'sanitary_tube';
  @override
  Set<String> get supportedFields => const {'standard', 'size'};
  @override
  void initState() {
    super.initState();
    markReady();
  }

  @override
  Future<Set<String>> apply(Map<String, Object?> fields) async {
    if (fields.keys.any((k) => !supportedFields.contains(k))) {
      return fields.keys.toSet();
    }
    final standard = fields['standard'], size = fields['size'];
    if (!const ['bpe', 'din11850_ii'].contains(standard)) return {'standard'};
    final rows = standard == 'bpe' ? kBpeTube : kDin11850Tube;
    if (size is! String || !rows.any((row) => row.size == size)) {
      return {'size'};
    }
    if (!mounted) return {'size'};
    setState(() {
      _bpe = standard == 'bpe';
      _assistantSize = size;
      _q = size;
      _filter.text = size;
    });
    return {};
  }

  bool _bpe = true;
  String _q = '';
  final _filter = TextEditingController();

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  List<SanitaryTube> get _rows {
    final src = _bpe ? kBpeTube : kDin11850Tube;
    if (_assistantSize != null) {
      return src.where((row) => row.size == _assistantSize).toList();
    }
    if (_q.trim().isEmpty) return src;
    final q = _q.trim().toLowerCase();
    return src
        .where((t) =>
            t.size.toLowerCase().contains(q) ||
            t.od.toStringAsFixed(0).contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(pl: 'Rury sanitarne', en: 'Sanitary tube')),
        actions: [
          IconButton(
            tooltip: context.tr(
                pl: 'Skąd te liczby?', en: 'Where do these come from?'),
            icon: const Icon(Icons.info_outline),
            onPressed: () => _showSourceInfo(context),
          ),
        ],
      ),
      body: WorkspaceBody(
          maxWidth: 900,
          child: LayoutBuilder(builder: (context, constraints) {
            final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final compact = constraints.maxWidth / textScale < 305 ||
                constraints.maxHeight / textScale < 340;
            final rows = _rows;
            final standard = _bpe ? 'ASME BPE / ASTM A270' : 'DIN 11850';
            final filters = <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    ChoiceChip(
                      label: const Text('ASME BPE'),
                      selected: _bpe,
                      onSelected: (_) => setState(() {
                        _bpe = true;
                        _assistantSize = null;
                      }),
                      labelPadding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                    ),
                    ChoiceChip(
                      label: const Text('DIN 11850'),
                      selected: !_bpe,
                      onSelected: (_) => setState(() {
                        _bpe = false;
                        _assistantSize = null;
                      }),
                      labelPadding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: TextField(
                  controller: _filter,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search, size: 20),
                    hintText: context.tr(
                        pl: 'Szukaj: 2", DN50, 51…',
                        en: 'Search: 2", DN50, 51…'),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() {
                    _q = v;
                    _assistantSize = null;
                  }),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                child: Text(
                  _bpe
                      ? context.tr(
                          pl:
                              'ASME BPE / ASTM A270 · średnica zewnętrzna w calach',
                          en:
                              'ASME BPE / ASTM A270 · outside diameter in inches')
                      : context.tr(
                          pl: 'DIN 11850 · metryczne rury mleczarskie',
                          en: 'DIN 11850 · metric dairy tubes'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              if (_rows.isNotEmpty) const FitterTableHint(),
            ];
            final emptyState = Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  context.tr(
                      pl: 'Brak wyników dla "${_q.trim()}" w tej normie — '
                          'sprawdź drugą zakładkę (BPE / DIN 11850).',
                      en: 'No results for "${_q.trim()}" in this standard — '
                          'check the other tab (BPE / DIN 11850).'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _kMuted, fontSize: 13),
                ),
              ),
            );
            if (compact) {
              return ListView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  ...filters,
                  if (rows.isEmpty) emptyState,
                  for (final row in rows)
                    _Row(t: row, standard: standard, compact: true),
                ],
              );
            }
            return Column(children: [
              ...filters,
              const _HeaderRow(),
              Expanded(
                  child: rows.isEmpty
                      ? emptyState
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 16),
                          itemCount: rows.length,
                          itemBuilder: (_, i) =>
                              _Row(t: rows[i], standard: standard),
                        )),
            ]);
          })),
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow();
  @override
  Widget build(BuildContext context) {
    TextStyle s(Color c) => TextStyle(
        color: c,
        fontSize: 10,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kBorder),
      ),
      child: Row(
        children: [
          SizedBox(
              width: 64,
              child: Text(context.tr(pl: 'ROZMIAR', en: 'SIZE'),
                  style: s(_kMuted))),
          Expanded(
              child:
                  Text('OD', textAlign: TextAlign.center, style: s(_kOrange))),
          Expanded(
              child: Text(context.tr(pl: 'ŚCIANKA', en: 'WALL'),
                  textAlign: TextAlign.center, style: s(_kBlue))),
          Expanded(
              child:
                  Text('ID', textAlign: TextAlign.center, style: s(_kMuted))),
          Expanded(
              child:
                  Text('kg/m', textAlign: TextAlign.center, style: s(_kMuted))),
          Expanded(
              child:
                  Text('L/m', textAlign: TextAlign.center, style: s(_kGreen))),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final SanitaryTube t;
  final String standard;
  final bool compact;
  const _Row({required this.t, required this.standard, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final colors = fitterTableColors(context);
    void openDetails() => showFitterSizeSheet(
          context,
          title: t.size,
          subtitle: standard,
          readings: [
            (
              context.tr(
                  pl: 'Średnica zewnętrzna (OD)', en: 'Outside diameter (OD)'),
              '${t.od.toStringAsFixed(2)} mm'
            ),
            (
              context.tr(pl: 'Grubość ścianki', en: 'Wall thickness'),
              '${t.wall.toStringAsFixed(2)} mm'
            ),
            (
              context.tr(
                  pl: 'Średnica wewnętrzna (ID)', en: 'Inside diameter (ID)'),
              '${t.id.toStringAsFixed(2)} mm'
            ),
            (
              context.tr(pl: 'Masa na metr', en: 'Mass per metre'),
              '${t.massPerMeter.toStringAsFixed(2)} kg/m'
            ),
            (
              context.tr(pl: 'Pojemność na metr', en: 'Volume per metre'),
              '${t.litresPerMeter.toStringAsFixed(3)} L/m'
            ),
          ],
        );

    return FitterSizeRow(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      onTap: openDetails,
      child: compact
          ? Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(t.size,
                        style: Theme.of(context).textTheme.titleMedium),
                    Text('OD ${t.od.toStringAsFixed(2)} mm',
                        style: Theme.of(context).textTheme.bodyLarge),
                    Text(
                        context.tr(
                            pl: 'Ścianka ${t.wall.toStringAsFixed(2)} mm',
                            en: 'Wall ${t.wall.toStringAsFixed(2)} mm'),
                        style: Theme.of(context).textTheme.bodyMedium),
                  ])),
              Icon(Icons.chevron_right, color: colors.muted),
            ])
          : Row(
              children: [
                SizedBox(
                  width: 64,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.size,
                          style: TextStyle(
                              color: colors.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w800)),
                      if (t.wallNote.isNotEmpty)
                        Text(t.wallNote,
                            style: TextStyle(color: colors.muted, fontSize: 9)),
                    ],
                  ),
                ),
                _Cell(
                    onTap: openDetails,
                    value: t.od.toStringAsFixed(2),
                    color: colors.orange,
                    label: '${t.size} OD'),
                _Cell(
                    onTap: openDetails,
                    value: t.wall.toStringAsFixed(2),
                    color: colors.blue,
                    label: '${t.size} wall'),
                _Cell(
                    onTap: openDetails,
                    value: t.id.toStringAsFixed(2),
                    color: colors.text,
                    label: '${t.size} ID'),
                _Cell(
                    onTap: openDetails,
                    value: t.massPerMeter.toStringAsFixed(2),
                    color: colors.muted,
                    label: '${t.size} kg/m'),
                _Cell(
                    onTap: openDetails,
                    value: t.litresPerMeter.toStringAsFixed(3),
                    color: colors.green,
                    label: '${t.size} L/m'),
              ],
            ),
    );
  }
}

class _Cell extends StatelessWidget {
  final VoidCallback onTap;
  final String value;
  final Color color;
  final String label;
  const _Cell(
      {required this.onTap,
      required this.value,
      required this.color,
      required this.label});
  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: CopyOnLongPress(
        onTap: onTap,
        value: value,
        label: label,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(value,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: color, fontSize: 12, fontWeight: FontWeight.w700)),
        ),
      ),
    );
  }
}
