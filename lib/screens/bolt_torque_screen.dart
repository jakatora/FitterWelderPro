// ignore_for_file: prefer_const_constructors

import 'dart:convert';

import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/bolting/bolt_torque.dart';

import '../i18n/app_language.dart';
import '../services/flange_catalog.dart';
import '../utils/clipboard_helper.dart';
import '../theme/app_theme.dart' show kTextMut;

// Bolt torque calculator for flanged joints — ASME PCC-1 approach.
//
// Formula used: T = K × F × d
//   T = torque [N·m]
//   K = nut factor (lube-dependent: ~0.20 dry, ~0.16 Cu anti-seize, ~0.13 Ni)
//   F = bolt preload [N]  (we target 50-75% of bolt SMYS for ASME PCC-1)
//   d = nominal bolt diameter [m]
//
// Bolt preload F = σ_target × A_s
//   σ_target = preload fraction × yield strength (SMYS)
//   A_s     = tensile stress area per ASME B1.1 for inch UN threads:
//             A_s = 0.7854 × (d − 0.9743/n)²  [in²], n = threads per inch
//   Thread series per ASME B16.5 stud bolts: UNC up to 1", 8UN above 1".
//   Arithmetic lives in lib/domain/bolting/bolt_torque.dart (tested there).
//
// Bolt grades supported (ASME A193):
//   B7   — standard CS for most service, SMYS depends on diameter
//   B7M  — modified B7, lower hardness for NACE / sour service
//   B16  — Cr-Mo for high T (≤540°C steam)
//   B8M  — SS 316, lower strength but corrosion-resistant
//
// Limits and disclaimers per ASME PCC-1:
//   - This is an approximation. Real assemblies should use manufacturer-
//     specific torque charts when available, especially for non-standard
//     gaskets (spiral-wound w/ inner ring, RTJ, lined flanges).
//   - Lined-flange rechecks follow the specific manufacturer’s procedure.
//   - Assembly pass ranges are defined by pcc1LegacyRounds.

const _kBg = Color(0xFFF6F9F7);
const _kCard = Color(0xFFFFFFFF);
const _kBorder = Color(0xFFD8E3DD);
const _kAccent = Color(0xFF09695E);
const _kTextSec = Color(0xFF41594F);
const _kTextMut = kTextMut;
const _kGold = Color(0xFF75561A);

class BoltTorqueScreen extends StatefulWidget {
  const BoltTorqueScreen({super.key, this.initialSize});
  final String? initialSize;

  @override
  State<BoltTorqueScreen> createState() => _BoltTorqueScreenState();
}

class _BoltTorqueScreenState extends State<BoltTorqueScreen> {

  // ─── Input state ────────────────────────────────────────────────────────
  String _boltSize = 'M16';
  String _grade = '8.8';
  bool get _metric => torqueBoltSize(_boltSize) is MetricTorqueBolt;
  Map<String, int> get _grades {
    final size = torqueBoltSize(_boltSize);
    return size is MetricTorqueBolt ? size.grades : kBoltGradeSmysMpa;
  }

  void _selectSize(String size) {
    _boltSize = size;
    if (!_grades.containsKey(_grade)) _grade = _grades.keys.first;
  }

  String _lube = 'cu_anti_seize';
  double _preloadFraction = 0.50; // 50% of SMYS — ASME PCC-1 default

  /// Flange-driven preset. When set, the bolt size dropdown is filled from
  /// the catalog and the bolt count surfaces on the result card. Null = manual
  /// mode (the original behaviour — user picks bolt size directly).
  int? _flangeDn;
  int? _flangeClass;
  int? _flangeBoltCount;

  void _applyFlangePreset(int dn, int cls, {bool persist = true}) {
    final b = FlangeCatalog.lookup(dn, cls);
    if (b == null) {
      // DN/Class combo missing from the APP's catalogue (the catalogue covers
      // the full picker grid; this is a guard, not a claim about B16.5).
      // Drop the stale preset chip so the user isn't left thinking the old
      // bolt count still applies, and tell them to pick a valid combo.
      setState(() {
        _flangeDn = null;
        _flangeClass = null;
        _flangeBoltCount = null;
      });
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          backgroundColor: _kCard,
          content: Text(
            context.tr(
              pl: 'Brak DN$dn × Class $cls w katalogu aplikacji — wybierz śrubę ręcznie wg ASME B16.5.',
              en: 'DN$dn × Class $cls is not in the app catalogue — pick the bolt manually per ASME B16.5.',
            ),
            style: const TextStyle(color: _kTextSec, fontSize: 12),
          ),
        ),
      );
      return;
    }
    setState(() {
      _flangeDn = dn;
      _flangeClass = cls;
      _flangeBoltCount = b.boltCount;
      _selectSize(b.boltSize);
    });
    _recalculate(persist: persist);
  }

  void _clearFlangePreset() {
    setState(() {
      _flangeDn = null;
      _flangeClass = null;
      _flangeBoltCount = null;
    });
    _savePrefs();
  }

  // Results
  double? _torqueNm;
  double? _torqueFtLb;
  double? _preloadKN;
  double? _stressAreaMm2;
  String? _threadDesignation;

  // ─── Reference data ──────────────────────────────────────────────────────
  // Bolt sizes, threads per inch (UNC ≤ 1", 8UN > 1" per ASME B16.5) and the
  // tensile stress area come from lib/domain/bolting/bolt_torque.dart.

  // ─── Calculation ─────────────────────────────────────────────────────────
  void _recalculate({bool persist = true}) {
    final size = torqueBoltSize(_boltSize);
    final smys = _grades[_grade];
    final k = kBoltNutFactors[_lube];
    if (size == null || smys == null || k == null) {
      setState(() {
        _torqueNm = null;
        _torqueFtLb = null;
        _preloadKN = null;
        _stressAreaMm2 = null;
        _threadDesignation = null;
      });
      return;
    }

    // T = K × F × d, F = frac × SMYS × A_s, A_s per ASME B1.1 (UN thread).
    final r = boltTorque(
      size: size,
      smysMpa: smys.toDouble(),
      nutFactor: k,
      preloadFraction: _preloadFraction,
    );

    setState(() {
      _torqueNm = r.torqueNm;
      _torqueFtLb = r.torqueFtLb;
      _preloadKN = r.preloadKN;
      _stressAreaMm2 = r.stressAreaMm2;
      _threadDesignation = size.threadDesignation;
    });
    if (persist) _savePrefs();
  }

  // Autosave so a fitter who backs out mid-pick doesn't lose their setup
  // (DN, class, grade, lube, preload %) and have to start from defaults.
  static const _kPrefBoltSize = 'bolt_torque.bolt_size';
  static const _kPrefGrade = 'bolt_torque.grade';
  static const _kPrefLube = 'bolt_torque.lube';
  static const _kPrefPreload = 'bolt_torque.preload_fraction';
  static const _kPrefFlangeDn = 'bolt_torque.flange_dn';
  static const _kPrefFlangeClass = 'bolt_torque.flange_class';

  static const _setupKey = 'bolt_torque.setup_v2';
  static Future<void>? _pendingSave;
  bool _edited = false;

  Map<String, Object?> get _setupSnapshot => Map.unmodifiable({
        'bolt_size': _boltSize,
        'grade': _grade,
        'lube': _lube,
        'preload_fraction': _preloadFraction,
        'flange_dn': _flangeDn,
        'flange_class': _flangeClass,
      });

  Set<String> get _setupFields => const {
        'bolt_size',
        'grade',
        'lube',
        'preload_fraction',
        'flange_dn',
        'flange_class'
      };

  Future<Set<String>> _restoreSetup(Map<String, Object?> fields) async {
    final rejected = fields.keys.toSet().difference(_setupFields);
    final size = fields['bolt_size'] is String
        ? torqueBoltSize(fields['bolt_size'] as String)
        : null;
    final grade = fields['grade'],
        lube = fields['lube'],
        frac = fields['preload_fraction'];
    if (size == null) rejected.add('bolt_size');
    final grades = size is MetricTorqueBolt ? size.grades : kBoltGradeSmysMpa;
    if (!grades.containsKey(grade)) rejected.add('grade');
    if (!kBoltNutFactors.containsKey(lube)) rejected.add('lube');
    if (frac is! num || !frac.isFinite || frac < .30 || frac > .75) {
      rejected.add('preload_fraction');
    }
    final dn = fields['flange_dn'], cls = fields['flange_class'];
    final preset =
        dn is int && cls is int ? FlangeCatalog.lookup(dn, cls) : null;
    if ((dn != null || cls != null) &&
        (preset == null || preset.boltSize != size?.label)) {
      rejected.addAll({'flange_dn', 'flange_class'});
    }
    if (rejected.isNotEmpty || !mounted) {
      return rejected.isEmpty ? fields.keys.toSet() : rejected;
    }
    setState(() {
      _boltSize = size!.label;
      _grade = grade as String;
      _lube = lube as String;
      _preloadFraction = (frac as num).toDouble();
      _flangeDn = preset == null ? null : dn as int;
      _flangeClass = preset == null ? null : cls as int;
      _flangeBoltCount = preset?.boltCount;
    });
    _recalculate(persist: false);
    return {};
  }

  Future<void> _loadPrefs() async {
    final pending = _pendingSave;
    if (pending != null) await pending;
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _edited) return;
    final stored = prefs.get(_setupKey);
    if (stored is String) {
      try {
        final data = jsonDecode(stored);
        if (data is Map<String, dynamic> && (await _restoreSetup(data)).isEmpty) return;
      } on FormatException {
        // Earlier versions stored each field separately.
      }
    }
    if (!mounted || _edited) return;
    final boltSize = prefs.getString(_kPrefBoltSize);
    final grade = prefs.getString(_kPrefGrade);
    final lube = prefs.getString(_kPrefLube);
    final preload = prefs.getDouble(_kPrefPreload);
    final dn = prefs.getInt(_kPrefFlangeDn);
    final cls = prefs.getInt(_kPrefFlangeClass);
    setState(() {
      if (boltSize != null && torqueBoltSize(boltSize) != null) {
        _selectSize(boltSize);
      }
      if (boltSize == null &&
          (kBoltGradeSmysMpa.containsKey(grade) ||
              lube != null ||
              preload != null ||
              dn != null)) {
        _selectSize('5/8');
      }
      if (grade != null && _grades.containsKey(grade)) _grade = grade;
      if (lube != null && kBoltNutFactors.containsKey(lube)) _lube = lube;
      if (preload != null && preload >= 0.30 && preload <= 0.75) {
        _preloadFraction = preload;
      }
    });
    if (dn != null && cls != null) {
      _applyFlangePreset(dn, cls, persist: false);
    } else {
      _recalculate(persist: false);
    }
  }

  void _savePrefs() {
    _edited = true;
    final snapshot = jsonEncode(_setupSnapshot);
    Future<void> write() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_setupKey, snapshot);
    }
    final previous = _pendingSave;
    final next = (previous == null ? write() : previous.then((_) => write()))
        .catchError((Object error) {
      debugPrint('bolt torque preferences: $error');
    });
    _pendingSave = next;
    next.whenComplete(() {
      if (identical(_pendingSave, next)) _pendingSave = null;
    });
  }

  @override
  void initState() {
    super.initState();
    final requested = widget.initialSize;
    if (requested != null && torqueBoltSize(requested) is MetricTorqueBolt) {
      // A lookup is temporary. Do not overwrite or mix in an old flange preset.
      _selectSize(requested);
      _recalculate(persist: false);
      return;
    }
    _recalculate(persist: false);
    _loadPrefs().catchError((Object error) {
      debugPrint('bolt torque preferences: $error');
    });
  }

  // ─── UI ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: workshopAppBar(context,
        backgroundColor: _kCard,
        title: Text(context.tr(pl: 'Moment dokręcania', en: 'Bolt torque'),
            maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: WorkspaceBody(maxWidth: 800, child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _SectionCard(
            title: context.tr(pl: 'Śruba', en: 'Bolt'),
            child: Column(
              children: [
                _DropdownRow(
                  label: context.tr(pl: 'Rodzaj gwintu', en: 'Thread system'),
                  value: _metric,
                  items: const [true, false],
                  labelOf: (metric) => metric
                      ? context.tr(pl: 'Metryczny (M)', en: 'Metric (M)')
                      : context.tr(
                          pl: 'Calowy (UNC / 8UN)', en: 'Inch (UNC / 8UN)'),
                  onChanged: (metric) {
                    if (metric == _metric) return;
                    setState(() {
                      _selectSize(metric ? 'M16' : '5/8');
                      _flangeDn = _flangeClass = _flangeBoltCount = null;
                    });
                    _recalculate();
                  },
                ),
                const SizedBox(height: 10),
                _DropdownRow<String>(
                  label: context.tr(pl: 'Rozmiar śruby', en: 'Bolt size'),
                  value: _boltSize,
                  items: [
                    for (final s
                        in (_metric ? kMetricTorqueBolts : kFlangeBoltSizes))
                      s.label
                  ],
                  labelOf: (v) => torqueBoltSize(v)!.threadDesignation,
                  onChanged: (v) {
                    setState(() {
                      _selectSize(v);
                      _flangeDn = _flangeClass = _flangeBoltCount = null;
                    });
                    _recalculate();
                  },
                ),
                const SizedBox(height: 10),
                _DropdownRow(
                  label: _metric
                      ? context.tr(
                          pl: 'Klasa wytrzymałości (ISO 898-1)',
                          en: 'Property class (ISO 898-1)')
                      : context.tr(pl: 'Klasa (A193)', en: 'Grade (A193)'),
                  value: _grade,
                  items: _grades.keys.toList(),
                  subtitles: {
                    'B7': context.tr(
                        pl: 'Stal węglowa — zastosowania ogólne',
                        en: 'Standard CS — general purpose'),
                    'B7M': context.tr(
                        pl: 'Środowisko z H₂S / NACE (≤22 HRC)',
                        en: 'Sour service / NACE (≤22 HRC)'),
                    'B16': context.tr(
                        pl: 'Cr-Mo — wysoka temperatura (para ≤540°C)',
                        en: 'Cr-Mo — high T (steam ≤540°C)'),
                    'B8M': context.tr(
                        pl: 'Stal nierdzewna 316 — niższa wytrzymałość',
                        en: 'SS 316 — corrosion, lower strength'),
                  },
                  onChanged: (v) {
                    setState(() => _grade = v);
                    _recalculate();
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          if (!_metric) ...[
            _SectionCard(
              title: context.tr(
                  pl: 'Dobór według kołnierza (B16.5)', en: 'Flange preset (B16.5)'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr(
                      pl: 'Wybierz DN i klasę kołnierza, aby dobrać rozmiar i liczbę śrub.',
                      en: 'Pick DN & class — bolt size and count fill in automatically.',
                    ),
                    style: const TextStyle(
                        fontSize: 11, color: _kTextMut, height: 1.4),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _DropdownRow(
                          label: context.tr(pl: 'DN', en: 'DN'),
                          value: _flangeDn ?? 50,
                          items: FlangeCatalog.dns,
                          labelOf: FlangeCatalog.dnLabel,
                          onChanged: (v) =>
                              _applyFlangePreset(v, _flangeClass ?? 150),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _DropdownRow(
                          label: context.tr(pl: 'Klasa', en: 'Class'),
                          value: _flangeClass ?? 150,
                          items: FlangeCatalog.classes,
                          labelOf: (c) => '#$c',
                          onChanged: (v) =>
                              _applyFlangePreset(_flangeDn ?? 50, v),
                        ),
                      ),
                    ],
                  ),
                  if (_flangeBoltCount != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: _kGold.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        border:
                            Border.all(color: _kGold.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.bolt_outlined, color: _kGold, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              context.tr(
                                pl: '$_flangeBoltCount × $_boltSize" śrub',
                                en: '$_flangeBoltCount × $_boltSize" bolts',
                              ),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: _kGold,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: _clearFlangePreset,
                            child:
                                Text(context.tr(pl: 'Ręcznie', en: 'Manual')),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          _SectionCard(
            title: context.tr(
                pl: 'Smarowanie i napięcie wstępne', en: 'Lubrication & preload'),
            child: Column(
              children: [
                _DropdownRow(
                  label:
                      context.tr(pl: 'Smar (współczynnik K)', en: 'Lube (K-factor)'),
                  value: _lube,
                  items: const [
                    'dry',
                    'oil',
                    'cu_anti_seize',
                    'ni_anti_seize',
                    'moly_paste'
                  ],
                  labelOf: (v) {
                    final k = kBoltNutFactors[v]!;
                    return '${_lubeName(v, context)}  •  K=${k.toStringAsFixed(2)}';
                  },
                  onChanged: (v) {
                    setState(() => _lube = v);
                    _recalculate();
                  },
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.tr(
                          pl: 'Naprężenie (% SMYS)',
                          en: 'Preload (% SMYS)',
                        ),
                        style: const TextStyle(color: _kTextSec, fontSize: 13),
                      ),
                    ),
                    Text(
                      '${(_preloadFraction * 100).toStringAsFixed(0)} %',
                      style: const TextStyle(
                        color: _kAccent,
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: _preloadFraction,
                  min: 0.30,
                  max: 0.75,
                  divisions: 9,
                  semanticFormatterCallback: (v) => '${(v * 100).round()} % SMYS',
                  activeColor: _kAccent,
                  inactiveColor: _kBorder,
                  onChanged: (v) {
                    setState(() => _preloadFraction = v);
                    _recalculate();
                  },
                ),
                Text(
                  context.tr(
                    pl: 'Docelowe naprężenie w śrubie dobiera się z ograniczeń kołnierza, uszczelki i śrub '
                        '(ASME PCC-1, zał. O) albo z procedury złącza — suwak to tylko założenie do obliczeń.',
                    en: 'The target bolt stress is chosen from the flange, gasket and bolt limits '
                        '(ASME PCC-1, Appendix O) or the joint procedure — the slider is only a calculation input.',
                  ),
                  style: const TextStyle(
                      color: _kTextMut, fontSize: 11, height: 1.4),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // ─── Result card ────────────────────────────────────────────────
          if (_torqueNm != null)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    _kAccent.withValues(alpha: 0.20),
                    _kAccent.withValues(alpha: 0.05)
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: _kAccent.withValues(alpha: 0.4), width: 1.5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.bolt_outlined, color: _kAccent, size: 22),
                      const SizedBox(width: 8),
                      Expanded(child: Text(
                        context.tr(
                            pl: 'Śruba $_threadDesignation · $_grade',
                            en: 'Bolt $_threadDesignation · $_grade'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF203039),
                        ),
                      )),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 14,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        children: [
                          Text(_torqueNm!.toStringAsFixed(0), style: TextStyle(
                              fontSize: 42, fontWeight: FontWeight.w900,
                              color: _kAccent, height: 1)),
                          const Text('N·m', style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w600, color: _kTextSec)),
                        ],
                      ),
                      Text(
                        '${_torqueFtLb!.toStringAsFixed(0)} ft·lb',
                        style: const TextStyle(fontSize: 14, color: _kTextMut,
                            fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.tr(
                      pl: 'Siła napięcia wstępnego: ${_preloadKN!.toStringAsFixed(1)} kN',
                      en: 'Preload: ${_preloadKN!.toStringAsFixed(1)} kN',
                    ),
                    style: const TextStyle(color: _kTextMut, fontSize: 12),
                  ),
                  if (_stressAreaMm2 != null && _threadDesignation != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      context.tr(
                        pl: 'Gwint $_threadDesignation · A_s = '
                            '${_stressAreaMm2!.toStringAsFixed(0)} mm² (${_metric ? 'ISO 898-1' : 'ASME B1.1'})',
                        en: 'Thread $_threadDesignation · A_s = '
                            '${_stressAreaMm2!.toStringAsFixed(0)} mm² (${_metric ? 'ISO 898-1' : 'ASME B1.1'})',
                      ),
                      style: const TextStyle(color: _kTextMut, fontSize: 11),
                    ),
                  ],
                  if (_flangeBoltCount != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      context.tr(
                        pl: '$_flangeBoltCount śrub × ${_torqueNm!.toStringAsFixed(0)} N·m, rundy wg ASME PCC-1',
                        en: '$_flangeBoltCount bolts × ${_torqueNm!.toStringAsFixed(0)} N·m, rounds per ASME PCC-1',
                      ),
                      style: const TextStyle(
                          color: _kTextMut,
                          fontSize: 11,
                          fontStyle: FontStyle.italic),
                    ),
                  ],
                  const SizedBox(height: 10),
                  // PCC-1-2019 Table 1 (legacy): round moments in N·m and ft·lb,
                  // so the monter does not do the percentages in his head.
                  for (final r in pcc1LegacyRounds(_torqueNm!))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '${context.tr(pl: 'Runda', en: 'Round')} ${r.round}: '
                        '${r.label} → ${r.formatNm()} N·m (${r.formatFtLb()} ft·lb)',
                        style: const TextStyle(color: _kTextSec, fontSize: 12),
                      ),
                    ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            final s =
                                '${_torqueNm!.toStringAsFixed(0)} N·m (${_torqueFtLb!.toStringAsFixed(0)} ft·lb)';
                            copyToClipboard(context, s, label: context.tr(pl: 'Moment', en: 'Torque'));
                          },
                          icon: const Icon(Icons.copy, size: 16),
                          label: Text(context.tr(pl: 'Kopiuj', en: 'Copy')),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _kAccent,
                            side: BorderSide(
                                color: _kAccent.withValues(alpha: 0.5)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Full handover note for WhatsApp/SMS to foreman: torque
                      // alone isn't enough — they need bolt size, grade, lube
                      // and the star-pattern reminder to repeat the job.
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            final flangeLine = (_flangeDn != null &&
                                    _flangeClass != null)
                                ? 'DN$_flangeDn #$_flangeClass'
                                    '${_flangeBoltCount != null ? ' (${_flangeBoltCount}x)' : ''}\n'
                                : '';
                            final lubeLine = _lubeName(_lube, context);
                            final factor = kBoltNutFactors[_lube]!.toStringAsFixed(2);
                            final msg = context.tr(
                              pl: '$flangeLine' 'Śruba: $_threadDesignation $_grade\n'
                                  'Smar: $lubeLine · K=${factor.replaceAll('.', ',')}\n'
                                  'Naprężenie: ${(_preloadFraction * 100).toStringAsFixed(0)}% SMYS\n'
                                  'Moment obliczeniowy: ${_torqueNm!.toStringAsFixed(0)} N·m '
                                  '(${_torqueFtLb!.toStringAsFixed(0)} ft·lb)\n'
                                  '${pcc1ShareLines(_torqueNm!, english: false)}',
                              en: '${flangeLine}Bolt: $_threadDesignation $_grade\n'
                                  'Lube: $lubeLine · K=$factor\n'
                                  'Preload: ${(_preloadFraction * 100).toStringAsFixed(0)}% SMYS\n'
                                  'Calculated torque: ${_torqueNm!.toStringAsFixed(0)} N·m '
                                  '(${_torqueFtLb!.toStringAsFixed(0)} ft·lb)\n'
                                  '${pcc1ShareLines(_torqueNm!, english: true)}',
                            );
                            Share.share(msg,
                                subject: context.tr(
                                    pl: 'Moment dokręcania',
                                    en: 'Bolt torque'));
                          },
                          icon: const Icon(Icons.ios_share, size: 16),
                          label:
                              Text(context.tr(pl: 'Udostępnij', en: 'Share')),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _kAccent,
                            side: BorderSide(
                                color: _kAccent.withValues(alpha: 0.5)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          if (_torqueNm == null)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: _kCard,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _kBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.help_outline, color: _kTextMut, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      context.tr(
                        pl: 'Brak wyniku — sprawdź, czy wybrany rozmiar śruby '
                            'i klasa są obsługiwane (B7 / B7M / B16 / B8M).',
                        en: 'No result — make sure the selected bolt size and '
                            'grade are supported (B7 / B7M / B16 / B8M).',
                      ),
                      style: const TextStyle(
                          color: _kTextSec, fontSize: 12, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),

          const SizedBox(height: 14),

          // ─── Star pattern reference ─────────────────────────────────────
          _SectionCard(
            title: context.tr(
                pl: 'Procedura skręcania (ASME PCC-1)',
                en: 'Tightening procedure (ASME PCC-1)'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _StepLine(
                    num: '1',
                    text: context.tr(
                        pl: 'Sprawdź w procedurze złącza stan gwintów i powierzchni oporowej. W obliczeniu przyjęto: ${_lubeName(_lube, context)}.',
                        en: 'Check the joint procedure for the thread and bearing surface condition. This calculation uses: ${_lubeName(_lube, context)}.')),
                _StepLine(
                    num: '2',
                    text: context.tr(
                        pl: 'Ręcznie dokręć wszystkie śruby',
                        en: 'Hand-tighten all bolts')),
                _StepLine(
                    num: '3',
                    text: context.tr(
                        pl: 'Runda 1: 20–30 % momentu — na krzyż (sprawdzaj równoległość szczeliny)',
                        en: 'Round 1: 20–30 % of target — cross pattern (check the flange gap)')),
                _StepLine(
                    num: '4',
                    text: context.tr(
                        pl: 'Runda 2: 50–70 % momentu — na krzyż',
                        en: 'Round 2: 50–70 % of target — cross pattern')),
                _StepLine(
                    num: '5',
                    text: context.tr(
                        pl: 'Runda 3: 100 % momentu — na krzyż',
                        en: 'Round 3: 100 % of target — cross pattern')),
                _StepLine(
                    num: '6',
                    text: context.tr(
                        pl: 'Runda 4: 100 % — okrężnie, aż nakrętki przestaną się obracać',
                        en: 'Round 4: 100 % — circular, until no further nut rotation')),
                _StepLine(
                    num: '7',
                    text: context.tr(
                        pl: 'Runda 5: jeśli czas pozwala — po min. 4 h powtórz rundę 4 (ASME PCC-1, tab. 1)',
                        en: 'Round 5: time permitting — after a minimum of 4 h repeat Round 4 (ASME PCC-1, Table 1)')),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _kAccent.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: _kAccent.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, color: _kAccent, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.tr(
                            pl: 'Dla kołnierzy z wykładziną PTFE sprawdź w instrukcji producenta moment, termin i warunki ponownego dokręcania.',
                            en: 'For PTFE-lined flanges, check the manufacturer’s specified torque, retightening interval and assembly conditions.',
                          ),
                          style: const TextStyle(
                            fontSize: 11,
                            color: _kTextSec,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),
          Text(
            context.tr(
              pl: 'Wynik jest orientacyjny. Moment dla danego złącza sprawdź w dokumentacji montażowej.',
              en: 'This is an estimate. Check the specified torque for the joint in its assembly documentation.',
            ),
            style: const TextStyle(fontSize: 11, color: _kTextMut),
            textAlign: TextAlign.center,
          ),
        ],
      )),
    );
  }

  String _lubeName(String key, BuildContext context) {
    switch (key) {
      case 'dry':
        return context.tr(pl: 'Bez smaru', en: 'Dry');
      case 'oil':
        return context.tr(pl: 'Olej maszynowy', en: 'Machine oil');
      case 'cu_anti_seize':
        return context.tr(pl: 'Pasta miedziana', en: 'Cu anti-seize');
      case 'ni_anti_seize':
        return context.tr(pl: 'Pasta niklowa', en: 'Ni anti-seize');
      case 'moly_paste':
        return context.tr(pl: 'Pasta MoS₂', en: 'MoS₂ paste');
    }
    return key;
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Sub-widgets
// ════════════════════════════════════════════════════════════════════════════
class _SectionCard extends StatelessWidget {
  final String title;
  final Widget child;
  const _SectionCard({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: _kTextMut,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _DropdownRow<T> extends StatelessWidget {
  final String label;
  final T value;
  final List<T> items;
  final ValueChanged<T> onChanged;
  final String Function(T)? labelOf;
  final Map<T, String>? subtitles;

  const _DropdownRow({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    this.labelOf,
    this.subtitles,
  });

  @override
  Widget build(BuildContext context) {
    final subtitle = subtitles?[value];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: _kTextSec, fontSize: 13)),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: _kBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _kBorder),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              isExpanded: true,
              dropdownColor: _kCard,
              icon: const Icon(Icons.keyboard_arrow_down, color: _kTextMut),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: const Color(0xFF203039), fontSize: 14),
              items: items
                  .map((e) => DropdownMenuItem<T>(
                        value: e,
                        child: Text(labelOf?.call(e) ?? e.toString()),
                      ))
                  .toList(),
              onChanged: (v) {
                if (v != null) onChanged(v);
              },
            ),
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(fontSize: 11, color: _kTextMut, height: 1.4),
          ),
        ],
      ],
    );
  }
}

class _StepLine extends StatelessWidget {
  final String num;
  final String text;
  const _StepLine({required this.num, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _kAccent.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Text(
              num,
              style: TextStyle(
                fontSize: 11,
                color: _kAccent,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style:
                  const TextStyle(fontSize: 13, color: _kTextSec, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}
