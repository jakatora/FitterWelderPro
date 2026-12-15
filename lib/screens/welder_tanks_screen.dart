import '../widgets/workshop_app_bar.dart';
import '../utils/clipboard_helper.dart';
import 'package:flutter/material.dart';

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
  TandemTigParam? _starter;
  int _revision = 0;

  void _usePoint(TandemTigParam p) {
    FocusScope.of(context).unfocus();
    setState(() {
      _starter = p;
      _revision++;
    });
    _tab.animateTo(0);
  }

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
        children: [
          _TandemTab(key: ValueKey(_revision), starter: _starter),
          _ApprovedTab(onUse: _usePoint),
        ],
      )),
    );
  }
}

class _TandemTab extends StatefulWidget {
  final TandemTigParam? starter;
  const _TandemTab({super.key, required this.starter});

  @override
  State<_TandemTab> createState() => _TandemTabState();
}

class _TandemTabState extends State<_TandemTab> {
  final _dao = TandemTigParamDao();
  (double, double, String, String, double?, double?)? _lastInput;
  Future<TandemEstimate>? _estimate;

  String _position = 'HORIZONTAL';
  String _jointType = 'BUTT';
  double _land = 3.0;
  final _gapCtrl = TextEditingController(text: '0.0');

  final _t1Ctrl = TextEditingController(text: '3.0');
  final _t2Ctrl = TextEditingController(text: '3.0');

  @override
  void initState() {
    super.initState();
    final p = widget.starter;
    if (p == null) return;
    _position = p.position;
    _jointType = p.jointType;
    _t1Ctrl.text = _fmtMm(p.wallThicknessMm);
    _t2Ctrl.text = _fmtMm(p.wallThickness2Mm ?? p.wallThicknessMm);
    _gapCtrl.text = _fmtMm(p.gapMm ?? 0);
    _land = p.landMm ?? 3;
  }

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
                        child: Text(_tr('Fazowane', 'Bevelled (land)')),
                      ),
                    ],
                    onChanged: (v) => setState(() {
                      _jointType = v ?? 'BUTT';
                      if (_jointType == 'GAP' && _parseD(_gapCtrl.text) <= 0) {
                        _gapCtrl.clear();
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
                    label: _tr('Próg fazy (mm)', 'Root face (mm)'),
                    builder: (fieldLabel, _) => DropdownButtonFormField<double>(
                      isDense: !FieldCaption.expandedFor(context),
                      itemHeight: FieldCaption.expandedFor(context)
                          ? null
                          : kMinInteractiveDimension,
                      key: ValueKey('tandem-land-$_land'),
                      initialValue: _land,
                      isExpanded: true,
                      items: [
                        for (final value in <double>{1, 2, 3, _land})
                          DropdownMenuItem(value: value, child: Text('${_fmtMm(value)} mm')),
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
    if (land != null && (land >= t1 || land >= t2)) {
      return _TandemResultCard(result: _TandemResult.none(_tr(
          'Próg fazy musi być mniejszy od grubości obu ścianek.',
          'The root face must be smaller than both wall thicknesses.')));
    }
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
        final source = describeTandem(estimate);
        final position = _position == 'VERTICAL' ? _tr('Pion', 'Vertical') : _tr('Poziom', 'Horizontal');
        final joint = [
          if (land != null) _tr('Faza · próg ${_fmtMm(land)} mm', 'Bevel · land ${_fmtMm(land)} mm'),
          if (effectiveGap == null) _tr('Na styk', 'Butt joint')
          else _tr('Szczelina ${_fmtMm(effectiveGap)} mm', 'Gap ${_fmtMm(effectiveGap)} mm'),
        ].join(' · ');
        final summary = '$position · ${_fmtPair(t1, t2)} · $joint';
        return _TandemResultCard(
          result: _TandemResult(est: estimate, source: source),
          summary: summary,
        );
      },
    );
  }

  static String _trStatic(String pl, String en) => AppLanguageController.isEnglish ? en : pl;

  static String _fmtPair(double t1, double? t2) {
    final b = (t2 ?? t1);
    return '${_fmtMm(t1)}/${_fmtMm(b)} mm';
  }

  static String _fmtMm(double v) {
    final dec = AppLanguageController.isEnglish ? '.' : ',';
    final fixed = v.toStringAsFixed(1);
    return (double.tryParse(fixed) == v ? fixed : v.toString()).replaceAll('.', dec);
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
        if (e.conflicting) {
          return _trStatic('Sprzeczne wpisy dla tej samej pary ścianek. Sprawdź WPS.',
              'Conflicting records for the same wall pair. Check the WPS.');
        }
        lines.add(_trStatic(
          'Brak danych dla tych ścianek i złącza. Porównaj wymiary, pozycję i szczelinę w zakładce „Startowe”.',
          'No data for these walls and joint. Compare dimensions, position and gap in Starting points.',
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
  final ValueChanged<TandemTigParam> onUse;
  const _ApprovedTab({required this.onUse});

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
        final dims = RegExp(r'^([0-9.]+)\s*[/×x]\s*([0-9.]+)$')
            .firstMatch(normalizedQuery);
        final filtered = items.where((p) {
          if (dims != null) {
            final a = parseDecimal(dims[1]);
            final b = parseDecimal(dims[2]);
            final w = p.wallThickness2Mm ?? p.wallThicknessMm;
            return (a == p.wallThicknessMm && b == w) ||
                (a == w && b == p.wallThicknessMm);
          }
          if (query.isEmpty) return true;
          final landTxt = (p.landMm ?? 0).toStringAsFixed(0);
          final gapTxt = (p.gapMm ?? 0).toStringAsFixed(1);
          final hay = '${_pos(p.position)} ${_jt(p)} ${p.position} ${p.jointType} land=$landTxt gap=$gapTxt ${p.wallThicknessMm} ${p.wallThickness2Mm ?? p.wallThicknessMm} ${p.outsideAmps} ${p.insideAmps} ${_note(p)}'.toLowerCase();
          final text = hay.replaceAll(',', '.');
          return normalizedQuery.split(RegExp(r'\s+')).every(text.contains);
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
                  hintText: _tr('Np. 8,7 / 10', 'E.g. 8.7 / 10'),
                  suffixIcon: query.isEmpty ? null : IconButton(
                    tooltip: _tr('Wyczyść', 'Clear'), icon: const Icon(Icons.clear),
                    onPressed: () => setState(_q.clear)),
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
            if (filtered.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_tr('Dotknij pozycji, aby wczytać wymiary i złącze. Wiąże WPS.',
                    'Tap a row to load the walls and joint. Follow the WPS.'),
                    style: Theme.of(context).textTheme.bodySmall),
              ),
            for (final p in filtered)
              Card(
                child: ListTile(
                  key: ValueKey(p.id),
                  onTap: () => widget.onUse(p),
                  trailing: const Icon(Icons.chevron_right),
                  title: Text('${_pos(p.position)} · ${_TandemTabState._fmtPair(p.wallThicknessMm, p.wallThickness2Mm)}'),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_jt(p)),
                      Text('${_tr('Zewn.', 'OUT')} ${p.outsideAmps.toStringAsFixed(0)} A  ·  ${_tr('Wewn.', 'IN')} ${p.insideAmps.toStringAsFixed(0)} A',
                        style: TextStyle(color: Theme.of(context).colorScheme.primary,
                            fontWeight: FontWeight.w700)),
                      if (_note(p).isNotEmpty) Text(_note(p)),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  static String _pos(String p) => p == 'VERTICAL' ? (AppLanguageController.isEnglish ? 'Vertical' : 'Pion') : (AppLanguageController.isEnglish ? 'Horizontal' : 'Poziom');

  static String _note(TandemTigParam p) {
    final note = p.note?.trim() ?? '';
    // Legacy seed notes repeat the numbers in Polish and incorrectly imply
    // procedure approval. Keep the original data and custom notes intact.
    if (p.id.startsWith('APPROVED_TANDEM_') && note.startsWith('Zatwierdzone:')) {
      return '';
    }
    return note;
  }

  String _jt(TandemTigParam p) {
    final gap = _TandemTabState._fmtMm(p.gapMm ?? 0);
    if (p.jointType == 'BEVEL') {
      final land = _TandemTabState._fmtMm(p.landMm ?? 0);
      return _tr('Faza · próg $land mm · szczelina $gap mm',
          'Bevel · land $land mm · gap $gap mm');
    }
    if (p.jointType == 'GAP') return _tr('Szczelina $gap mm', 'Gap $gap mm');
    return _tr('Na styk', 'Butt joint');
  }
}

class _TandemResultCard extends StatelessWidget {
  final _TandemResult result;
  final String? summary;
  const _TandemResultCard({required this.result, this.summary});

  void _showFormulaInfo(BuildContext context) {
    final isEn = AppLanguageController.isEnglish;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isEn ? 'How is this calculated?' : 'Skąd wynik?'),
        content: SingleChildScrollView(
          child: Text(
            isEn
                ? 'The outer torch uses wire. The inner torch runs without wire.\n\n'
                    'The calculator looks up the wall pair, position, joint, root face and gap. '
                    'If no exact record exists, the thicker wall sets the reference. '
                    'The app uses a matching thickness or interpolates between neighbours.\n\n'
                    'A vertical estimate may use horizontal data scaled by a pair recorded in both positions. '
                    'Check the source under the result.\n\n'
                    'A dash means missing or inconsistent data. Follow the WPS.'
                : 'Palnik zewnętrzny pracuje z drutem, a wewnętrzny bez drutu.\n\n'
                    'Kalkulator sprawdza obie ścianki, pozycję, typ złącza, próg i szczelinę. '
                    'Jeśli para nie występuje w tabeli, porównuje grubszą ściankę z wpisami '
                    'i w razie potrzeby interpoluje między sąsiednimi punktami.\n\n'
                    'Dla pionu może przeliczyć wynik poziomu na podstawie pary występującej w obu pozycjach. '
                    'Sposób obliczenia znajdziesz pod wynikiem.\n\n'
                    'Kreska oznacza brak lub niespójność danych. Wiąże WPS.',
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
    final alert = !has || warn;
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
            if (summary != null)
              Padding(
                padding: const EdgeInsets.only(right: 8, bottom: 10),
                child: Text(summary!, style: Theme.of(context).textTheme.bodyMedium),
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
                  fontFamilyFallback: const ['Segoe UI', 'Noto Sans'],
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
                  pl: 'Wartości startowe do próby. Wiąże WPS.',
                  en: 'Starting values for a test piece. Follow the WPS.',
                ),
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ),
            if (has && summary != null)
              Padding(
                padding: const EdgeInsets.only(top: 10, right: 8),
                child: OutlinedButton.icon(
                  onPressed: () {
                    final outside = e.outsideA!.toStringAsFixed(0);
                    final inside = e.insideA!.toStringAsFixed(0);
                    copyToClipboard(context, [
                      context.tr(pl: 'Tandem TIG · stal nierdzewna · próba · wiąże WPS',
                          en: 'Tandem TIG · stainless steel · trial · follow the WPS'),
                      summary!,
                      context.tr(pl: 'Zewnętrzny z drutem $outside A · Wewnętrzny bez drutu $inside A',
                          en: 'Outside with wire $outside A · Inside without wire $inside A'),
                      result.source,
                    ].join('\n'));
                  },
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(context.tr(pl: 'Kopiuj wynik', en: 'Copy result')),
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
