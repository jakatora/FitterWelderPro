import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';

import '../assistant/core/tool_bridge.dart';
import '../database/tandem_tig_param_dao.dart';
import '../domain/welding/tandem_currents.dart';
import '../i18n/app_language.dart';
import '../models/tandem_tig_param.dart';
import '../services/tandem_tig_estimate.dart';
import 'welder_pipes_screen.dart';
import '../widgets/help_button.dart';
import '../widgets/number_field.dart';
import '../widgets/workspace_body.dart';
import '../widgets/field_pair.dart';
import '../widgets/empty_state.dart';
import '../widgets/field_caption.dart';

/// WELDER -> Zbiorniki
///
/// - Tandem TIG (2 osoby): zewnętrzny z drutem (większy prąd), wewnętrzny bez drutu (mniejszy).
/// - "Startowe" (read-only): punkty startowe tandemu, user nie może ich usuwać.
class WelderTanksScreen extends StatefulWidget {
  const WelderTanksScreen({super.key});

  @override
  State<WelderTanksScreen> createState() => _WelderTanksScreenState();
}

class _WelderTanksScreenState extends State<WelderTanksScreen> with SingleTickerProviderStateMixin {
  late final TabController _tab;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(_tr('Parametry zbiorników', 'Tank parameters')),
        actions: [
          HelpButton(help: kHelpWelderTanks),
          IconButton(
            tooltip: _tr('Przejdź do Rury (AMP/Gazy/Startowe)', 'Go to Pipes (AMP/Gases/Starting points)'),
            icon: const Icon(Icons.swap_horiz),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const WelderPipesScreen())),
          ),
        ],
        bottom: TabBar(
          controller: _tab,
          tabs: [
            const Tab(text: 'Tandem'),
            Tab(text: _tr('Startowe', 'Starting points')),
          ],
        ),
      ),
      body: WorkspaceBody(child: TabBarView(
        controller: _tab,
        children: const [
          _TandemTab(),
          _ApprovedTab(),
        ],
      )),
    );
  }
}

class _TandemTab extends StatefulWidget {
  const _TandemTab();

  @override
  State<_TandemTab> createState() => _TandemTabState();
}

class _TandemTabState extends State<_TandemTab>
    with ToolHandleHost<_TandemTab>
    implements InputToolHandle {
  final _dao = TandemTigParamDao();
  (double, double, String, String, double?, double?)? _lastInput;
  Future<TandemEstimate>? _estimate;

  @override
  String get toolId => 'welder_tanks';
  @override
  Set<String> get supportedFields =>
      const {'t1_mm', 't2_mm', 'position', 'joint_type', 'gap_mm', 'land_mm'};
  @override
  Map<String, Object?> get inputFields => Map.unmodifiable({
        't1_mm': parseDecimal(_t1Ctrl.text),
        't2_mm': parseDecimal(_t2Ctrl.text),
        'position': _position,
        'joint_type': _jointType,
        'gap_mm': parseDecimal(_gapCtrl.text),
        'land_mm': _land,
      });

  @override
  void initState() {
    super.initState();
    markReady();
  }

  /// Asystent: grubości, pozycja, złącze (+ szczelina albo land).
  @override
  Future<Set<String>> apply(Map<String, Object?> fields) async {
    if (!mounted || fields.keys.any((k) => !supportedFields.contains(k))) {
      return fields.keys.toSet();
    }
    bool positive(Object? v) => v is num && v.isFinite && v > 0;
    final joint = fields['joint_type'];
    final rejected = <String>{
      if (!positive(fields['t1_mm'])) 't1_mm',
      if (!positive(fields['t2_mm'])) 't2_mm',
      if (fields['position'] != 'HORIZONTAL' && fields['position'] != 'VERTICAL')
        'position',
      if (joint != 'BUTT' && joint != 'GAP' && joint != 'BEVEL') 'joint_type',
      if (joint == 'GAP' && !positive(fields['gap_mm'])) 'gap_mm',
      if (joint == 'BEVEL' && !const [1, 2, 3].contains(fields['land_mm']))
        'land_mm',
    };
    if (rejected.isNotEmpty) return rejected;
    setState(() {
      _t1Ctrl.text = (fields['t1_mm'] as num).toString();
      _t2Ctrl.text = (fields['t2_mm'] as num).toString();
      _position = fields['position'] as String;
      _jointType = joint as String;
      _gapCtrl.text = joint == 'GAP'
          ? (fields['gap_mm'] as num).toString()
          : '0.0';
      if (joint == 'BEVEL') _land = (fields['land_mm'] as num).toDouble();
    });
    return {};
  }

  String _position = 'HORIZONTAL';
  String _jointType = 'BUTT';
  double _land = 3.0;
  final _gapCtrl = TextEditingController(text: '0.0');

  final _t1Ctrl = TextEditingController(text: '3.0');
  final _t2Ctrl = TextEditingController(text: '3.0');

  double _parseD(String s) => parseDecimal(s) ?? 0.0;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void dispose() {
    _t1Ctrl.dispose();
    _t2Ctrl.dispose();
    _gapCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t1 = _parseD(_t1Ctrl.text);
    final t2 = _parseD(_t2Ctrl.text);
    final gap = parseDecimal(_gapCtrl.text);

    return ListView(
      padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        Card(
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_tr('Tandem TIG · stal nierdzewna', 'Tandem TIG · stainless steel'), style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                SegmentedButton<String>(
                  segments: [
                    ButtonSegment(value: 'VERTICAL', label: Text(_tr('Pion', 'Vertical'))),
                    ButtonSegment(value: 'HORIZONTAL', label: Text(_tr('Poziom', 'Horizontal'))),
                  ],
                  selected: {_position},
                  onSelectionChanged: (s) => setState(() => _position = s.first),
                  // Glove-friendly: ensure 48dp minimum hit target for gloved fingertips.
                  style: ButtonStyle(
                    minimumSize: WidgetStateProperty.all(const Size(48, 48)),
                    tapTargetSize: MaterialTapTargetSize.padded,
                  ),
                ),
                const SizedBox(height: 10),
                FieldPair(
                  left: FieldCaption(
                    label: _tr('Ścianka 1 (t1) [mm]', 'Wall 1 (t1) [mm]'),
                    builder: (fieldLabel, _) => TextField(
                      controller: _t1Ctrl,
                      keyboardType: numberKeyboard(),
                      inputFormatters: numberInputFormatters(),
                      decoration: InputDecoration(labelText: fieldLabel),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  right: FieldCaption(
                    label: _tr('Ścianka 2 (t2) [mm]', 'Wall 2 (t2) [mm]'),
                    builder: (fieldLabel, _) => TextField(
                      controller: _t2Ctrl,
                      keyboardType: numberKeyboard(),
                      inputFormatters: numberInputFormatters(),
                      decoration: InputDecoration(labelText: fieldLabel),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                FieldCaption(
                  label: _tr('Typ złącza', 'Joint type'),
                  builder: (fieldLabel, _) => DropdownButtonFormField<String>(
                    isDense: !FieldCaption.expandedFor(context),
                    itemHeight: FieldCaption.expandedFor(context)
                        ? null
                        : kMinInteractiveDimension,
                    key: ValueKey('tandem-joint-$_jointType'),
                    initialValue: _jointType,
                    isExpanded: true,
                    items: [
                      DropdownMenuItem(
                        value: 'BUTT',
                        child: Text(_tr('Na styk (bez szczeliny)', 'Butt joint (no gap)')),
                      ),
                      DropdownMenuItem(
                        value: 'GAP',
                        child: Text(_tr('Na szczelinę', 'Gap joint')),
                      ),
                      DropdownMenuItem(
                        value: 'BEVEL',
                        child: Text(_tr('Fazowane (land)', 'Bevelled (land)')),
                      ),
                    ],
                    onChanged: (v) => setState(() {
                      _jointType = v ?? 'BUTT';
                      if (_jointType == 'GAP' && _parseD(_gapCtrl.text) <= 0) {
                        _gapCtrl.text = '3.0';
                      }
                      if (_jointType == 'BUTT') {
                        _gapCtrl.text = '0.0';
                      }
                    }),
                    decoration: InputDecoration(labelText: fieldLabel),
                  ),
                ),
                if (_jointType != 'BUTT') ...[
                  const SizedBox(height: 10),
                  FieldCaption(
                    label: _tr('Szczelina [mm]', 'Gap [mm]'),
                    builder: (fieldLabel, _) => TextField(
                      controller: _gapCtrl,
                      keyboardType: numberKeyboard(),
                      inputFormatters: numberInputFormatters(),
                      decoration: InputDecoration(labelText: fieldLabel),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
                if (_jointType == 'BEVEL') ...[
                  const SizedBox(height: 10),
                  FieldCaption(
                    label: _tr('Land (mm)', 'Land (mm)'),
                    builder: (fieldLabel, _) => DropdownButtonFormField<double>(
                      isDense: !FieldCaption.expandedFor(context),
                      itemHeight: FieldCaption.expandedFor(context)
                          ? null
                          : kMinInteractiveDimension,
                      key: ValueKey('tandem-land-$_land'),
                      initialValue: _land,
                      isExpanded: true,
                      items: const [
                        DropdownMenuItem(value: 1.0, child: Text('Land 1 mm')),
                        DropdownMenuItem(value: 2.0, child: Text('Land 2 mm')),
                        DropdownMenuItem(value: 3.0, child: Text('Land 3 mm')),
                      ],
                      onChanged: (v) => setState(() => _land = v ?? 3.0),
                      decoration: InputDecoration(labelText: fieldLabel),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        _resultView(t1, t2, gap),
      ],
    );
  }

  Widget _resultView(double t1, double t2, double? gap) {
    final requiresGap = _jointType == 'GAP';
    final validGap = _jointType == 'BUTT' ||
        (gap != null && gap.isFinite && (requiresGap ? gap > 0 : gap >= 0));
    if (!(t1.isFinite && t1 > 0 && t2.isFinite && t2 > 0) || !validGap) {
      final message = !validGap
          ? _tr(
              requiresGap ? 'Podaj szczelinę większą od zera.' : 'Podaj szczelinę w milimetrach (może wynosić 0).',
              requiresGap ? 'Enter a gap greater than zero.' : 'Enter the gap in millimetres (zero is allowed).',
            )
          : _tr('Podaj grubości obu ścianek większe od zera.', 'Enter positive thicknesses for both walls.');
      return _TandemResultCard(result: _TandemResult.none(message));
    }
    final land = _jointType == 'BEVEL' ? _land : null;
    final effectiveGap = _jointType == 'BUTT' ? null : gap;
    final input = (t1, t2, _position, _jointType, land, effectiveGap);
    if (_lastInput != input) {
      _lastInput = input;
      _estimate = estimateTandemFromApproved(
        dao: _dao,
        t1: t1,
        t2: t2,
        position: _position,
        jointType: _jointType,
        landMm: land,
        gapMm: effectiveGap,
      );
    }
    return FutureBuilder<TandemEstimate>(
      future: _estimate,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return LinearProgressIndicator(
            semanticsLabel: _tr('Obliczanie prądów', 'Calculating currents'),
          );
        }
        if (snap.hasError) {
          return Card(
            child: EmptyState(
              icon: Icons.sync_problem,
              title: _tr('Nie udało się odczytać punktów startowych.', 'Could not load the starting points.'),
              actionLabel: _tr('Spróbuj ponownie', 'Try again'),
              actionIcon: Icons.refresh,
              onAction: () => setState(() => _lastInput = null),
            ),
          );
        }
        final estimate = snap.requireData;
        return _TandemResultCard(
          result: _TandemResult(est: estimate, source: describeTandem(estimate)),
        );
      },
    );
  }

  static String _trStatic(String pl, String en) => AppLanguageController.isEnglish ? en : pl;

  static String _fmtPair(double t1, double? t2) {
    final b = (t2 ?? t1);
    // Locale-aware decimal: PL welders read "3,0" on calipers/drawings, EN keep ".".
    final dec = AppLanguageController.isEnglish ? '.' : ',';
    final a = t1.toStringAsFixed(1).replaceAll('.', dec);
    if ((b - t1).abs() < 0.0001) return '$a/$a mm';
    return '$a/${b.toStringAsFixed(1).replaceAll('.', dec)} mm';
  }

  static String _fmtMm(double v) {
    final dec = AppLanguageController.isEnglish ? '.' : ',';
    return v.toStringAsFixed(1).replaceAll('.', dec);
  }

  static String _ptLine(TandemPoint p) =>
      '${_fmtPair(p.t1, p.t2)} → ${p.outsideA.toStringAsFixed(0)}/${p.insideA.toStringAsFixed(0)} A';

  /// Opis pochodzenia wyniku (widoczny pod liczbą).
  static String describeTandem(TandemEstimate e) {
    final lines = <String>[];
    switch (e.status) {
      case TandemStatus.exact:
        lines.add('${_trStatic('Punkt startowy dla tej pary', 'Starting point for this pair')}: ${_ptLine(e.low!)}');
      case TandemStatus.sameEffective:
        lines.add(_trStatic(
          'Brak wpisu dla tej pary t1/t2 — użyto punktu o tej samej grubości efektywnej t = max(t1, t2) = ${_fmtMm(e.effMm)} mm: ${_ptLine(e.low!)}',
          'No entry for this t1/t2 pair — used the point with the same effective thickness t = max(t1, t2) = ${_fmtMm(e.effMm)} mm: ${_ptLine(e.low!)}',
        ));
      case TandemStatus.interpolated:
        lines.add(_trStatic(
          'Interpolacja liniowa po t = max(t1, t2) = ${_fmtMm(e.effMm)} mm między punktami startowymi: ${_ptLine(e.low!)} oraz ${_ptLine(e.high!)} (k = ${e.k!.toStringAsFixed(2)})',
          'Linear interpolation by t = max(t1, t2) = ${_fmtMm(e.effMm)} mm between starting points: ${_ptLine(e.low!)} and ${_ptLine(e.high!)} (k = ${e.k!.toStringAsFixed(2)})',
        ));
      case TandemStatus.scaledFromHorizontal:
        final v = e.verticalRef!;
        final h = e.horizontalRef!;
        lines.add(_trStatic(
          'Pion: brak własnego wpisu — poziom ${e.horizontal!.outsideA!.toStringAsFixed(0)}/${e.horizontal!.insideA!.toStringAsFixed(0)} A przeskalowany parą odniesienia ${_fmtPair(v.t1, v.t2)}: zewn. × ${v.outsideA.toStringAsFixed(0)}/${h.outsideA.toStringAsFixed(0)}, wewn. × ${v.insideA.toStringAsFixed(0)}/${h.insideA.toStringAsFixed(0)}.',
          'Vertical: no own entry — horizontal ${e.horizontal!.outsideA!.toStringAsFixed(0)}/${e.horizontal!.insideA!.toStringAsFixed(0)} A scaled by the reference pair ${_fmtPair(v.t1, v.t2)}: OUT × ${v.outsideA.toStringAsFixed(0)}/${h.outsideA.toStringAsFixed(0)}, IN × ${v.insideA.toStringAsFixed(0)}/${h.insideA.toStringAsFixed(0)}.',
        ));
      case TandemStatus.outOfRange:
        final range = (e.minEffMm! - e.maxEffMm!).abs() < 0.0001
            ? '${_fmtMm(e.minEffMm!)} mm'
            : '${_fmtMm(e.minEffMm!)}–${_fmtMm(e.maxEffMm!)} mm';
        lines.add(_trStatic(
          'Brak danych dla tej grubości: t = max(t1, t2) = ${_fmtMm(e.effMm)} mm, a punkty startowe obejmują t = $range. Aplikacja nie ekstrapoluje — ustal prąd na próbce i wpisz go do WPS.',
          'No data for this thickness: t = max(t1, t2) = ${_fmtMm(e.effMm)} mm, while the starting points cover t = $range. The app does not extrapolate — set the current on a test piece and record it in the WPS.',
        ));
      case TandemStatus.noData:
        lines.add(_trStatic(
          'Brak danych dla tej pozycji i złącza. Aplikacja nie zgaduje prądu — ustal go na próbce i wpisz do WPS.',
          'No data for this position and joint. The app does not guess the current — set it on a test piece and record it in the WPS.',
        ));
    }
    if (e.hasResult && e.nonMonotonic) {
      lines.add(_trStatic(
        'Uwaga: w danych prąd maleje przy rosnącej grubości w tym przedziale — punkty startowe są ze sobą sprzeczne. Sprawdź na próbce.',
        'Warning: in the data the current drops as thickness grows in this range — the starting points contradict each other. Check on a test piece.',
      ));
    }
    if (e.hasResult && e.conflicting) {
      lines.add(_trStatic(
        'Uwaga: kilka punktów o tej samej grubości ma różne prądy — pokazano średnią.',
        'Warning: several points with the same thickness have different currents — the average is shown.',
      ));
    }
    return lines.join('\n');
  }
}

class _ApprovedTab extends StatefulWidget {
  const _ApprovedTab();

  @override
  State<_ApprovedTab> createState() => _ApprovedTabState();
}

class _ApprovedTabState extends State<_ApprovedTab> {
  final _dao = TandemTigParamDao();
  final _q = TextEditingController();
  late Future<List<TandemTigParam>> _points = _dao.listApproved(materialGroup: 'SS');

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<TandemTigParam>>(
      future: _points,
      builder: (context, snap) {
        final items = snap.data ?? const <TandemTigParam>[];
        final query = _q.text.trim().toLowerCase();
        final normalizedQuery = query.replaceAll(',', '.');
        final filtered = items.where((p) {
          if (query.isEmpty) return true;
          final landTxt = (p.landMm ?? 0).toStringAsFixed(0);
          final gapTxt = (p.gapMm ?? 0).toStringAsFixed(1);
          final hay = '${_pos(p.position)} ${_jt(p)} ${p.position} ${p.jointType} land=$landTxt gap=$gapTxt ${p.wallThicknessMm} ${p.wallThickness2Mm ?? p.wallThicknessMm} ${p.outsideAmps} ${p.insideAmps} ${p.note ?? ''}'.toLowerCase();
          return hay.replaceAll(',', '.').contains(normalizedQuery);
        }).toList();

        return ListView(
          padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
          children: [
            FieldCaption(
              label: _tr('Szukaj punktu startowego', 'Search starting points'),
              builder: (fieldLabel, _) => TextField(
                controller: _q,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: fieldLabel,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(height: 12),
            if (snap.connectionState != ConnectionState.done)
              const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
            else if (snap.hasError)
              EmptyState(
                icon: Icons.sync_problem,
                title: _tr('Nie udało się odczytać punktów startowych.', 'Could not load the starting points.'),
                actionLabel: _tr('Spróbuj ponownie', 'Try again'),
                actionIcon: Icons.refresh,
                onAction: () => setState(() { _points = _dao.listApproved(materialGroup: 'SS'); }),
              )
            else if (filtered.isEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        query.isEmpty ? Icons.list_alt_outlined : Icons.search_off,
                        size: 48,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        query.isEmpty
                            ? _tr('Brak punktów startowych dla zbiorników.', 'No starting points for tanks.')
                            : _tr('Brak wyników dla "$query".', 'No results for "$query".'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        query.isEmpty
                            ? _tr('Punkty startowe są tylko do odczytu (to nie WPS). Użyj zakładki "Tandem", aby policzyć prądy z grubości ścianek.', 'Starting points are read-only (not a WPS). Use the "Tandem" tab to calculate amps from wall thicknesses.')
                            : _tr('Wyszukaj po pozycji (np. pion), grubości (np. 3,0) lub prądzie.', 'Clear the search field or try other terms (e.g. "Vertical", "BUTT", "3.0").'),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Theme.of(context).colorScheme.outline),
                      ),
                      if (query.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        TextButton.icon(
                          onPressed: () {
                            _q.clear();
                            setState(() {});
                          },
                          icon: const Icon(Icons.clear),
                          label: Text(_tr('Wyczyść', 'Clear')),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            for (final p in filtered)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.tune),
                  title: Text('${_pos(p.position)} | ${_pair(p.wallThicknessMm, p.wallThickness2Mm)} | ${_jt(p)}'),
                  subtitle: Text('${_tr('Zewn.', 'OUT')} ${p.outsideAmps.toStringAsFixed(0)} A | ${_tr('Wewn.', 'IN')} ${p.insideAmps.toStringAsFixed(0)} A${(p.note ?? '').trim().isNotEmpty ? "\n${p.note}" : ""}'),
                  isThreeLine: true,
                ),
              ),
          ],
        );
      },
    );
  }

  static String _pos(String p) => p == 'VERTICAL' ? (AppLanguageController.isEnglish ? 'Vertical' : 'Pion') : (AppLanguageController.isEnglish ? 'Horizontal' : 'Poziom');

  static String _pair(double t1, double? t2) {
    final b = (t2 ?? t1);
    if ((b - t1).abs() < 0.0001) return '${t1.toStringAsFixed(1)}/${t1.toStringAsFixed(1)}';
    return '${t1.toStringAsFixed(1)}/${b.toStringAsFixed(1)}';
  }

  static String _jt(TandemTigParam p) {
    if (p.jointType == 'BEVEL') return '${AppLanguageController.isEnglish ? 'Bevel' : 'Faza'} land=${(p.landMm ?? 0).toStringAsFixed(0)}';
    if (p.jointType == 'GAP') return AppLanguageController.isEnglish ? 'Gap' : 'Szczelina';
    return AppLanguageController.isEnglish ? 'Butt joint' : 'Na styk';
  }
}

class _TandemResultCard extends StatelessWidget {
  final _TandemResult result;
  const _TandemResultCard({required this.result});

  void _showFormulaInfo(BuildContext context) {
    final isEn = AppLanguageController.isEnglish;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isEn ? 'How is this calculated?' : 'Skąd wynik?'),
        content: SingleChildScrollView(
          child: Text(
            isEn
                ? 'Tandem TIG (2 welders) on SS tanks. Units: amps [A], thickness [mm].\n\n'
                    '1) Effective thickness: t = max(t1, t2).\n'
                    '2) If a starting point matches exactly (position, joint, t1/t2, land, gap) -> its OUT/IN amps are used as-is.\n'
                    '3) Otherwise -> linear interpolation by t between the two neighbouring starting points — ONLY inside the range of the data.\n'
                    '4) Vertical without its own point -> Horizontal first, then scaled by the reference pair that exists in both positions (today 3/3 mm: V 70/40 A, H 140/72 A).\n'
                    '5) Outside the data range, or with no data for the filter, there is NO number: set the current on a test piece and record it in the WPS.\n'
                    '6) If the data show the current dropping as thickness grows, the result gets a warning.\n\n'
                    'OUT = wire-fed outer torch (higher current). IN = inner torch without wire (lower current).\n'
                    'These are starting values — the WPS is binding.'
                : 'Tandem TIG (2 spawaczy) na zbiornikach SS. Jednostki: amper [A], grubość [mm].\n\n'
                    '1) Grubość efektywna: t = max(t1, t2).\n'
                    '2) Jeśli istnieje punkt startowy dokładnie pasujący (pozycja, złącze, t1/t2, land, szczelina) -> jego prądy OUT/IN używamy wprost.\n'
                    '3) W przeciwnym razie -> interpolacja liniowa po t między dwoma sąsiednimi punktami — TYLKO w zakresie danych.\n'
                    '4) Pion bez własnego punktu -> najpierw Poziom, potem skalowanie parą odniesienia obecną w obu pozycjach (dziś 3/3 mm: Pion 70/40 A, Poziom 140/72 A).\n'
                    '5) Poza zakresem danych albo bez danych dla filtra NIE ma liczby: ustal prąd na próbce i wpisz go do WPS.\n'
                    '6) Jeśli w danych prąd maleje przy rosnącej grubości, wynik dostaje ostrzeżenie.\n\n'
                    'Zewn. = palnik zewnętrzny z drutem (większy prąd). Wewn. = palnik wewnętrzny bez drutu (mniejszy).\n'
                    'To wartości startowe — wiąże WPS.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = result.est;
    final has = e != null && e.hasResult;
    final warn = e != null && e.hasResult && (e.nonMonotonic || e.conflicting);
    final alert = (e != null && !has) || warn;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.tr(pl: 'Prądy palników', en: 'Torch currents'),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.info_outline),
                  tooltip: context.tr(pl: 'Jak liczymy ten wynik?', en: 'How is this calculated?'),
                  onPressed: () => _showFormulaInfo(context),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FieldPair(
                minColumnWidth: 124,
                left: _CurrentReading(
                  key: const ValueKey('tandem-out'),
                  side: context.tr(pl: 'Zewnętrzny', en: 'Outside'),
                  feed: context.tr(pl: 'z drutem', en: 'with wire'),
                  amps: has ? e.outsideA : null,
                ),
                right: _CurrentReading(
                  key: const ValueKey('tandem-in'),
                  side: context.tr(pl: 'Wewnętrzny', en: 'Inside'),
                  feed: context.tr(pl: 'bez drutu', en: 'without wire'),
                  amps: has ? e.insideA : null,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                result.source,
                style: TextStyle(
                  color: alert ? scheme.error : null,
                  fontWeight: alert ? FontWeight.w600 : null,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                context.tr(
                  pl: 'Wartości startowe z danych użytkownika, nie kwalifikacja. Wiąże WPS — sprawdź na próbce.',
                  en: 'Starting values from user data, not a qualification. The WPS is binding — check on a test piece.',
                ),
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CurrentReading extends StatelessWidget {
  final String side;
  final String feed;
  final double? amps;
  const _CurrentReading({super.key, required this.side, required this.feed, required this.amps});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final display = amps == null ? '—' : '${amps!.toStringAsFixed(0)} A';
    return Semantics(
      label: '$side, $feed, $display',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(side, style: theme.textTheme.labelLarge),
              Text(display, style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: amps == null ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.primary,
              )),
              Text(feed, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      ),
    );
  }
}

class _TandemResult {
  final TandemEstimate? est;
  final String source;
  const _TandemResult({required this.est, required this.source});
  const _TandemResult.none(this.source) : est = null;
}

/// Opis pochodzenia wyniku tandemu (ten sam tekst co pod liczbą na ekranie).
String describeTandemEstimate(TandemEstimate e) => _TandemTabState.describeTandem(e);
