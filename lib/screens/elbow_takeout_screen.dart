import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import '../widgets/fitter_size_sheet.dart';
import '../assistant/core/tool_bridge.dart';

import '../data/elbow_takeouts.dart';
import '../domain/fitter/size_query.dart';
import '../i18n/app_language.dart';
import '../utils/clipboard_helper.dart';
import '../theme/app_theme.dart' show kTextMut;

const _kCard = Color(0xFFFFFFFF);
const _kBorder = Color(0xFFD8E3DD);
const _kOrange = Color(0xFF09695E);
const _kSec = Color(0xFF41594F);
const _kMuted = kTextMut;
const _kAccent = Color(0xFF316781);

/// Quick reference: centre-to-face dimensions for butt-weld elbows.
/// Long-press any number to copy it.
class ElbowTakeoutScreen extends StatefulWidget {
  const ElbowTakeoutScreen({super.key});

  @override
  State<ElbowTakeoutScreen> createState() => _ElbowTakeoutScreenState();
}

class _ElbowTakeoutScreenState extends State<ElbowTakeoutScreen>
    with ToolHandleHost<ElbowTakeoutScreen> {
  @override
  String get toolId => 'elbow_takeouts';
  @override
  Set<String> get supportedFields => const {'dn'};
  @override
  void initState() {
    super.initState();
    markReady();
  }

  @override
  Future<Set<String>> apply(Map<String, Object?> fields) async {
    final dn = fields['dn'];
    if (fields.keys.any((k) => !supportedFields.contains(k))) {
      return fields.keys.toSet();
    }
    if (dn is! int || !kElbowTakeouts.any((r) => r.dn == dn)) return {'dn'};
    if (!mounted) return {'dn'};
    setState(() {
      _q = 'DN$dn';
      _filter.text = _q;
    });
    return {};
  }

  final _filter = TextEditingController();
  String _q = '';
  // Cache filtered rows so we don't walk the full list on every rebuild
  // (e.g. keyboard show/hide, theme changes). Recomputed only when _q changes.
  List<ElbowTakeout> _cachedRows = kElbowTakeouts;
  String _cachedQ = '';

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  List<ElbowTakeout> get _rows {
    if (_cachedQ == _q) return _cachedRows;
    _cachedQ = _q;
    // `2"`, `2 cale`, `1 1/2"`, `DN 50` — lib/domain/fitter/size_query.dart.
    _cachedRows = kElbowTakeouts
        .where((e) => sizeQueryMatches(_q, dn: e.dn, nps: e.nps))
        .toList();
    return _cachedRows;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(
            pl: 'Wymiary kolan', en: 'Elbow takeouts (centre-to-face)')),
      ),
      body: WorkspaceBody(
          maxWidth: 760,
          child: LayoutBuilder(builder: (context, box) {
            final pinHeader = box.maxHeight >=
                320 * MediaQuery.textScalerOf(context).scale(1);
            final reference = Padding(
                    padding: const EdgeInsets.fromLTRB(20, 2, 20, 2),
                    child: Text(
                      context.tr(
                        pl: 'ASME B16.9-2018 · SR 90° dopiero od DN25 (NPS 1) · norma nie ma kolan SR 45°',
                        en: 'ASME B16.9-2018 · SR 90° only from DN25 (NPS 1) · the standard has no SR 45° elbows',
                      ),
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 11),
                    ),
                  );
            final header = ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: TextField(
                      controller: _filter,
                      // Longest sensible token is e.g. "DN1200" / "24" — 16 chars is
                      // already 2x headroom. Caps pathological pastes silently.
                      maxLength: 16,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search, size: 20),
                        suffixIcon: _q.isEmpty
                            ? null
                            : IconButton(
                                tooltip: context.tr(
                                    pl: 'Wyczyść wyszukiwanie',
                                    en: 'Clear search'),
                                icon: const Icon(Icons.close),
                                onPressed: () => setState(() {
                                  _filter.clear();
                                  _q = '';
                                }),
                              ),
                        hintText: context.tr(
                            pl: 'Szukaj: DN50, 2", 100…',
                            en: 'Search: DN50, 2", 100…'),
                        isDense: true,
                        counterText: '',
                      ),
                      textInputAction: TextInputAction.search,
                      // Trim at the source so trailing whitespace from autocorrect /
                      // paste doesn't bust the filter cache or break substring match.
                      onChanged: (v) {
                        final t = v.trim();
                        if (t == _q) return;
                        setState(() => _q = t);
                      },
                    ),
                  ),
                  if (pinHeader && _rows.isNotEmpty) const FitterTableHint(),
                  if (_rows.isNotEmpty) const _LegendBar(),
                  if (pinHeader && _rows.isNotEmpty) reference,
                ]));
            return CustomScrollView(slivers: [
              if (pinHeader)
                PinnedHeaderSliver(child: header)
              else
                SliverToBoxAdapter(child: header),
              if (_rows.isEmpty)
                SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.search_off,
                                size: 48, color: _kMuted),
                            const SizedBox(height: 12),
                            Text(
                              context.tr(
                                  pl: 'Brak wyników dla "$_q"',
                                  en: 'No results for "$_q"'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Color(0xFF203039),
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              context.tr(
                                  pl: 'Spróbuj: DN50, 2", 1 1/2", 100',
                                  en: 'Try: DN50, 2", 1 1/2", 100'),
                              textAlign: TextAlign.center,
                              style:
                                  const TextStyle(color: _kMuted, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ))
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 16),
                  sliver: SliverList.builder(
                      itemCount: _rows.length,
                      itemBuilder: (_, i) => _Row(e: _rows[i])),
                ),
              if (!pinHeader && _rows.isNotEmpty) SliverToBoxAdapter(child: reference),
            ]);
          })),
    );
  }
}

class _LegendBar extends StatelessWidget {
  const _LegendBar();
  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kBorder),
      ),
      child: Row(
        children: const [
          _LegendChip(label: 'DN / NPS', color: _kMuted),
          _LegendChip(label: 'LR 90°', color: _kOrange),
          _LegendChip(label: 'SR 90°', color: _kAccent),
          _LegendChip(label: 'LR 45°', color: _kSec),
        ],
      ),
    );
  }
}

class _LegendChip extends StatelessWidget {
  final String label;
  final Color color;
  const _LegendChip({required this.label, required this.color});
  @override
  Widget build(BuildContext context) => Expanded(
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
      );
}

class _Row extends StatelessWidget {
  final ElbowTakeout e;
  const _Row({required this.e});

  @override
  Widget build(BuildContext context) {
    final colors = fitterTableColors(context);
    void openDetails() => showFitterSizeSheet(
          context,
          title: 'DN ${e.dn} · NPS ${e.nps}"',
          subtitle: context.tr(
              pl: 'Od osi do czoła kolana · ASME B16.9',
              en: 'Elbow centre to face · ASME B16.9'),
          readings: [
            (
              context.tr(pl: 'Długi promień · 90°', en: 'Long radius · 90°'),
              '${e.lr90} mm'
            ),
            (
              context.tr(pl: 'Krótki promień · 90°', en: 'Short radius · 90°'),
              e.sr90 == null ? null : '${e.sr90} mm'
            ),
            (
              context.tr(pl: 'Długi promień · 45°', en: 'Long radius · 45°'),
              '${e.lr45} mm'
            ),
          ],
        );

    return FitterSizeRow(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      onTap: openDetails,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // DN + actual elbow size (NPS) on one prominent line so the
                // fitter sees the pipe size at a glance without scanning
                // a second muted row.
                Text(
                  'DN${e.dn}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  'NPS ${e.nps}"',
                  style: TextStyle(color: colors.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          _Cell(
              onTap: openDetails,
              value: '${e.lr90}',
              unit: 'mm',
              color: colors.orange),
          // B16.9 has no short radius elbow below NPS 1 (DN25) — show a dash,
          // never a made-up number.
          if (e.sr90 == null)
            _Cell(
              onTap: openDetails,
              value: '—',
              unit: context.tr(pl: 'brak', en: 'n/a'),
              color: colors.muted,
              copyable: false,
            )
          else
            _Cell(
                onTap: openDetails,
                value: '${e.sr90}',
                unit: 'mm',
                color: colors.blue),
          _Cell(
              onTap: openDetails,
              value: '${e.lr45}',
              unit: 'mm',
              color: colors.muted),
        ],
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  final VoidCallback onTap;
  final String value;
  final String unit;
  final Color color;
  final bool copyable;
  const _Cell({
    required this.onTap,
    required this.value,
    required this.unit,
    required this.color,
    this.copyable = true,
  });
  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        children: [
          Text(value,
              style: TextStyle(
                  color: color, fontSize: 16, fontWeight: FontWeight.w800)),
          Text(unit,
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 10,
                  height: 1)),
        ],
      ),
    );
    return Expanded(
      child: copyable
          ? CopyOnLongPress(
              onTap: onTap, value: value, label: 'centre–face', child: body)
          : body,
    );
  }
}
