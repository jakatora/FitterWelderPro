// ignore_for_file: prefer_const_constructors
import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';

import '../assistant/core/tool_bridge.dart';
import '../domain/welding/purge.dart';
import '../widgets/field_pair.dart';
import '../domain/welding/pressure_conversion.dart';
import '../domain/welding/welder_calculator_input.dart';
import '../domain/welding/shielding_gas.dart';
import '../i18n/app_language.dart';
import '../services/weld_timer_service.dart';
import '../theme/app_theme.dart' show kTextMut;
import '../utils/clipboard_helper.dart';
import '../utils/decimal_input_text.dart';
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
const _kOrange = Color(0xFF09695E);
const _kBlue   = Color(0xFF316781);
const _kGreen  = Color(0xFF256949);
const _kRed    = Color(0xFFA63535);
const _kCard   = Color(0xFFFFFFFF);
const _kBorder = Color(0xFFD8E3DD);
const _kMuted  = kTextMut; // token motywu (kontrast ≥ 4,5:1)
const _kSec    = Color(0xFF41594F);

double? _num(TextEditingController c) =>
    parseDecimal(c.text);

class WelderToolsScreen extends StatefulWidget {
  /// Zakładka otwierana na starcie (jak `FitterToolsScreen(initialTab:)`).
  final int initialTab;
  const WelderToolsScreen({super.key, this.initialTab = tabGas});

  static const int tabGas = 0;
  static const int tabPurge = 1;
  static const int tabTimer = 2;
  static const int tabPressure = 3;
  static const int tabCount = 4;

  @override
  State<WelderToolsScreen> createState() => _WelderToolsScreenState();
}

String _assistantNumberText(Object? value) => value is num ? decimalInputText(value.toDouble()) : '';

abstract interface class _WelderCalculatorTab {
  Map<String, Object?> get inputFields;
  void applyInput(Map<String, Object?> fields);
}

class _WelderToolsScreenState extends State<WelderToolsScreen>
    with ToolHandleHost<WelderToolsScreen>
    implements InputToolHandle {
  late TabController _tabs;
  GlobalKey<_WeldTimerTabState> _timerKey = GlobalKey<_WeldTimerTabState>();
  final _gasKey = GlobalKey<_GasConsumptionTabState>();
  final _purgeKey = GlobalKey<_O2PurgeTabState>();
  final _pressureKey = GlobalKey<_PressureConverterTabState>();
  @override
  Map<String, Object?> get inputFields =>
      Map.unmodifiable(switch (_tabs.index) {
        WelderToolsScreen.tabGas => {
            'tab': 'gas',
            ...?_gasKey.currentState?.inputFields
          },
        WelderToolsScreen.tabPurge => {
            'tab': 'purge',
            ...?_purgeKey.currentState?.inputFields
          },
        WelderToolsScreen.tabTimer => {'tab': 'timer', ...?_timerKey.currentState?.inputFields},
        _ => {'tab': 'pressure', ...?_pressureKey.currentState?.inputFields},
      });
  @override
  String get toolId => 'welder_calculators';
  @override
  Set<String> get supportedFields =>
      const {'tab', ...GasCalculatorInput.keys, ...PurgeCalculatorInput.keys, ...PressureCalculatorInput.keys};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) markReady();
    });
  }

  @override
  Future<Set<String>> apply(Map<String, Object?> fields) async {
    if (fields.isEmpty) return {};
    if (fields.length == 1 && fields['tab'] == 'timer') {
      setState(() {
        _tabs.index = WelderToolsScreen.tabTimer;
        _timerKey = GlobalKey<_WeldTimerTabState>();
      });
      final refreshed = _timerKey;
      final waiting = Stopwatch()..start();
      while (refreshed.currentState == null && waiting.elapsed < const Duration(seconds: 2)) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || _tabs.index != WelderToolsScreen.tabTimer || !identical(_timerKey, refreshed)) {
          return fields.keys.toSet();
        }
      }
      return refreshed.currentState == null ? fields.keys.toSet() : {};
    }
    final Map<String, Object?> validated;
    final int target;
    try {
      if (fields['tab'] == 'gas') {
        validated = GasCalculatorInput.fromFields(fields).fields;
        target = WelderToolsScreen.tabGas;
      } else if (fields['tab'] == 'purge') {
        validated = PurgeCalculatorInput.fromFields(fields).fields;
        target = WelderToolsScreen.tabPurge;
      } else if (fields['tab'] == 'pressure') {
        validated = PressureCalculatorInput.fromFields(fields).fields;
        target = WelderToolsScreen.tabPressure;
      } else {
        return fields.keys.toSet();
      }
    } on FormatException {
      return fields.keys.toSet();
    }
    setState(() => _tabs.index = target);
    _WelderCalculatorTab? state() {
      if (target == WelderToolsScreen.tabGas) return _gasKey.currentState;
      if (target == WelderToolsScreen.tabPressure) return _pressureKey.currentState;
      return _purgeKey.currentState;
    }

    final waiting = Stopwatch()..start();
    while (state() == null && waiting.elapsed < const Duration(seconds: 2)) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || _tabs.index != target) return fields.keys.toSet();
    }
    if (!mounted || _tabs.index != target || state() == null) {
      return fields.keys.toSet();
    }
    state()!.applyInput(validated);
    return {};
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: WelderToolsScreen.tabCount,
      initialIndex: widget.initialTab.clamp(0, WelderToolsScreen.tabCount - 1),
      child: Builder(builder: (tabContext) {
        _tabs = DefaultTabController.of(tabContext);
        return Scaffold(
          appBar: workshopAppBar(context,
            title: Text(context.tr(
                pl: 'Gaz, formowanie i timer', en: 'Gas, purge and timer')),
            actions: [HelpButton(help: kHelpWelderTools)],
            bottom: TabBar(
              isScrollable: true,
              tabs: [
                Tab(text: context.tr(pl: 'Gaz', en: 'Gas')),
                Tab(text: context.tr(pl: 'Formowanie rur', en: 'Pipe purge')),
                Tab(text: 'Timer'),
                Tab(text: context.tr(pl: 'Ciśnienie', en: 'Pressure')),
              ],
            ),
          ),
          body: WorkspaceBody(child: TabBarView(children: [
            _GasConsumptionTab(key: _gasKey),
            _O2PurgeTab(key: _purgeKey),
            _WeldTimerTab(key: _timerKey),
            _PressureConverterTab(key: _pressureKey),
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
  const _NumField({required this.ctrl, required this.label, this.hint, this.unit, this.helper, this.onChanged, this.decimal = true});
  @override
  Widget build(BuildContext context) => FieldCaption(
    label: label,
    helper: helper,
    builder: (fieldLabel, fieldHelper) => TextField(
      controller: ctrl,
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
      gradient: LinearGradient(colors: [_kOrange.withValues(alpha: 0.10), _kOrange.withValues(alpha: 0.03)]),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: _kOrange.withValues(alpha: 0.3)),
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
    final caption = Text(label, style: const TextStyle(fontSize: 12, color: _kSec));
    final reading = CopyOnLongPress(
      value: value,
      label: label.isEmpty ? null : label,
      child: Text(value, style: TextStyle(
        fontFeatures: const [FontFeature.tabularFigures()],
        fontSize: primary ? 22 : 14,
        fontWeight: primary ? FontWeight.w800 : FontWeight.w600,
        color: color ?? (primary ? _kOrange : const Color(0xFF203039)),
        letterSpacing: primary ? -0.4 : 0,
      )),
    );
    final stack = FieldCaption.expandedFor(context);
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
    decoration: BoxDecoration(color: _kRed.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10), border: Border.all(color: _kRed.withValues(alpha: 0.3))),
    child: Text(t, style: TextStyle(fontSize: 12, color: _kRed.withValues(alpha: 0.9))),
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
      color: _kBlue.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: _kBlue.withValues(alpha: 0.2)),
    ),
    child: Text(t, style: const TextStyle(fontSize: 12, color: _kSec, height: 1.5)),
  );
}

class _NoteText extends StatelessWidget {
  final String t;
  const _NoteText(this.t);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(t, style: const TextStyle(fontSize: 12, color: _kSec, height: 1.45)),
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
        const Icon(Icons.gavel_outlined, size: 13, color: _kMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            context.tr(
              pl: 'Wynik pomocniczy — wiąże WPS / specyfikacja projektu.',
              en: 'Auxiliary result — the WPS / project specification is binding.',
            ),
            style: const TextStyle(fontSize: 11, color: _kMuted, fontStyle: FontStyle.italic),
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
    child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _kSec, letterSpacing: 0.6)),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// ZAKŁADKA: O₂ PURGE (model wykładniczy, ppm)
// ═══════════════════════════════════════════════════════════════════════════
class _O2PurgeTab extends StatefulWidget {
  const _O2PurgeTab({super.key});
  @override
  State<_O2PurgeTab> createState() => _O2PurgeTabState();
}

class _O2PurgeTabState extends State<_O2PurgeTab>
    implements _WelderCalculatorTab {
  @override
  Map<String, Object?> get inputFields => {
        'od_mm': _num(_odCtrl),
        'wall_mm': _num(_tCtrl),
        'length_mm': _num(_lCtrl),
        'flow_lpm': _num(_qCtrl),
        'initial_ppm': _num(_c0Ctrl),
        'target_ppm': _num(_targetCtrl)
      };
  @override
  void applyInput(Map<String, Object?> f) {
    _odCtrl.text = _assistantNumberText(f['od_mm']);
    _tCtrl.text = _assistantNumberText(f['wall_mm']);
    _lCtrl.text = _assistantNumberText(f['length_mm']);
    _qCtrl.text = _assistantNumberText(f['flow_lpm']);
    _c0Ctrl.text = _assistantNumberText(f['initial_ppm']);
    _targetCtrl.text = _assistantNumberText(f['target_ppm']);
    _calc();
  }

  final _odCtrl = TextEditingController();
  final _tCtrl  = TextEditingController();
  final _lCtrl  = TextEditingController();  // długość mm
  final _qCtrl  = TextEditingController();  // L/min
  final _c0Ctrl = TextEditingController(text: '210000'); // ppm O₂ na start (powietrze=210000ppm)
  final _targetCtrl = TextEditingController(text: '20'); // target ppm

  PurgeEstimate? _estimate;
  double? _target;
  String? _assessment;
  Color? _assessColor;
  String? _error;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  void dispose() {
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
      final c0 = _num(_c0Ctrl) ?? 210000;
      final target = _num(_targetCtrl) ?? 20;
      if (od == null || od <= 0 || t == null || t <= 0) { _error = _tr('Podaj OD i grubość ścianki', 'Enter OD and wall thickness'); return; }
      if (l == null || l <= 0) { _error = _tr('Podaj długość odcinka (mm)', 'Enter section length (mm)'); return; }
      if (q == null || q <= 0) { _error = _tr('Podaj przepływ gazu Q (L/min)', 'Enter gas flow Q (L/min)'); return; }
      final r = estimatePurge(
        odMm: od, wallMm: t, lengthMm: l, flowLpm: q,
        initialPpm: c0, targetPpm: target,
      );
      switch (r.error) {
        case PurgeInputError.geometry:
          _error = _tr('OD mniejszy niż 2×t', 'OD smaller than 2×t'); return;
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
      if (target <= 20)  { _assessment = _tr('Cel ≤ 20 ppm — przykładowo instalacje farmaceutyczne; wiąże specyfikacja / WPS', 'Target ≤ 20 ppm — e.g. pharma systems; the specification / WPS is binding'); _assessColor = _kGreen; }
      else if (target <= 100) { _assessment = _tr('Cel ≤ 100 ppm — przykładowo instalacje przemysłowe; wiąże specyfikacja / WPS', 'Target ≤ 100 ppm — e.g. industrial systems; the specification / WPS is binding'); _assessColor = _kOrange; }
      else { _assessment = _tr('Cel > 100 ppm — ryzyko przebarwień; sprawdź wymaganie specyfikacji', 'Target > 100 ppm — risk of discolouration; check the specification'); _assessColor = _kRed; }
    });
  }

  String _fmtTime(double sec) {
    final total = sec.ceil();
    final m = total ~/ 60;
    final s = total % 60;
    return m > 0 ? '${m}m ${s}s' : '${s}s';
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
    children: [
      _InfoBox(_tr(
        'Model wykładniczy: C(t) = C₀ × e^(−Q×t/V)\n'
        'Przykładowe cele: pharma < 20 ppm O₂, przemysł < 100 ppm O₂ — '
        'to nie progi normy; wiąże specyfikacja projektu / WPS.',
        'Exponential model: C(t) = C₀ × e^(−Q×t/V)\n'
        'Example targets: pharma < 20 ppm O₂, industry < 100 ppm O₂ — '
        'not code limits; the project specification / WPS is binding.',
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
        _RRow(_tr('Objętość odcinka', 'Section volume'), '${_estimate!.volumeL.toStringAsFixed(3)} L'),
        _RRow(_tr('Czas purge', 'Purge time'), _fmtTime(_estimate!.timeSec), primary: true),
        _RRow(_tr('Wymian objętości', 'Volume changes'), _estimate!.volumeChanges.toStringAsFixed(1)),
        _RRow(_tr('Gaz na purge', 'Purge gas'), '${(_num(_qCtrl)! * _estimate!.timeSec / 60).toStringAsFixed(1)} L'),
        const Divider(height: 16, color: _kBorder),
        _RRow(_tr('Cel', 'Target'), '${_target!.toStringAsFixed(_target! < 10 ? 1 : 0)} ppm O₂'),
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
          height: 56,
          child: OutlinedButton.icon(
            onPressed: _estimate!.timeSec <= WeldTimerService.maxPurgeSeconds
                ? () => startPurgeCountdown(context, Duration(seconds: _estimate!.timeSec.ceil()))
                : null,
            icon: const Icon(Icons.timer_outlined),
            label: Text(_tr('Start timera purge (${_fmtTime(_estimate!.timeSec)})',
                'Start purge timer (${_fmtTime(_estimate!.timeSec)})')),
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

// ═══════════════════════════════════════════════════════════════════════════
// ZAKŁADKA: ZUŻYCIE GAZU
// ═══════════════════════════════════════════════════════════════════════════
class _GasConsumptionTab extends StatefulWidget {
  const _GasConsumptionTab({super.key});
  @override
  State<_GasConsumptionTab> createState() => _GasConsumptionTabState();
}

class _GasConsumptionTabState extends State<_GasConsumptionTab>
    implements _WelderCalculatorTab {
  @override
  Map<String, Object?> get inputFields => {
        'welds': _num(_nCtrl),
        'weld_minutes': _num(_tCtrl),
        'torch_lpm': _num(_torchCtrl),
        'pre_flow_s': _num(_preCtrl),
        'post_flow_s': _num(_postCtrl),
        'purge_lpm': _num(_purgeCtrl),
        'purge_minutes': _num(_purgeTCtrl),
        'water_l': _num(_waterCtrl),
        'fill_bar': _num(_pressureCtrl),
        'reserve_bar': _num(_reserveCtrl),
        'current_bar': _num(_nowCtrl)
      };
  @override
  void applyInput(Map<String, Object?> f) {
    _nCtrl.text = _assistantNumberText(f['welds']);
    _tCtrl.text = _assistantNumberText(f['weld_minutes']);
    _torchCtrl.text = _assistantNumberText(f['torch_lpm']);
    _preCtrl.text = _assistantNumberText(f['pre_flow_s']);
    _postCtrl.text = _assistantNumberText(f['post_flow_s']);
    _purgeCtrl.text = _assistantNumberText(f['purge_lpm']);
    _purgeTCtrl.text = _assistantNumberText(f['purge_minutes']);
    _waterCtrl.text = _assistantNumberText(f['water_l']);
    _pressureCtrl.text = _assistantNumberText(f['fill_bar']);
    _reserveCtrl.text = _assistantNumberText(f['reserve_bar']);
    _nowCtrl.text = _assistantNumberText(f['current_bar']);
    _calc();
  }

  final _nCtrl    = TextEditingController(); // liczba spoin
  final _tCtrl    = TextEditingController(); // czas spawania na spoinę [min]
  final _torchCtrl= TextEditingController(text: '10'); // torch L/min
  final _preCtrl  = TextEditingController(text: '5');  // pre-flow [s]
  final _postCtrl = TextEditingController(text: '10'); // post-flow [s]
  final _purgeCtrl= TextEditingController(); // purge L/min
  final _purgeTCtrl= TextEditingController(); // czas purge [min]
  // Cylinder: WATER capacity [L] + fill pressure [bar] (+ optional residual
  // reserve). "50 L" on a cylinder is its water volume, not 50 L of gas —
  // 50 L × 200 bar ≈ 10 000 L of argon (audit 2026-09: was ~200× off).
  final _waterCtrl = TextEditingController(text: '50');
  final _pressureCtrl = TextEditingController(text: '200');
  final _reserveCtrl = TextEditingController();

  /// Odczyt manometru na butli, z której spawacz teraz spawa.
  final _nowCtrl = TextEditingController();

  double? _totalL;
  double? _gasPerCylinderL;
  double? _bottles;
  String? _error;
  String? _purgeNote;

  /// Typowe butle (pojemność wodna × ciśnienie napełnienia) — skróty.
  static const _cylinders = <(double, double)>[(20, 150), (50, 200), (50, 300)];

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  void dispose() {
    for (final c in [_nCtrl, _tCtrl, _torchCtrl, _preCtrl, _postCtrl, _purgeCtrl, _purgeTCtrl, _waterCtrl, _pressureCtrl, _reserveCtrl, _nowCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  void _calc() {
    setState(() {
      _error = null; _totalL = null; _bottles = null; _gasPerCylinderL = null; _purgeNote = null;
      final n  = _num(_nCtrl);
      final t  = _num(_tCtrl);
      if (_nCtrl.text.trim().isEmpty) return;
      final torch = _num(_torchCtrl);
      if (torch == null || torch <= 0) {
        _error = _tr('Wpisz przepływ palnika w L/min.', 'Enter the torch flow in L/min.');
        return;
      }
      if (n == null || n <= 0) { _error = _tr('Podaj liczbę spoin', 'Enter number of welds'); return; }
      if (t == null || t <= 0) { _error = _tr('Podaj czas spawania na spoinę (min)', 'Enter weld time per joint (min)'); return; }
      final g = estimateGasConsumption(
        welds: n,
        weldMinutes: t,
        torchLpm: torch,
        preFlowS: _num(_preCtrl) ?? 0,
        postFlowS: _num(_postCtrl) ?? 0,
        purgeLpm: _num(_purgeCtrl) ?? 0,
        purgeMinutes: _num(_purgeTCtrl) ?? 0,
      );
      if (g == null) { _error = _tr('Sprawdź przepływy i czasy (> 0)', 'Check flows and times (> 0)'); return; }
      // Purge liczy się tylko z parą Q + czas — jedno bez drugiego dawało
      // po cichu 0 L.
      final pq = _num(_purgeCtrl) ?? 0;
      final pt = _num(_purgeTCtrl) ?? 0;
      _purgeNote = (pq > 0) != (pt > 0)
          ? _tr('Purge: podaj i przepływ Q, i czas — bez pary gaz formujący liczy się jako 0 L.',
                'Purge: enter both the flow Q and the time — without the pair the purge gas counts as 0 L.')
          : null;
      _totalL = g.totalL;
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
    });
  }

  @override
  Widget build(BuildContext context) {
    final pcs = _tr('szt.', 'pcs');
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
        FieldPair(
          left: _NumField(ctrl: _purgeCtrl, label: _tr('Purge Q (L/min)', 'Purge Q (L/min)'), hint: '10', unit: 'L/min', onChanged: _calc),
          right: _NumField(ctrl: _purgeTCtrl, label: _tr('Czas purge (min)', 'Purge time (min)'), hint: '2', unit: 'min', onChanged: _calc),
        ),
        if (_purgeNote != null) _NoteText(_purgeNote!),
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
        if (_totalL != null && _bottles != null) _ResultCard(rows: [
          _RRow(_tr('Łącznie gazu', 'Total gas'), '${_totalL!.toStringAsFixed(0)} L', primary: true),
          const Divider(height: 16, color: _kBorder),
          _RRow(_tr('Gaz w 1 butli ≈ V × (p − p_rez)', 'Gas per cylinder ≈ V × (p − p_res)'), '${_gasPerCylinderL!.toStringAsFixed(0)} L'),
          _RRow(_tr('Liczba butli', 'Number of cylinders'), '${_bottles!.toStringAsFixed(2)} $pcs'),
          _RRow(_tr('Do zamówienia (zaokrąglone w górę)', 'To order (rounded up)'), '${_bottles!.ceil()} $pcs', color: _kOrange),
          _NoteText(_tr(
            'Przybliżenie gazu doskonałego. Dostawcy podają dla argonu 50 L / 200 bar ok. 10,7 m³ — '
            'wynik jest więc lekko zachowawczy.',
            'Ideal-gas approximation. Suppliers list about 10.7 m³ for argon 50 L / 200 bar — '
            'so the result is slightly conservative.',
          )),
        ]),
        if (_error != null) _ErrBox(_error!),
        _SecLabel(_tr('Na ile starczy tej butli?', 'How long will this cylinder last?')),
        _NumField(
          ctrl: _nowCtrl,
          label: _tr('Manometr butli teraz', 'Cylinder gauge now'),
          hint: '60',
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

  List<Widget> _remainingCard() {
    final now = _num(_nowCtrl);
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
    if (r == null) {
      return [
        _ErrBox(_tr('Ciśnienie musi być wyższe niż rezerwa, a przepływ > 0.',
            'The pressure must be above the reserve and the flow > 0.')),
      ];
    }
    final wholeMinutes = r.flowMinutes.round();
    final h = wholeMinutes ~/ 60;
    final m = wholeMinutes % 60;
    final time = h > 0 ? '$h h $m min' : '$m min';
    return [
      _ResultCard(rows: [
        _RRow(_tr('Ciągły wypływ z palnika', 'Continuous torch flow'), time, primary: true),
        _RRow(_tr('Gaz do rezerwy', 'Gas to the reserve'), '${r.gasL.toStringAsFixed(0)} L'),
        if (r.welds != null)
          _RRow(_tr('Pełne spoiny z przedmuchem palnika', 'Whole welds including torch pre/post-flow'),
              '≈ ${r.welds!.floor()}', color: _kOrange),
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
  final left = timer.remaining ?? timer.elapsed;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.tr(pl: 'Przerwać odliczanie?', en: 'Stop the countdown?')),
      content: Text(ctx.tr(
        pl: 'Biegnie $modeName (${_fmtClock(left)}). Zmiana skasuje ten czas.',
        en: '$modeName is running (${_fmtClock(left)}). Changing it clears that time.',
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
    {WeldTimerService? service}) async {
  final timer = service ?? WeldTimerService.instance;
  if (duration <= Duration.zero || duration > const Duration(seconds: WeldTimerService.maxPurgeSeconds)) {
    return false;
  }
  if (timer.hasProgress && !await confirmWeldTimerInterrupt(context, timer)) {
    return false;
  }
  timer.startPurge(duration);
  if (!context.mounted) return true;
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

String _fmtClock(Duration d) {
  final total = d.inSeconds;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

String _fmtPlain(double v) {
  if (v == v.roundToDouble()) return v.toStringAsFixed(0);
  var s = v.toStringAsFixed(2);
  while (s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

class _WeldTimerTab extends StatefulWidget {
  const _WeldTimerTab({super.key});
  @override State<_WeldTimerTab> createState() => _WeldTimerTabState();
}

class _WeldTimerTabState extends State<_WeldTimerTab> {
  final WeldTimerService _timer = WeldTimerService.instance;

  // Stable controls only: elapsed/remaining ticks must not invalidate every
  // delayed AI reply. Manual controls and finishing do change this snapshot.
  Map<String, Object?> get inputFields => {
    'mode': _timer.mode.name,
    'running': _timer.running,
    'finished': _timer.finished,
    'control_revision': _timer.controlRevision,
    'target_seconds': _timer.target == null ? null : _timer.target!.inMilliseconds / 1000,
    if (_timer.mode == WeldTimerMode.cool) ...{
      'cool_minutes': _num(_coolTimeCtrl),
      'max_c': _num(_maxTempCtrl),
      'configured_max_c': _timer.maxInterpassC,
      'max_c_valid': _maxTempCtrl.text.trim().isEmpty || (_num(_maxTempCtrl) != null && _num(_maxTempCtrl)! > 0),
    },
    if (_timer.mode == WeldTimerMode.purge)
      'purge_seconds': int.tryParse(_purgeInputCtrl.text.trim()),
  };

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
    // Timer NIE jest zatrzymywany — to serwis, liczy dalej.
    _maxTempCtrl.dispose();
    _coolTimeCtrl.dispose();
    _purgeInputCtrl.dispose();
    super.dispose();
  }

  void _applyMaxTemp() => _timer.setMaxInterpass(_num(_maxTempCtrl));

  void _applyCoolTime() {
    final min = _num(_coolTimeCtrl);
    if (min == null) return;
    _timer.setCoolTime(Duration(milliseconds: (min.clamp(0, 600) * 60000).round()));
  }

  void _applyPurge() {
    final s = int.tryParse(_purgeInputCtrl.text.trim());
    if (s != null) _timer.setPurgeSeconds(s);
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
    final target = _timer.target;
    final elapsed = _timer.elapsed;
    final remaining = _timer.remaining;
    final progress = (target != null && target.inMilliseconds > 0)
        ? (elapsed.inMilliseconds / target.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final alarmText = weldTimerAlarmText(_timer.currentAlarm,
        english: context.language == AppLanguage.en);

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        // Wybór trybu
        Row(children: [
          for (final m in [
            (WeldTimerMode.weld, _tr('Spawanie', 'Welding')),
            (WeldTimerMode.cool, _tr('Chłodzenie', 'Cooldown')),
            (WeldTimerMode.purge, 'Purge'),
          ])
            Expanded(child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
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
            left: _NumField(ctrl: _maxTempCtrl, label: _tr('Maks. temp. międzyściegowa z WPS (°C)', 'Max. interpass temp. from WPS (°C)'), hint: '150', unit: '°C', onChanged: _applyMaxTemp),
            right: _NumField(ctrl: _coolTimeCtrl, label: _tr('Czas chłodz. (min)', 'Cool time (min)'), hint: '2', unit: 'min', onChanged: _applyCoolTime),
          ),
          const SizedBox(height: 12),
        ],
        if (mode == WeldTimerMode.purge) ...[
          _NumField(ctrl: _purgeInputCtrl, label: _tr('Czas purge (s)', 'Purge time (s)'), hint: '90', unit: 's', onChanged: _applyPurge, decimal: false),
          const SizedBox(height: 12),
        ],

        // Wyświetlacz czasu: odliczanie pokazuje, ile ZOSTAŁO; stoper — ile minęło.
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: finished ? _kGreen.withValues(alpha: 0.15) : _kCard,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: finished ? _kGreen : _kBorder, width: finished ? 2 : 1),
          ),
          child: Column(children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                _fmtClock(remaining ?? elapsed),
                key: const ValueKey('weld-timer-display'),
                style: TextStyle(fontSize: 64, fontWeight: FontWeight.w800, letterSpacing: 2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: finished ? _kGreen : (running ? _kOrange : _kSec)),
              ),
            ),
            if (target != null) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: progress,
                backgroundColor: _kBorder,
                valueColor: AlwaysStoppedAnimation(finished ? _kGreen : _kOrange),
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 6),
              Text('${_tr('minęło', 'elapsed')} ${_fmtClock(elapsed)} / ${_fmtClock(target)}',
                   style: const TextStyle(fontSize: 13, color: _kMuted)),
            ],
            if (finished) ...[
              const SizedBox(height: 10),
              Text(_tr('✓ CZAS MINĄŁ', '✓ TIME UP'),
                   style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: _kGreen)),
              const SizedBox(height: 6),
              Text(
                alarmText.body,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: _kSec, fontWeight: FontWeight.w600),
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
              onPressed: running ? _timer.pause : _timer.start,
              icon: Icon(running ? Icons.pause : Icons.play_arrow, size: 32),
              label: Text(
                running
                    ? _tr('Pauza', 'Pause')
                    : (finished ? _tr('Jeszcze raz', 'Again') : _tr('Start', 'Start')),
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
      color: selected ? _kOrange.withValues(alpha: 0.15) : _kCard,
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
            border: Border.all(color: selected ? _kOrange : _kBorder, width: selected ? 2 : 1),
          ),
          child: Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: selected ? _kOrange : _kSec)),
        ),
      ),
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// ZAKŁADKA: PRZELICZNIK CIŚNIENIA
// ═══════════════════════════════════════════════════════════════════════════
class _PressureConverterTab extends StatefulWidget {
  const _PressureConverterTab({super.key});
  @override State<_PressureConverterTab> createState() => _PressureConverterTabState();
}

class _PressureConverterTabState extends State<_PressureConverterTab> implements _WelderCalculatorTab {
  final _valCtrl = TextEditingController();
  String _fromUnit = 'bar';

  // mbar i słupy wody — tak podaje się ciśnienie formowania i korków purge.
  // Wartości umowne: 1 mmH₂O = 9,80665 Pa; 1 inH₂O = 25,4 mmH₂O = 249,08891 Pa
  // (ρ = 1000 kg/m³, g = 9,80665 m/s²).
  final Map<String, double> _toBar = welderPressureFactors;

  @override
  Map<String, Object?> get inputFields => {'value': _num(_valCtrl), 'from': _fromUnit};

  @override
  void applyInput(Map<String, Object?> fields) {
    _valCtrl.text = _assistantNumberText(fields['value']);
    _fromUnit = fields['from'] as String;
    _calc();
  }

  Map<String, String>? _results;
  String _tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override void dispose() { _valCtrl.dispose(); super.dispose(); }

  void _calc() {
    setState(() {
      _results = null;
      final v = _num(_valCtrl);
      if (v == null) return;
      final values = convertWelderPressure(v, _fromUnit);
      if (values == null) return;
      _results = {};
      for (final e in values.entries) {
        _results![e.key] = e.value.toStringAsFixed(e.key == 'Pa' ? 0 : 4);
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListView(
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
      if (_results != null) _ResultCard(rows: [
        for (final e in _results!.entries) _RRow(e.key, e.value, primary: e.key == _fromUnit),
      ]),
      const _Disclaimer(),
    ],
  );
}
