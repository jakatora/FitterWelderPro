// ignore_for_file: prefer_const_constructors
import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';

import '../domain/welding/purge.dart';
import '../widgets/field_pair.dart';
import '../domain/welding/pressure_conversion.dart';
import '../domain/welding/shielding_gas.dart';
import '../i18n/app_language.dart';
import '../services/calculation_history.dart';
import '../services/weld_timer_service.dart';
import '../theme/app_theme.dart' show kTextMut;
import '../utils/clipboard_helper.dart';
import '../widgets/help_button.dart';
import '../widgets/number_field.dart';
import '../widgets/workspace_body.dart';
import '../widgets/field_caption.dart';

// All arithmetic of these calculators lives in lib/domain/welding/ — this
// screen only parses the fields and renders the results.
//
// Heat input i podgrzewanie (CE / Seferian) mają jeden ekran: HeatInputScreen
// („Heat input i CE”). Zakładki tego ekranu kiedyś je dublowały — zostały tu
// tylko gaz, formowanie, timer i ciśnienie.

// ── Kolory ────────────────────────────────────────────────────────────────
extension _WelderTheme on BuildContext {
  ColorScheme? get _dark => Theme.of(this).brightness == Brightness.dark ? Theme.of(this).colorScheme : null;
  Color get _kOrange => _dark == null ? const Color(0xFF09695E) : const Color(0xFF8EE6D7);
  Color get _kBlue => _dark?.primary ?? const Color(0xFF316781);
  Color get _kGreen => _dark == null ? const Color(0xFF256949) : const Color(0xFF98DCAF);
  Color get _kRed => _dark?.error ?? const Color(0xFFA63535);
  Color get _kCard => _dark?.surfaceContainerLow ?? const Color(0xFFFFFFFF);
  Color get _kBorder => _dark?.outlineVariant ?? const Color(0xFFD8E3DD);
  Color get _kMuted => _dark?.onSurfaceVariant ?? kTextMut;
  Color get _kSec => _dark?.onSurfaceVariant ?? const Color(0xFF41594F);
  Color get _kText => _dark?.onSurface ?? const Color(0xFF203039);
}

String _precise(double value, {int places = 6}) {
  if (value == 0) return '0';
  if (value.abs() >= 1e12 || value.abs() < 0.000001) {
    return value.toStringAsExponential(6);
  }
  if (double.parse(value.toStringAsFixed(places)) == 0) return value.toStringAsExponential(6);
  return value.toStringAsFixed(places).replaceFirst(RegExp(r'\.?0+$'), '');
}

double? _num(TextEditingController c) =>
    parseDecimal(c.text);

/// Keep-alive tabs can be disposed in a different order than they were
/// visited. Save on leaving a tab so the last calculation stays on top.
mixin _WelderHistory<T extends StatefulWidget> on State<T> {
  late final CalculationRecorder _recorder;
  TabController? _tabs;
  bool _active = false;
  int get historyTab;
  void _tabChanged() {
    final active = _tabs?.index == historyTab;
    if (_active && !active) _recorder.save();
    _active = active;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tabs = DefaultTabController.maybeOf(context);
    if (_tabs == tabs) return;
    _tabs?.removeListener(_tabChanged);
    _tabs = tabs;
    _tabs?.addListener(_tabChanged);
    _tabChanged();
  }

  void _startHistory(String tab, Map<String, TextEditingController> fields,
      Map<String, String>? history, VoidCallback calculate,
      {Map<String, String> Function()? extra}) {
    _recorder = CalculationRecorder(() =>
        CalculationRecord.create('welder_calculators', {
          'tab': tab,
          for (final entry in fields.entries) entry.key: entry.value.text,
          ...?extra?.call(),
        }));
    if (history == null) return;
    for (final entry in fields.entries) {
      entry.value.text = history[entry.key]!;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) calculate();
    });
  }

  void _closeHistory() {
    _tabs?.removeListener(_tabChanged);
    _recorder.dispose();
  }
}

class WelderToolsScreen extends StatefulWidget {
  /// Zakładka otwierana na starcie (jak `FitterToolsScreen(initialTab:)`).
  final int initialTab;
  final Map<String, String>? history;
  const WelderToolsScreen({super.key, this.initialTab = tabGas, this.history});

  static const int tabGas = 0;
  static const int tabPurge = 1;
  static const int tabTimer = 2;
  static const int tabPressure = 3;
  static const int tabCount = 4;

  @override
  State<WelderToolsScreen> createState() => _WelderToolsScreenState();
}

class _WelderToolsScreenState extends State<WelderToolsScreen> {
  final GlobalKey<_WeldTimerTabState> _timerKey = GlobalKey<_WeldTimerTabState>();
  Map<String, String>? _history(String tab) =>
      widget.history?['tab'] == tab ? widget.history : null;
  final _purgeFlow = TextEditingController();
  final _purgeMinutes = TextEditingController();
  final _purgeSeconds = TextEditingController();

  @override
  void dispose() {
    _purgeFlow.dispose();
    _purgeMinutes.dispose();
    _purgeSeconds.dispose();
    super.dispose();
  }

  void _usePurge(BuildContext ctx, String flow, double seconds) {
    FocusScope.of(ctx).unfocus();
    final oldFlow = _purgeFlow.text;
    final oldMinutes = _purgeMinutes.text;
    final oldSeconds = _purgeSeconds.text;
    final total = seconds.ceil();
    final minutes = (total ~/ 60).toString();
    final remainder = (total % 60).toString();
    void update(String q, String min, String sec) {
      _purgeFlow.text = q;
      _purgeMinutes.text = min;
      _purgeSeconds.text = sec;
      _gasKey.currentState?._calc();
    }
    update(flow, minutes, remainder);
    DefaultTabController.of(ctx).animateTo(WelderToolsScreen.tabGas);
    ScaffoldMessenger.of(ctx)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        persist: false,
        content: Text(ctx.tr(
          pl: 'Na spoinę dodano $flow L/min przez ${seconds.ceil()} s.',
          en: 'Added $flow L/min for ${seconds.ceil()} s per weld.',
        )),
        action: SnackBarAction(
          label: ctx.tr(pl: 'Cofnij', en: 'Undo'),
          onPressed: () {
            if (mounted &&
                _purgeFlow.text == flow &&
                _purgeMinutes.text == minutes &&
                _purgeSeconds.text == remainder) {
              update(oldFlow, oldMinutes, oldSeconds);
            }
          },
        ),
      ));
  }

  final _gasKey = GlobalKey<_GasConsumptionTabState>();
  final _purgeKey = GlobalKey<_O2PurgeTabState>();
  final _pressureKey = GlobalKey<_PressureConverterTabState>();

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: WelderToolsScreen.tabCount,
      initialIndex: widget.initialTab.clamp(0, WelderToolsScreen.tabCount - 1),
      child: Builder(builder: (tabContext) {
        return Scaffold(
          appBar: workshopAppBar(context,
            title: Text(context.tr(
                pl: 'Gaz, formowanie i timer', en: 'Gas, purge and timer')),
            actions: [HelpButton(help: kHelpWelderTools)],
            bottom: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelPadding: const EdgeInsets.symmetric(horizontal: 10),
              tabs: [
                Tab(text: context.tr(pl: 'Gaz', en: 'Gas')),
                Tab(text: context.tr(pl: 'Formowanie rur', en: 'Pipe purge')),
                Tab(text: 'Timer'),
                Tab(text: context.tr(pl: 'Ciśnienie', en: 'Pressure')),
              ],
            ),
          ),
          body: WorkspaceBody(child: TabBarView(children: [
            _GasConsumptionTab(key: _gasKey, history: _history('gas'), flow: _purgeFlow,
                minutes: _purgeMinutes, seconds: _purgeSeconds),
            _O2PurgeTab(key: _purgeKey, history: _history('purge'), onUse: (q, s) => _usePurge(tabContext, q, s)),
            _WeldTimerTab(key: _timerKey),
            _PressureConverterTab(key: _pressureKey, history: _history('pressure')),
          ])),
        );
      }),
    );
  }
}

// ── Wspólne widgety ───────────────────────────────────────────────────────
class _NumField extends StatelessWidget {
  final TextEditingController ctrl;
  final String label;
  final String? hint;
  final String? unit;
  final String? helper;
  final VoidCallback? onChanged;
  /// False for whole-number fields (seconds read with int.tryParse).
  final bool decimal;
  final bool readOnly;
  const _NumField({required this.ctrl, required this.label, this.hint, this.unit, this.helper, this.onChanged, this.decimal = true, this.readOnly = false});
  @override
  Widget build(BuildContext context) => FieldCaption(
    label: label,
    helper: helper,
    builder: (fieldLabel, fieldHelper) => TextField(
      key: ValueKey('welder-$label'),
      controller: ctrl,
      readOnly: readOnly,
      keyboardType: numberKeyboard(decimal: decimal),
      inputFormatters: numberInputFormatters(decimal: decimal),
      decoration: InputDecoration(
        labelText: fieldLabel,
        hintText: hint,
        suffixText: unit,
        helperText: fieldHelper,
        helperMaxLines: 3,
      ),
      onChanged: (_) => onChanged?.call(),
    ),
  );
}

class _ResultCard extends StatelessWidget {
  final List<Widget> rows;
  const _ResultCard({required this.rows});
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 4),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      gradient: LinearGradient(colors: [context._kOrange.withValues(alpha: 0.10), context._kOrange.withValues(alpha: 0.03)]),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: context._kOrange.withValues(alpha: 0.3)),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows),
  );
}

class _RRow extends StatelessWidget {
  final String label;
  final String value;
  final bool primary;
  final Color? color;
  const _RRow(this.label, this.value, {this.primary = false, this.color});
  @override
  Widget build(BuildContext context) {
    final formatted = context.language == AppLanguage.pl
        ? value.replaceAllMapped(RegExp(r'(\d)\.(\d)'), (m) => '${m[1]},${m[2]}')
        : value;
    final caption = Text(label, style: TextStyle(fontSize: 12, color: context._kSec));
    final reading = CopyOnLongPress(
      value: formatted,
      label: label.isEmpty ? null : label,
      child: Text(formatted, style: TextStyle(
        fontFeatures: const [FontFeature.tabularFigures()],
        fontSize: primary ? 22 : 14,
        fontWeight: primary ? FontWeight.w800 : FontWeight.w600,
        color: color ?? (primary ? context._kOrange : context._kText),
        letterSpacing: primary ? -0.4 : 0,
      )),
    );
    final stack = FieldCaption.expandedFor(context) ||
        (value.length > (primary ? 8 : 13) &&
          MediaQuery.sizeOf(context).width < 560 * MediaQuery.textScalerOf(context).scale(1));
    return Padding(
      padding: EdgeInsets.symmetric(vertical: stack ? 6 : 3),
      child: stack
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [caption, reading],
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(flex: 3, child: caption),
                const SizedBox(width: 8),
                Flexible(flex: 2, child: reading),
              ],
            ),
    );
  }
}

class _ErrBox extends StatelessWidget {
  final String t;
  const _ErrBox(this.t);
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 8),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(color: context._kRed.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10), border: Border.all(color: context._kRed.withValues(alpha: 0.3))),
    child: Text(t, style: TextStyle(fontSize: 12, color: context._kRed.withValues(alpha: 0.9))),
  );
}

class _InfoBox extends StatelessWidget {
  final String t;
  const _InfoBox(this.t);
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: context._kBlue.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: context._kBlue.withValues(alpha: 0.2)),
    ),
    child: Text(t, style: TextStyle(fontSize: 12, color: context._kSec, height: 1.5)),
  );
}

class _NoteText extends StatelessWidget {
  final String t;
  const _NoteText(this.t);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(t, style: TextStyle(fontSize: 12, color: context._kSec, height: 1.45)),
  );
}

/// One-line reminder under every calculator: the result is an aid, the WPS
/// and project specification are binding. Small and at the bottom so it
/// never covers the number itself.
class _Disclaimer extends StatelessWidget {
  const _Disclaimer();
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.gavel_outlined, size: 13, color: context._kMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            context.tr(
              pl: 'Wynik pomocniczy — wiąże WPS / specyfikacja projektu.',
              en: 'Auxiliary result — the WPS / project specification is binding.',
            ),
            style: TextStyle(fontSize: 11, color: context._kMuted, fontStyle: FontStyle.italic),
          ),
        ),
      ],
    ),
  );
}

class _SecLabel extends StatelessWidget {
  final String t;
  const _SecLabel(this.t);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 6),
    child: Text(t.toUpperCase(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: context._kSec, letterSpacing: 0.6)),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// ZAKŁADKA: O₂ PURGE (model wykładniczy, ppm)
// ═══════════════════════════════════════════════════════════════════════════
class _O2PurgeTab extends StatefulWidget {
  final void Function(String, double) onUse;
  final Map<String, String>? history;
  const _O2PurgeTab({super.key, this.history, required this.onUse});
  @override
  State<_O2PurgeTab> createState() => _O2PurgeTabState();
}

class _O2PurgeTabState extends State<_O2PurgeTab>
    with AutomaticKeepAliveClientMixin, _WelderHistory<_O2PurgeTab> {
  @override
  bool get wantKeepAlive => true;

  final _odCtrl = TextEditingController();
  final _tCtrl  = TextEditingController();
  final _lCtrl  = TextEditingController();  // długość mm
  final _qCtrl  = TextEditingController();  // L/min
  final _c0Ctrl = TextEditingController(text: '210000'); // ppm O₂ na start (powietrze=210000ppm)
  final _targetCtrl = TextEditingController(text: '20'); // target ppm

  PurgeEstimate? _estimate;
  double? _target;
  String? _assessment;
  Color? get _assessColor => _target == null ? null : _target! <= 20 ? context._kGreen : _target! <= 100 ? context._kOrange : context._kRed;
  String? _error;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  int get historyTab => WelderToolsScreen.tabPurge;

  @override
  void initState() {
    super.initState();
    _startHistory('purge', {
      'od_mm': _odCtrl,
      'wall_mm': _tCtrl,
      'length_mm': _lCtrl,
      'flow_lpm': _qCtrl,
      'initial_ppm': _c0Ctrl,
      'target_ppm': _targetCtrl,
    }, widget.history, _calc);
  }

  @override
  void dispose() {
    _closeHistory();
    for (final c in [_odCtrl, _tCtrl, _lCtrl, _qCtrl, _c0Ctrl, _targetCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  void _calc() {
    setState(() {
      _error = null; _estimate = null; _target = null; _assessment = null;
      final od = _num(_odCtrl);
      final t  = _num(_tCtrl);
      final l  = _num(_lCtrl);
      final q  = _num(_qCtrl);
      final c0 = _num(_c0Ctrl);
      final target = _num(_targetCtrl);
      if (c0 == null || c0 > 1000000) {
        _error = _tr('Wpisz stężenie początkowe do 1 000 000 ppm.', 'Enter an initial concentration up to 1,000,000 ppm.');
        return;
      }
      if (target == null) {
        _error = _tr('Wpisz cel w ppm O₂ z dokumentacji.', 'Enter the specified O₂ target in ppm.');
        return;
      }
      if (od == null || od <= 0 || t == null || t <= 0) { _error = _tr('Podaj OD i grubość ścianki', 'Enter OD and wall thickness'); return; }
      if (l == null || l <= 0) { _error = _tr('Podaj długość odcinka (mm)', 'Enter section length (mm)'); return; }
      if (q == null || q <= 0) { _error = _tr('Podaj przepływ gazu Q (L/min)', 'Enter gas flow Q (L/min)'); return; }
      final r = estimatePurge(
        odMm: od, wallMm: t, lengthMm: l, flowLpm: q,
        initialPpm: c0, targetPpm: target,
      );
      switch (r.error) {
        case PurgeInputError.geometry:
          _error = _tr('OD musi być większe niż 2 × t.', 'OD must exceed 2 × t.'); return;
        case PurgeInputError.flow:
          _error = _tr('Podaj przepływ gazu Q (L/min)', 'Enter gas flow Q (L/min)'); return;
        case PurgeInputError.initialConcentration:
          _error = _tr('Stężenie startowe musi być > 0 ppm', 'Initial concentration must be > 0 ppm'); return;
        case PurgeInputError.target:
          _error = _tr('Cel musi być > 0 ppm — model wykładniczy nigdy nie osiąga zera',
                       'Target must be > 0 ppm — the exponential model never reaches zero'); return;
        case PurgeInputError.outOfRange:
          _error = _tr('Wynik poza zakresem obliczeń. Sprawdź wartości i jednostki.', 'The result is outside the calculation range. Check the values and units.');
          return;
        case PurgeInputError.targetNotBelowInitial:
          _error = _tr('Cel musi być niższy od stężenia startowego',
                       'Target must be lower than the initial concentration'); return;
        case null:
          break;
      }
      _estimate = r.estimate;
      _target = target;
      // Progi to przykłady z praktyki, nie normy — akceptację barwy / O₂
      // ustala specyfikacja projektu albo WPS.
      if (target <= 20)  { _assessment = _tr('Cel ≤ 20 ppm — przykładowo instalacje farmaceutyczne; wiąże specyfikacja / WPS', 'Target ≤ 20 ppm — e.g. pharma systems; the specification / WPS is binding'); }
      else if (target <= 100) { _assessment = _tr('Cel ≤ 100 ppm — przykładowo instalacje przemysłowe; wiąże specyfikacja / WPS', 'Target ≤ 100 ppm — e.g. industrial systems; the specification / WPS is binding'); }
      else { _assessment = _tr('Cel > 100 ppm — ryzyko przebarwień; sprawdź wymaganie specyfikacji', 'Target > 100 ppm — risk of discolouration; check the specification'); }
    });
  }

  String _fmtTime(double sec) {
    if (sec >= 1e12) return '${_precise(sec)} s';
    final total = sec.ceil();
    final m = total ~/ 60;
    final s = total % 60;
    return m > 0 ? '${m}m ${s}s' : '${s}s';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
    padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
    children: [
      _InfoBox(_tr(
        'C(t) = C0 × e^(−Q×t/V)\n'
        'Cel w ppm odczytaj z WPS lub specyfikacji projektu. '
        'Czas jest szacunkowy. Sprawdź stężenie analizatorem tlenu.',
        'C(t) = C0 × e^(−Q×t/V)\n'
        'Use the ppm target from the WPS or project specification. '
        'Time is an estimate. Verify with an oxygen analyser.',
      )),
      FieldPair(
        left: _NumField(ctrl: _odCtrl, label: 'OD (mm)', hint: '60.3', unit: 'mm', onChanged: _calc),
        right: _NumField(ctrl: _tCtrl, label: 't (mm)', hint: '2.0', unit: 'mm', onChanged: _calc),
      ),
      const SizedBox(height: 10),
      _NumField(ctrl: _lCtrl, label: _tr('Długość odcinka do purge (mm)', 'Section length to purge (mm)'), hint: '1000', unit: 'mm', onChanged: _calc),
      const SizedBox(height: 10),
      _NumField(ctrl: _qCtrl, label: _tr('Przepływ gazu Q (L/min)', 'Gas flow Q (L/min)'), hint: '10', unit: 'L/min', onChanged: _calc),
      const SizedBox(height: 10),
      FieldPair(
        left: _NumField(ctrl: _c0Ctrl, label: _tr('Stężenie startowe (ppm)', 'Initial O₂ (ppm)'), hint: '210000', helper: _tr('Powietrze = 210 000 ppm', 'Air = 210 000 ppm'), onChanged: _calc),
        right: _NumField(ctrl: _targetCtrl, label: _tr('Cel (ppm O₂)', 'Target (ppm O₂)'), hint: '20', onChanged: _calc),
      ),
      const SizedBox(height: 14),
      if (_estimate != null) _ResultCard(rows: [
        _RRow(_tr('Objętość odcinka', 'Section volume'), '${_precise(_estimate!.volumeL, places: 3)} L'),
        _RRow(_tr('Czas purge', 'Purge time'), _fmtTime(_estimate!.timeSec), primary: true),
        _RRow(_tr('Wymian objętości', 'Volume changes'), _precise(_estimate!.volumeChanges, places: 4)),
        _RRow(_tr('Gaz wg modelu', 'Theoretical gas'), '${_precise(_estimate!.volumeL * _estimate!.volumeChanges, places: 3)} L'),
        if (_estimate!.timeSec <= WeldTimerService.maxPurgeSeconds)
          _RRow(_tr('Gaz wg timera', 'Gas for timed duration'), '${_precise(_num(_qCtrl)! * _estimate!.timeSec.ceil() / 60, places: 3)} L'),
        Divider(height: 16, color: context._kBorder),
        _RRow(_tr('Cel', 'Target'), '${_precise(_target!)} ppm O₂'),
        if (_assessment != null) ...[
          const SizedBox(height: 8),
          Row(children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: _assessColor)),
            const SizedBox(width: 8),
            Expanded(child: Text(_assessment!, style: TextStyle(fontSize: 12, color: _assessColor, fontWeight: FontWeight.w600))),
          ]),
        ],
        _NoteText(_tr(
          'Czas orientacyjny (model pełnego wymieszania) — zweryfikuj analizatorem O₂ przed spawaniem.',
          'Estimated time (perfect-mixing model) — verify with an O₂ analyser before welding.',
        )),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 56)),
            onPressed: _estimate!.timeSec <= WeldTimerService.maxPurgeSeconds
                ? () async {
                    FocusScope.of(context).unfocus();
                    final started = await startPurgeCountdown(
                      context,
                      Duration(seconds: _estimate!.timeSec.ceil()),
                      showStartMessage: false,
                    );
                    if (started && context.mounted) {
                      DefaultTabController.of(context).animateTo(WelderToolsScreen.tabTimer);
                    }
                  }
                : null,
            icon: const Icon(Icons.timer_outlined),
            label: Text(_tr('Start timera purge (${_fmtTime(_estimate!.timeSec)})',
                'Start purge timer (${_fmtTime(_estimate!.timeSec)})')),
          ),
        ),
        if (_estimate!.timeSec <= WeldTimerService.maxPurgeSeconds)
          SizedBox(
            width: double.infinity,
            child: TextButton.icon(
              key: const ValueKey('welder-use-purge'),
              onPressed: () => widget.onUse(_qCtrl.text.trim(), _estimate!.timeSec),
              icon: const Icon(Icons.add_circle_outline),
              label: Text(_tr('Uwzględnij w gazie na spoinę', 'Include in gas per weld')),
            ),
          ),
        if (_estimate!.timeSec > WeldTimerService.maxPurgeSeconds)
          _NoteText(_tr('Minutnik obsługuje czas do 24 h.', 'The timer supports durations up to 24 h.')),
      ]),
      if (_error != null) _ErrBox(_error!),
      const _Disclaimer(),
    ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// ZAKŁADKA: ZUŻYCIE GAZU
// ═══════════════════════════════════════════════════════════════════════════
class _GasConsumptionTab extends StatefulWidget {
  final TextEditingController flow, minutes, seconds;
  final Map<String, String>? history;
  const _GasConsumptionTab({super.key, this.history, required this.flow,
      required this.minutes, required this.seconds});
  @override
  State<_GasConsumptionTab> createState() => _GasConsumptionTabState();
}

bool _malformed(TextEditingController c) => c.text.trim().isNotEmpty && _num(c) == null;

class _GasConsumptionTabState extends State<_GasConsumptionTab>
    with AutomaticKeepAliveClientMixin, _WelderHistory<_GasConsumptionTab> {
  @override
  bool get wantKeepAlive => true;

  final _nCtrl    = TextEditingController(); // liczba spoin
  final _tCtrl    = TextEditingController(); // czas spawania na spoinę [min]
  final _torchCtrl= TextEditingController(text: '10'); // torch L/min
  final _preCtrl  = TextEditingController(text: '5');  // pre-flow [s]
  final _postCtrl = TextEditingController(text: '10'); // post-flow [s]
  TextEditingController get _purgeCtrl => widget.flow;
  TextEditingController get _purgeTCtrl => widget.minutes;
  TextEditingController get _purgeSCtrl => widget.seconds;
  // Cylinder: WATER capacity [L] + fill pressure [bar] (+ optional residual
  // reserve). "50 L" on a cylinder is its water volume, not 50 L of gas —
  // 50 L × 200 bar ≈ 10 000 L of argon (audit 2026-09: was ~200× off).
  final _waterCtrl = TextEditingController(text: '50');
  final _pressureCtrl = TextEditingController(text: '200');
  final _reserveCtrl = TextEditingController();

  /// Odczyt manometru na butli, z której spawacz teraz spawa.
  final _nowCtrl = TextEditingController();

  GasConsumption? _gas;
  double? _gasPerCylinderL;
  double? _bottles;
  String? _error;
  String? _purgeNote;

  /// Typowe butle (pojemność wodna × ciśnienie napełnienia) — skróty.
  static const _cylinders = <(double, double)>[(20, 150), (50, 200), (50, 300)];

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  int get historyTab => WelderToolsScreen.tabGas;

  @override
  void initState() {
    super.initState();
    _startHistory('gas', {
      'welds': _nCtrl,
      'weld_minutes': _tCtrl,
      'torch_lpm': _torchCtrl,
      'pre_flow_s': _preCtrl,
      'post_flow_s': _postCtrl,
      'purge_lpm': _purgeCtrl,
      'purge_minutes': _purgeTCtrl,
      'purge_seconds': _purgeSCtrl,
      'water_l': _waterCtrl,
      'fill_bar': _pressureCtrl,
      'reserve_bar': _reserveCtrl,
    }, widget.history, _calc);
  }

  @override
  void dispose() {
    _closeHistory();
    for (final c in [_nCtrl, _tCtrl, _torchCtrl, _preCtrl, _postCtrl, _waterCtrl, _pressureCtrl, _reserveCtrl, _nowCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  void _calc() {
    setState(() {
      _error = null; _gas = null; _bottles = null; _gasPerCylinderL = null; _purgeNote = null;
      final n  = _num(_nCtrl);
      final t  = _num(_tCtrl);
      final seconds = _num(_purgeSCtrl) ?? 0;
      if (_malformed(_purgeSCtrl) || seconds < 0 ||
          seconds >= 60 || seconds != seconds.truncateToDouble()) {
        _purgeNote = _tr('Dodaj od 0 do 59 pełnych sekund.', 'Add 0 to 59 whole seconds.');
        return;
      }
      if (_nCtrl.text.trim().isEmpty) return;
      final torch = _num(_torchCtrl);
      if (torch == null || torch <= 0) {
        _error = _tr('Wpisz przepływ palnika w L/min.', 'Enter the torch flow in L/min.');
        return;
      }
      if (n == null || n <= 0 || n != n.truncateToDouble()) {
        _error = _tr('Podaj całkowitą liczbę spoin.', 'Enter a whole number of welds.');
        return;
      }
      if ([_preCtrl, _postCtrl, _purgeCtrl, _purgeTCtrl, _reserveCtrl].any(_malformed)) {
        _error = _tr('Popraw liczbę lub wyczyść pole opcjonalne.', 'Correct the number or clear the optional field.');
        return;
      }
      if (t == null || t <= 0) { _error = _tr('Podaj czas spawania na spoinę (min)', 'Enter weld time per joint (min)'); return; }
      final pt = (_num(_purgeTCtrl) ?? 0) + seconds / 60;
      final g = estimateGasConsumption(
        welds: n,
        weldMinutes: t,
        torchLpm: torch,
        preFlowS: _num(_preCtrl) ?? 0,
        postFlowS: _num(_postCtrl) ?? 0,
        purgeLpm: _num(_purgeCtrl) ?? 0,
        purgeMinutes: pt,
      );
      if (g == null) { _error = _tr('Sprawdź przepływy i czasy (> 0)', 'Check flows and times (> 0)'); return; }
      // Purge liczy się tylko z parą Q + czas — jedno bez drugiego dawało
      // po cichu 0 L.
      final pq = _num(_purgeCtrl) ?? 0;
      _purgeNote = (pq > 0) != (pt > 0)
          ? _tr('Purge: podaj i przepływ Q, i czas — uzupełnij lub wyczyść oba pola, aby policzyć całość.',
                'Purge: enter both the flow Q and the time — complete or clear both fields to get the total.')
          : null;
      _gas = g;
      final water = _num(_waterCtrl);
      final fill = _num(_pressureCtrl);
      if (water == null || fill == null) {
        _error = _tr('Wpisz pojemność i ciśnienie napełnienia butli.',
            'Enter cylinder capacity and fill pressure.');
        return;
      }
      final perCylinder = usableCylinderGasL(
        waterCapacityL: water,
        fillPressureBar: fill,
        reserveBar: _num(_reserveCtrl) ?? 0,
      );
      if (perCylinder == null) {
        _error = _tr('Sprawdź butlę: pojemność > 0, rezerwa < ciśnienia napełnienia',
                     'Check the cylinder: capacity > 0, reserve below fill pressure');
        return;
      }
      _gasPerCylinderL = perCylinder;
      _bottles = cylindersNeeded(totalGasL: g.totalL, usableGasPerCylinderL: perCylinder);
      if (_bottles == null || _bottles! >= 1e12 || _bottles! <= 0) {
        _bottles = null;
        _error = _tr('Sprawdź wartości i jednostki.', 'Check the values and units.');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final pcs = _tr('szt.', 'pcs');
    final extra = _extraCylinders;
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        _InfoBox(_tr(
          'Szacuje całkowite zużycie gazu ochronnego (palnik) i formującego (purge) dla projektu '
          'oraz liczbę butli: gaz w butli ≈ pojemność wodna × (ciśnienie − rezerwa).',
          'Estimates total shielding (torch) and purge gas for a project and the number of cylinders: '
          'gas in a cylinder ≈ water capacity × (pressure − reserve).',
        )),
        _SecLabel(_tr('Parametry spawania', 'Welding parameters')),
        FieldPair(
          minColumnWidth: 200,
          left: _NumField(ctrl: _nCtrl, label: _tr('Liczba spoin', 'Number of welds'), hint: '20', onChanged: _calc),
          right: _NumField(ctrl: _tCtrl, label: _tr('Czas na spoinę (min)', 'Time per weld (min)'), hint: '5', unit: 'min', onChanged: _calc),
        ),
        const SizedBox(height: 10),
        _NumField(
          ctrl: _torchCtrl,
          label: _tr('Przepływ gazu na palnik', 'Torch gas flow'),
          hint: '10', unit: 'L/min', onChanged: _calc,
        ),
        const SizedBox(height: 10),
        FieldPair(
          left: _NumField(ctrl: _preCtrl, label: _tr('Przed spawaniem', 'Pre-flow'), hint: '0', unit: 's', onChanged: _calc),
          right: _NumField(ctrl: _postCtrl, label: _tr('Po spawaniu', 'Post-flow'), hint: '0', unit: 's', onChanged: _calc),
        ),
        _SecLabel(_tr('Purge (jeśli dotyczy)', 'Purge (if applicable)')),
        _NumField(ctrl: _purgeCtrl, label: 'Purge Q (L/min)', hint: '10',
            unit: 'L/min', onChanged: _calc),
        const SizedBox(height: 10),
        FieldPair(
          left: _NumField(ctrl: _purgeTCtrl, label: _tr('Czas purge (min)', 'Purge time (min)'), hint: '0', unit: 'min', onChanged: _calc),
          right: _NumField(ctrl: _purgeSCtrl, label: _tr('Dodatkowe sekundy', 'Extra seconds'),
              hint: '0–59', unit: 's', onChanged: _calc),
        ),
        if (_purgeNote != null) _ErrBox(_purgeNote!),
        _SecLabel(_tr('Butla', 'Cylinder')),
        Wrap(spacing: 8, children: [
          for (final (v, p) in _cylinders)
            ActionChip(
              label: Text('${v.toStringAsFixed(0)} L / ${p.toStringAsFixed(0)} bar'),
              materialTapTargetSize: MaterialTapTargetSize.padded,
              onPressed: () {
                _waterCtrl.text = v.toStringAsFixed(0);
                _pressureCtrl.text = p.toStringAsFixed(0);
                _calc();
              },
            ),
        ]),
        const SizedBox(height: 8),
        FieldPair(
          left: _NumField(ctrl: _waterCtrl, label: _tr('Pojemność wodna butli', 'Cylinder water capacity'), hint: '50', unit: 'L', onChanged: _calc),
          right: _NumField(ctrl: _pressureCtrl, label: _tr('Ciśnienie napełnienia', 'Fill pressure'), hint: '200', unit: 'bar', onChanged: _calc),
        ),
        const SizedBox(height: 10),
        _NumField(
          ctrl: _reserveCtrl,
          label: _tr('Rezerwa resztkowa', 'Residual reserve'),
          hint: '0',
          unit: 'bar',
          helper: _tr('Opcjonalnie, np. 10 bar — butli nie opróżnia się do zera.',
                      'Optional, e.g. 10 bar — cylinders are not emptied to zero.'),
          onChanged: _calc,
        ),
        const SizedBox(height: 14),
        if (_gas != null && _bottles != null) _ResultCard(rows: [
          if (_purgeNote == null)
            _RRow(_tr('Łącznie gazu', 'Total gas'), '${_precise(_gas!.totalL, places: 3)} L', primary: true),
          if (_purgeNote != null || _gas!.purgeL > 0) _RRow(_tr('Palnik ze wstępnym i końcowym wypływem', 'Torch including pre/post-flow'), '${_precise(_gas!.torchL + _gas!.prePostFlowL, places: 3)} L'),
          if (_purgeNote == null && _gas!.purgeL > 0)
            _RRow(_tr('Formowanie', 'Purge gas'), '${_precise(_gas!.purgeL, places: 3)} L'),
          Divider(height: 16, color: context._kBorder),
          _RRow(_tr('Gaz w 1 butli ≈ V × (p − p_rez)', 'Gas per cylinder ≈ V × (p − p_res)'), '${_precise(_gasPerCylinderL!)} L'),
          if (_purgeNote == null) _RRow(_tr('Zużycie w butlach', 'Cylinder equivalents'), '${_precise(_bottles!, places: 4)} $pcs'),
          if (_purgeNote == null) ...[
            _RRow(_tr('Pełne butle na cały projekt', 'Full cylinders for the project'), '${_bottles!.ceil()} $pcs', color: context._kOrange),
            if (extra != null)
              _RRow(_tr('Dodatkowe butle po odjęciu zapasu', 'Extra cylinders after current stock'), '$extra $pcs', color: context._kGreen),
            if (_gas!.purgeL > 0)
              _NoteText(_tr('Wspólna liczba butli dotyczy jednego rodzaju gazu. Różne gazy zamawiaj oddzielnie.', 'Combined cylinder count assumes one gas. Order different gases separately.')),
            OutlinedButton.icon(
              key: const ValueKey('welder-gas-copy'),
              icon: const Icon(Icons.copy_rounded),
              label: Text(_tr('Kopiuj wynik', 'Copy breakdown')),
              onPressed: () => copyToClipboard(context, [
                '${_tr('Liczba spoin', 'Welds')} ${_nCtrl.text} × ${_tCtrl.text} min',
                '${_tr('Palnik', 'Torch')} ${_torchCtrl.text} L/min · ${_precise(_gas!.torchL + _gas!.prePostFlowL)} L',
                '${_tr('Przed i po spawaniu', 'Pre/post-flow')} ${_preCtrl.text.isEmpty ? 0 : _preCtrl.text} s + ${_postCtrl.text.isEmpty ? 0 : _postCtrl.text} s',
                if (_gas!.purgeL > 0)
                  '${_tr('Formowanie', 'Purge')} ${_purgeCtrl.text} L/min × '
                  '${_purgeTCtrl.text.isEmpty ? 0 : _purgeTCtrl.text} min '
                  '${_purgeSCtrl.text.isEmpty ? 0 : _purgeSCtrl.text} s '
                  '${_tr('na spoinę', 'per weld')} · ${_precise(_gas!.purgeL)} L',
                '${_tr('Razem', 'Total')} ${_precise(_gas!.totalL)} L',
                '${_waterCtrl.text} L × (${_pressureCtrl.text} − ${_reserveCtrl.text.isEmpty ? 0 : _reserveCtrl.text}) bar ≈ ${_precise(_gasPerCylinderL!)} L',
                '${_tr('Szacunek dla jednego gazu', 'Estimate for one gas')} · ${_bottles!.ceil()} $pcs',
                if (extra != null)
                  '${_tr('Dodatkowe butle', 'Extra cylinders')} (${_nowCtrl.text} bar) · $extra $pcs',
              ].join('\n').replaceAllMapped(RegExp(r'(\d)[.,](\d)'), (m) =>
                  '${m[1]}${_tr(',', '.')}${m[2]}')),
            ),
          ],
          _NoteText(_tr(
            'Przybliżenie gazu doskonałego. Dostawcy podają dla argonu 50 L / 200 bar ok. 10,7 m³ — '
            'wynik jest więc lekko zachowawczy.',
            'Ideal-gas approximation. Suppliers list about 10.7 m³ for argon 50 L / 200 bar — '
            'so the result is slightly conservative.',
          )),
        ]),
        if (_error != null) _ErrBox(_error!),
        _SecLabel(_tr('Na ile starczy tej butli?', 'How long will this cylinder last?')),
        if (widget.history != null && _nowCtrl.text.isEmpty)
          _NoteText(_tr('Wpisz aktualny odczyt. Historia nie zapisuje stanu manometru.',
              'Enter a fresh reading. Gauge readings are not saved in history.')),
        _NumField(
          ctrl: _nowCtrl,
          label: _tr('Manometr butli teraz', 'Cylinder gauge now'),
          hint: _tr('Wpisz odczyt', 'Enter reading'),
          unit: 'bar',
          helper: _tr('Pojemność, rezerwa i przepływ palnika — z pól powyżej.',
                      'Capacity, reserve and torch flow — from the fields above.'),
          onChanged: () => setState(() {}),
        ),
        const SizedBox(height: 10),
        ..._remainingCard(),
        const _Disclaimer(),
      ],
    );
  }

  // A separate purge supply cannot be inferred from the torch gauge.
  int? get _extraCylinders {
    final gauge = _num(_nowCtrl);
    final full = _gasPerCylinderL;
    final gas = _gas;
    if (_bottles == null || gas == null || full == null || gauge == null ||
        _purgeNote != null || gas.purgeL > 0) {
      return null;
    }
    final reserve = _num(_reserveCtrl) ?? 0;
    final remaining = gauge <= reserve ? 0.0 : usableCylinderGasL(
      waterCapacityL: _num(_waterCtrl)!,
      fillPressureBar: gauge,
      reserveBar: reserve,
    );
    if (remaining == null) return null;
    return cylindersNeeded(
      totalGasL: gas.totalL,
      usableGasPerCylinderL: full,
      availableGasL: remaining,
    )?.ceil();
  }

  List<Widget> _remainingCard() {
    final now = _num(_nowCtrl);
    if (_malformed(_nowCtrl) || (now != null && [_preCtrl, _postCtrl, _tCtrl].any(_malformed))) {
      return [_ErrBox(_tr('Sprawdź odczyt manometru i czasy.', 'Check the gauge reading and times.'))];
    }
    if (now == null) return const [];
    final capacity = _num(_waterCtrl);
    final flow = _num(_torchCtrl);
    final reserve = _reserveCtrl.text.trim().isEmpty ? 0.0 : _num(_reserveCtrl);
    if (capacity == null || capacity <= 0 || flow == null || flow <= 0 || reserve == null) {
      return [_ErrBox(_tr('Sprawdź pojemność butli, przepływ palnika i rezerwę.',
          'Check cylinder capacity, torch flow and reserve.'))];
    }
    if (now <= reserve) {
      return [_NoteText(_tr('Osiągnięto rezerwę butli', 'Cylinder at reserve'))];
    }
    final r = cylinderRemaining(
      waterCapacityL: capacity,
      currentPressureBar: now,
      torchLpm: flow,
      reserveBar: reserve,
      weldMinutes: _num(_tCtrl),
      preFlowS: _num(_preCtrl) ?? 0,
      postFlowS: _num(_postCtrl) ?? 0,
    );
    if (r == null || r.flowMinutes >= 1e12 || (r.welds ?? 0) >= 1e12) {
      return [
        _ErrBox(_tr('Ciśnienie musi być wyższe niż rezerwa, a przepływ > 0.',
            'The pressure must be above the reserve and the flow > 0.')),
      ];
    }
    final seconds = (r.flowMinutes * 60).round();
    final time = r.flowMinutes < 1
        ? '${_precise(r.flowMinutes * 60)} s'
        : [
            if (seconds >= 3600) '${seconds ~/ 3600} h',
            if (seconds % 3600 >= 60) '${seconds ~/ 60 % 60} min',
            if (seconds % 60 != 0) '${seconds % 60} s',
          ].join(' ');
    return [
      _ResultCard(rows: [
        _RRow(_tr('Ciągły wypływ z palnika', 'Continuous torch flow'), time, primary: true),
        _RRow(_tr('Gaz do rezerwy', 'Gas to the reserve'), '${_precise(r.gasL)} L'),
        if (_extraCylinders case final count?)
          _RRow(_tr('Dodatkowe butle na projekt', 'Extra cylinders for this project'), '$count', primary: true),
        if (r.welds != null)
          _RRow(_tr('Pełne spoiny z przedmuchem palnika', 'Whole welds including torch pre/post-flow'),
              '≈ ${r.welds!.floor()}', color: context._kOrange),
        _NoteText(_tr(
          'Szacunek dla gazu sprężonego, np. argonu. Obejmuje tylko palnik. '
          'Zapas czystego CO₂ w butli z fazą ciekłą określa się przez ważenie.',
          'Estimate for compressed gas such as argon. Covers the torch only. '
          'Determine the remaining pure CO₂ in a cylinder containing liquid by weight.',
        )),
      ]),
    ];
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// ZAKŁADKA: TIMER SPAWALNICZY
// ═══════════════════════════════════════════════════════════════════════════
// Stan i odliczanie żyją w WeldTimerService (lib/services/weld_timer_service.dart):
// timer liczy dalej po zmianie zakładki i wyjściu z ekranu, a koniec
// odliczania alarmuje wibracją, dźwiękiem i pełnoekranowym komunikatem
// (WeldTimerAlarmOverlay w app.dart). Zakładka tylko wyświetla i steruje.
// Przyciski ≥ 64 dp — obsługa w rękawicach.

/// Minimalna wysokość przycisków timera (rękawice spawalnicze).
const double kWeldTimerButtonHeight = 72;

/// „Przerwać odliczanie?” — przed każdą akcją, która skasowałaby biegnący
/// albo zapauzowany timer (zmiana trybu, start purge z innego ekranu).
/// `true` = przerwać.
Future<bool> confirmWeldTimerInterrupt(
    BuildContext context, WeldTimerService timer) async {
  final modeName = switch (timer.mode) {
    WeldTimerMode.weld => context.tr(pl: 'stoper spawania', en: 'the welding stopwatch'),
    WeldTimerMode.cool => context.tr(pl: 'odliczanie chłodzenia', en: 'the cooldown countdown'),
    WeldTimerMode.purge => context.tr(pl: 'odliczanie purge', en: 'the purge countdown'),
  };
  final left = _fmtClock(timer.remaining ?? timer.elapsed, countdown: timer.isCountdown);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.tr(pl: 'Przerwać odliczanie?', en: 'Stop the countdown?')),
      content: Text(ctx.tr(
        pl: 'Biegnie $modeName ($left). Zmiana skasuje ten czas.',
        en: '$modeName is running ($left). Changing it clears that time.',
      )),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(64, 56)),
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.tr(pl: 'Nie, zostaw', en: 'No, keep it')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(64, 56)),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.tr(pl: 'Przerwij', en: 'Stop it')),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Start odliczania purge przez [WeldTimerService] (alarm, tło, pełny
/// ekran) — z potwierdzeniem, gdy biegnie inne odliczanie.
Future<bool> startPurgeCountdown(BuildContext context, Duration duration,
    {WeldTimerService? service, bool showStartMessage = true}) async {
  final timer = service ?? WeldTimerService.instance;
  if (duration <= Duration.zero || duration > const Duration(seconds: WeldTimerService.maxPurgeSeconds)) {
    return false;
  }
  if (timer.hasProgress && !await confirmWeldTimerInterrupt(context, timer)) {
    return false;
  }
  if (!context.mounted) return false;
  timer.startPurge(duration);
  if (!context.mounted || !showStartMessage) return true;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(context.tr(
        pl: 'Odliczanie purge ${_fmtClock(Duration(seconds: timer.purgeSeconds))} — '
            'alarm jak w zakładce Timer (Spawacz → Gaz, formowanie i timer).',
        en: 'Purge countdown ${_fmtClock(Duration(seconds: timer.purgeSeconds))} — '
            'alarm as in the Timer tab (Welder → Gas, purge and timer).',
      )),
    ));
  return true;
}

String _fmtClock(Duration d, {bool countdown = false}) {
  // A positive fractional second is still time left. The stopwatch
  // continues to show completed seconds.
  final total = countdown
      ? (d.inMicroseconds + Duration.microsecondsPerSecond - 1) ~/
          Duration.microsecondsPerSecond
      : d.inSeconds;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

String _fmtPlain(double v) => v.toString().replaceFirst(RegExp(r'\.0$'), '');

class _WeldTimerTab extends StatefulWidget {
  const _WeldTimerTab({super.key});
  @override State<_WeldTimerTab> createState() => _WeldTimerTabState();
}

class _WeldTimerTabState extends State<_WeldTimerTab> {
  final WeldTimerService _timer = WeldTimerService.instance;

  // Pola startują z wartości serwisu — po powrocie na zakładkę widać to,
  // co spawacz ustawił wcześniej.
  late final _maxTempCtrl = TextEditingController(
      text: _timer.maxInterpassC == null ? '' : _fmtPlain(_timer.maxInterpassC!));
  late final _coolTimeCtrl = TextEditingController(
      text: _fmtPlain(_timer.coolTime.inMilliseconds / 60000));
  late final _purgeInputCtrl =
      TextEditingController(text: _timer.purgeSeconds.toString());

  @override
  void dispose() {
    _timer.removeListener(_syncPurge);
    // Timer NIE jest zatrzymywany — to serwis, liczy dalej.
    _maxTempCtrl.dispose();
    _coolTimeCtrl.dispose();
    _purgeInputCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _timer.addListener(_syncPurge);
  }

  void _syncPurge() {
    if (_timer.mode == WeldTimerMode.purge && _timer.running &&
        _purgeInputCtrl.text != _timer.purgeSeconds.toString()) {
      _purgeInputCtrl.text = _timer.purgeSeconds.toString();
    }
  }

  String? get _timeError {
    if (_timer.mode == WeldTimerMode.purge) {
      final seconds = int.tryParse(_purgeInputCtrl.text.trim());
      if (seconds == null || seconds < 1 || seconds > WeldTimerService.maxPurgeSeconds) {
        return _tr('Wpisz czas od 1 do 86 400 s.', 'Enter a time from 1 to 86,400 s.');
      }
    } else if (_timer.mode == WeldTimerMode.cool) {
      final minutes = _num(_coolTimeCtrl);
      if (minutes == null || minutes * 60 < 1 || minutes > WeldTimerService.maxCoolTime.inMinutes) {
        return _tr('Czas chłodzenia od 1 s do 600 min.', 'Cooldown must be between 1 s and 600 min.');
      }
      if (_maxTempCtrl.text.trim().isNotEmpty && (_num(_maxTempCtrl) ?? 0) <= 0) {
        return _tr('Wpisz dodatnią temperaturę lub zostaw pole puste.', 'Enter a positive temperature or clear the field.');
      }
    }
    return null;
  }

  void _applyMaxTemp() {
    _timer.setMaxInterpass(_num(_maxTempCtrl));
    setState(() {});
  }

  void _applyCoolTime() {
    final min = _num(_coolTimeCtrl);
    if (min != null && min * 60 >= 1 && min <= WeldTimerService.maxCoolTime.inMinutes) {
      _timer.setCoolTime(Duration(milliseconds: (min * 60000).round()));
    }
    setState(() {});
  }

  void _applyPurge() {
    final s = int.tryParse(_purgeInputCtrl.text.trim());
    if (s != null && s > 0 && s <= WeldTimerService.maxPurgeSeconds) {
      _timer.setPurgeSeconds(s);
    }
    setState(() {});
  }

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _timer,
      builder: (context, _) => _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final mode = _timer.mode;
    final running = _timer.running;
    final finished = _timer.finished;
    final error = _timeError;
    final locked = _timer.hasProgress;
    final compact = MediaQuery.sizeOf(context).width < 340 * MediaQuery.textScalerOf(context).scale(1);
    final target = _timer.target;
    final elapsed = _timer.elapsed;
    final remaining = _timer.remaining;
    final progress = (target != null && target.inMilliseconds > 0)
        ? (elapsed.inMilliseconds / target.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final alarmText = weldTimerAlarmText(_timer.currentAlarm,
        english: context.language == AppLanguage.en);

    // Small phones must keep the clock and pause button in reach.
    final clockFirst = compact && (locked || finished);
    final settings = <Widget>[
      // Wybór trybu
      Flex(mainAxisSize: MainAxisSize.min, direction: compact ? Axis.vertical : Axis.horizontal, children: [
        for (final m in [
          (WeldTimerMode.weld, _tr('Spawanie', 'Welding')),
          (WeldTimerMode.cool, _tr('Chłodzenie', 'Cooldown')),
          (WeldTimerMode.purge, 'Purge'),
        ])
          Flexible(fit: compact ? FlexFit.loose : FlexFit.tight, child: Padding(
            padding: const EdgeInsets.all(4),
            child: _ModeButton(
              label: m.$2,
              selected: mode == m.$1,
              onTap: () async {
                if (m.$1 == _timer.mode) return;
                // Zmiana trybu kasuje biegnące / zapauzowane odliczanie —
                // najpierw pytamy (przycisk trybu jest tuż nad zegarem).
                if (_timer.hasProgress &&
                    !await confirmWeldTimerInterrupt(context, _timer)) {
                  return;
                }
                if (!mounted) return;
                if (m.$1 == WeldTimerMode.purge) _applyPurge();
                if (m.$1 == WeldTimerMode.cool) { _applyCoolTime(); _applyMaxTemp(); }
                _timer.setMode(m.$1);
              },
            ),
          )),
      ]),
      const SizedBox(height: 16),

      // Parametry
      if (mode == WeldTimerMode.cool) ...[
        FieldPair(
          left: _NumField(ctrl: _maxTempCtrl, readOnly: locked, label: _tr('Maks. temp. międzyściegowa z WPS (°C)', 'Max. interpass temp. from WPS (°C)'), hint: '150', unit: '°C', onChanged: _applyMaxTemp),
          right: _NumField(ctrl: _coolTimeCtrl, readOnly: locked, label: _tr('Czas chłodz. (min)', 'Cool time (min)'), hint: '2', unit: 'min', onChanged: _applyCoolTime),
        ),
        const SizedBox(height: 12),
      ],
      if (mode == WeldTimerMode.purge) ...[
        _NumField(ctrl: _purgeInputCtrl, readOnly: locked, label: _tr('Czas purge (s)', 'Purge time (s)'), hint: '90', unit: 's', onChanged: _applyPurge, decimal: false),
        const SizedBox(height: 12),
      ],
    ];
    return ListView(
      key: ValueKey(clockFirst),
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        if (!clockFirst)
          ...settings
        else ...[
          Text(
            switch (mode) {
              WeldTimerMode.weld => _tr('Spawanie', 'Welding'),
              WeldTimerMode.cool => _tr('Chłodzenie', 'Cooldown'),
              WeldTimerMode.purge => _tr('Formowanie rur', 'Pipe purge'),
            },
            style: TextStyle(color: context._kSec, fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
        ],
        if (error != null)
          _ErrBox(error)
        else
        // Wyświetlacz czasu: odliczanie pokazuje, ile ZOSTAŁO; stoper — ile minęło.
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: finished ? context._kGreen.withValues(alpha: 0.15) : context._kCard,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: finished ? context._kGreen : context._kBorder, width: finished ? 2 : 1),
          ),
          child: Column(children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                _fmtClock(remaining ?? elapsed, countdown: remaining != null),
                key: const ValueKey('weld-timer-display'),
                style: TextStyle(fontSize: 64, fontWeight: FontWeight.w800, letterSpacing: 2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: finished ? context._kGreen : (running ? context._kOrange : context._kSec)),
              ),
            ),
            if (target != null) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: progress,
                backgroundColor: context._kBorder,
                valueColor: AlwaysStoppedAnimation(finished ? context._kGreen : context._kOrange),
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 6),
              Text('${_tr('minęło', 'elapsed')} ${_fmtClock(elapsed)} / ${_fmtClock(target, countdown: true)}',
                   style: TextStyle(fontSize: 13, color: context._kMuted)),
            ],
            if (finished) ...[
              const SizedBox(height: 10),
              Text(_tr('CZAS MINĄŁ', 'TIME UP'),
                   style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: context._kGreen)),
              const SizedBox(height: 6),
              Text(
                alarmText.body,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: context._kSec, fontWeight: FontWeight.w600),
              ),
            ],
          ]),
        ),
        const SizedBox(height: 16),

        // Przyciski — duże, pod rękawice.
        FieldPair(
          left: SizedBox(
            height: kWeldTimerButtonHeight,
            child: ElevatedButton.icon(
              onPressed: running ? _timer.pause : error == null ? _timer.start : null,
              icon: Icon(running ? Icons.pause : Icons.play_arrow, size: 32),
              label: Text(
                running
                    ? _tr('Pauza', 'Pause')
                    : locked
                        ? _tr('Wznów', 'Resume')
                        : finished ? _tr('Jeszcze raz', 'Again') : 'Start',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          right: SizedBox(
            height: kWeldTimerButtonHeight,
            child: OutlinedButton.icon(
              onPressed: _timer.reset,
              icon: const Icon(Icons.replay, size: 28),
              label: Text(_tr('Reset', 'Reset'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
        if (clockFirst) ...[
          const SizedBox(height: 12),
          ...settings,
        ],
        if (target != null && locked)
          _NoteText(_tr('Aby zmienić czas, wyzeruj timer.', 'Reset the timer to change the duration.')),
        if (target != null) ...[
          const SizedBox(height: 8),
          _NoteText(_tr(
            'Timer liczy dalej po zmianie zakładki i wyjściu z ekranu. Na koniec: wibracja, dźwięk i komunikat na cały ekran; ekran nie gaśnie w trakcie odliczania. W tle — powiadomienie (jeśli na nie pozwolisz).',
            'The timer keeps running when you switch tabs or leave the screen. At the end: vibration, sound and a full-screen message; the screen stays on while counting down. In the background — a notification (if you allow it).',
          )),
        ],
        const _Disclaimer(),
      ],
    );
  }
}

class _ModeButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _ModeButton({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: Material(
      color: selected ? context._kOrange.withValues(alpha: 0.15) : context._kCard,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          constraints: const BoxConstraints(minHeight: 64),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? context._kOrange : context._kBorder, width: selected ? 2 : 1),
          ),
          child: Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: selected ? context._kOrange : context._kSec)),
        ),
      ),
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// ZAKŁADKA: PRZELICZNIK CIŚNIENIA
// ═══════════════════════════════════════════════════════════════════════════
class _PressureConverterTab extends StatefulWidget {
  final Map<String, String>? history;
  const _PressureConverterTab({super.key, this.history});
  @override State<_PressureConverterTab> createState() => _PressureConverterTabState();
}

class _PressureConverterTabState extends State<_PressureConverterTab>
    with AutomaticKeepAliveClientMixin, _WelderHistory<_PressureConverterTab> {
  @override
  bool get wantKeepAlive => true;
  final _valCtrl = TextEditingController();
  String _fromUnit = 'bar';
  String? get _targetUnit {
    final target = widget.history?['to'];
    return target == _fromUnit ? null : target;
  }

  // mbar i słupy wody — tak podaje się ciśnienie formowania i korków purge.
  // Wartości umowne: 1 mmH₂O = 9,80665 Pa; 1 inH₂O = 25,4 mmH₂O = 249,08891 Pa
  // (ρ = 1000 kg/m³, g = 9,80665 m/s²).
  final Map<String, double> _toBar = welderPressureFactors;

  Map<String, String>? _results;
  String _tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  int get historyTab => WelderToolsScreen.tabPressure;

  @override
  void initState() {
    super.initState();
    _fromUnit = widget.history?['from'] ?? _fromUnit;
    _startHistory('pressure', {
      'value': _valCtrl,
    }, widget.history, _calc, extra: () => {
      'from': _fromUnit,
      if (_targetUnit case final target?) 'to': target,
    });
  }

  @override
  void dispose() {
    _closeHistory();
    _valCtrl.dispose();
    super.dispose();
  }

  void _calc() {
    setState(() {
      _results = null;
      final v = _num(_valCtrl);
      if (v == null) return;
      final values = convertWelderPressure(v, _fromUnit);
      if (values == null) return;
      _results = {};
      for (final e in values.entries) {
        final source = e.key == _fromUnit;
        _results![e.key] = formatWelderPressure(source ? v : e.value, e.key,
            source: source);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
    padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
    children: [
      _InfoBox(_tr(
        'Przelicznik jednostek ciśnienia — próby hydrostatyczne, reduktory, formowanie (mbar, słup wody). '
        'Manometry pokazują nadciśnienie (barg); ciśnienie absolutne (bara) = barg + ok. 1,013 bar. '
        'atm = atmosfera fizyczna (1,01325 bar), kgf/cm² = atmosfera techniczna (0,980665 bar).',
        'Pressure unit converter — hydrostatic tests, regulators, purge (mbar, water column). '
        'Gauges show gauge pressure (barg); absolute (bara) = barg + about 1.013 bar. '
        'atm = standard atmosphere (1.01325 bar), kgf/cm² = technical atmosphere (0.980665 bar).',
      )),
      FieldPair(
        left: FieldCaption(
          label: _tr('Wartość', 'Value'),
          builder: (fieldLabel, _) => TextField(
            controller: _valCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: InputDecoration(labelText: fieldLabel),
            onChanged: (_) => _calc(),
          ),
        ),
        right: FieldCaption(
          label: _tr('Jednostka', 'Unit'),
          builder: (fieldLabel, _) => DropdownButtonFormField<String>(
            isDense: !FieldCaption.expandedFor(context),
            itemHeight: FieldCaption.expandedFor(context)
                ? null
                : kMinInteractiveDimension,
            isExpanded: true,
            key: ValueKey(_fromUnit),
            initialValue: _fromUnit,
            decoration: InputDecoration(labelText: fieldLabel),
            items: _toBar.keys
                .map((u) => DropdownMenuItem(value: u, child: Text(u)))
                .toList(),
            onChanged: (v) {
              setState(() => _fromUnit = v ?? 'bar');
              _calc();
            },
          ),
        ),
      ),
      const SizedBox(height: 14),
      if (_valCtrl.text.isNotEmpty && _results == null)
        _ErrBox(_tr('Sprawdź wartość ciśnienia.', 'Check the pressure value.')),
      if (_results != null) _ResultCard(rows: [
        if (_targetUnit case final unit?)
          _RRow(unit, _results![unit]!, primary: true),
        for (final e in _results!.entries)
          if (e.key != _targetUnit)
            _RRow(e.key, e.value,
                primary: _targetUnit == null && e.key == _fromUnit),
      ]),
      const _Disclaimer(),
    ],
    );
  }
}
