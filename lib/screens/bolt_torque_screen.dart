// ignore_for_file: prefer_const_constructors

import 'dart:convert';

import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:share_plus/share_plus.dart';
import '../services/owned_prefs.dart';
import '../widgets/local_record_scope.dart';

import '../domain/bolting/bolt_torque.dart';

import '../i18n/app_language.dart';
import '../services/flange_catalog.dart';
import '../utils/clipboard_helper.dart';

// Bolt torque calculator for flanged joints — ASME PCC-1 approach.
//
// Formula used: T = K × F × d
//   T = torque [N·m]
//   K = nut factor (lube-dependent: ~0.20 dry, ~0.16 Cu anti-seize, ~0.13 Ni)
//   F = bolt preload [N]
//   d = nominal bolt diameter [m]
//
// Bolt preload F = σ_target × A_s
//   σ_target = preload fraction × yield strength (SMYS)
//   A_s     = tensile stress area per ASME B1.1 for inch UN threads:
//             A_s = 0.7854 × (d − 0.9743/n)²  [in²], n = threads per inch
//   Thread series per ASME B16.5 stud bolts: UNC up to 1", 8UN above 1".
//   Arithmetic lives in lib/domain/bolting/bolt_torque.dart (tested there).
//
class BoltTorqueScreen extends StatelessWidget {
  const BoltTorqueScreen({super.key, this.initialSize}) : _joint = null;

  /// Look up a joint without mixing in (or overwriting) an unrelated setup.
  const BoltTorqueScreen.fromJoint(
      {super.key, int? dn, int? cls, String? grade})
      : initialSize = null,
        _joint = (dn: dn, cls: cls, grade: grade);

  final String? initialSize;
  final ({int? dn, int? cls, String? grade})? _joint;

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: _joint == null && initialSize == null,
        builder: (_, session) => _TorqueForm(this, session),
      );
}

class _TorqueForm extends StatefulWidget {
  const _TorqueForm(this.request, this.session);
  final BoltTorqueScreen request;
  final LocalRecordSession session;
  @override
  State<_TorqueForm> createState() => _BoltTorqueScreenState();
}

class _BoltTorqueScreenState extends State<_TorqueForm> {
  bool _previewOnly = false;
  bool _readUnavailable = false;
  bool get _temporary =>
      _previewOnly ||
      widget.request._joint != null ||
      widget.request.initialSize != null;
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
  double _preloadFraction =
      0.50; // Initial example only. Target stress depends on the joint.

  /// Flange-driven preset. When set, the bolt size dropdown is filled from
  /// the catalog and the bolt count surfaces on the result card. Null = manual
  /// mode (the original behaviour — user picks bolt size directly).
  int? _flangeDn;
  int? _flangeClass;
  int? _flangeBoltCount;

  void _applyFlangePreset(int dn, int cls, {bool persist = true}) {
    final b = FlangeCatalog.lookup(dn, cls);
    if (b == null || flangeBoltSize(b.boltSize) == null) {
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
          content: Text(
            context.tr(
              pl: 'Brak DN$dn × Class $cls w katalogu aplikacji — wybierz śrubę ręcznie wg ASME B16.5.',
              en: 'DN$dn × Class $cls is not in the app catalogue — pick the bolt manually per ASME B16.5.',
            ),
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
    if (persist && !_temporary && !_loadFailed) _savePrefs();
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

  Map<String, Object?> get _setupSnapshot => Map.unmodifiable({
        'bolt_size': _boltSize,
        'grade': _grade,
        'lube': _lube,
        'preload_fraction': _preloadFraction,
        'flange_dn': _flangeDn,
        'flange_class': _flangeClass,
      });

  static const _setupFields = {
    'bolt_size',
    'grade',
    'lube',
    'preload_fraction',
    'flange_dn',
    'flange_class'
  };

  bool _decodeSetup(Object raw, {bool restore = false}) {
    if (raw is! String) return false;
    final Object? fields;
    try {
      fields = jsonDecode(raw);
    } on FormatException {
      return false;
    }
    if (fields is! Map<String, dynamic> ||
        fields.length != _setupFields.length ||
        !_setupFields.every(fields.containsKey)) {
      return false;
    }
    final size = fields['bolt_size'] is String
        ? torqueBoltSize(fields['bolt_size'] as String)
        : null;
    final grade = fields['grade'],
        lube = fields['lube'],
        frac = fields['preload_fraction'];
    if (size == null) return false;
    final grades = size is MetricTorqueBolt ? size.grades : kBoltGradeSmysMpa;
    if (grade is! String ||
        !grades.containsKey(grade) ||
        lube is! String ||
        !kBoltNutFactors.containsKey(lube) ||
        frac is! num ||
        !_validPreload(frac)) {
      return false;
    }
    final dn = fields['flange_dn'], cls = fields['flange_class'];
    final preset =
        dn is int && cls is int ? FlangeCatalog.lookup(dn, cls) : null;
    if ((dn != null || cls != null) &&
        (preset == null || preset.boltSize != size.label)) {
      return false;
    }
    if (!restore) return true;
    if (!mounted) return false;
    setState(() {
      _boltSize = size.label;
      _grade = grade;
      _lube = lube;
      _preloadFraction = (frac * 100).round() / 100;
      _flangeDn = preset == null ? null : dn as int;
      _flangeClass = preset == null ? null : cls as int;
      _flangeBoltCount = preset?.boltCount;
    });
    _recalculate(persist: false);
    return true;
  }

  bool _saveFailed = false;
  bool _loadFailed = false;
  bool _sharing = false;
  bool _hasEdited = false;
  bool _reading = false;
  bool _needsConfirmation = false;
  bool _matchedFlange = false;
  bool _matchedGrade = false;

  Future<void> _loadPrefs() async {
    bool invalid = false;
    bool unavailable = false;
    try {
      final pending = _pendingSave;
      if (pending != null) await pending;
      if (!mounted || _hasEdited) return;
      final prefs = await OwnedPrefs.instance(widget.session.captureOwner);
      await prefs.reload();
      prefs.owner.requireCurrent();
      if (!mounted || _hasEdited) return;
      final stored = prefs.get(_setupKey);
      if (stored != null) {
        if (_decodeSetup(stored, restore: true)) return;
        // A legacy size may help recovery but cannot authorize a report.
        invalid = true;
      }
      final bolt = prefs.get(_kPrefBoltSize);
      final grade = prefs.get(_kPrefGrade);
      final lube = prefs.get(_kPrefLube);
      final frac = prefs.get(_kPrefPreload);
      final dn = prefs.get(_kPrefFlangeDn);
      final cls = prefs.get(_kPrefFlangeClass);
      final preset =
          dn is int && cls is int ? FlangeCatalog.lookup(dn, cls) : null;
      if ((dn != null || cls != null) && preset == null) invalid = true;
      if (preset != null && bolt != null && bolt != preset.boltSize) {
        invalid = true;
      }
      final legacyInch =
          kBoltGradeSmysMpa.containsKey(grade) || lube != null || frac != null;
      final size = preset?.boltSize ?? bolt ?? (legacyInch ? '5/8' : 'M16');
      if (size is! String || torqueBoltSize(size) == null) {
        invalid = true;
        return;
      }
      _selectSize(size);
      if (grade is String && _grades.containsKey(grade)) {
        _grade = grade;
      } else if (grade != null) {
        invalid = true;
      }
      if (lube is String && kBoltNutFactors.containsKey(lube)) {
        _lube = lube;
      } else if (lube != null) {
        invalid = true;
      }
      if (frac is num && _validPreload(frac)) {
        _preloadFraction = (frac * 100).round() / 100;
      } else if (frac != null) {
        invalid = true;
      }
      if (preset != null) {
        _flangeDn = dn as int;
        _flangeClass = cls as int;
        _flangeBoltCount = preset.boltCount;
      }
      _recalculate(persist: false);
    } catch (e) {
      unavailable = true;
      debugPrint('bolt torque read: $e');
    } finally {
      if (mounted) {
        setState(() {
          _reading = false;
          _loadFailed = invalid && !_hasEdited;
          _readUnavailable = unavailable && !_hasEdited;
        });
      }
    }
  }

  // A restored value must be one of the ten selectable slider steps.
  bool _validPreload(num v) =>
      v.isFinite &&
      v >= 0.30 &&
      v <= 0.75 &&
      (v * 20 - (v * 20).round()).abs() < 1e-8;

  // The preferences plugin updates its cache even when a write is rejected.
  static Future<void> _writeChecked(
      OwnedPrefs prefs, String key, String value) async {
    final ok = await prefs.setString(key, value);
    await prefs.reload();
    prefs.owner.requireCurrent();
    if (!ok || prefs.get(key) != value) {
      throw StateError('setup write rejected');
    }
  }

  static Future<void> _preserve(OwnedPrefs prefs, Object raw) async {
    final text = raw is String ? raw : jsonEncode(raw);
    for (final key in const [
      '${_setupKey}_corrupt',
      '${_setupKey}_corrupt_2'
    ]) {
      final saved = prefs.get(key);
      if (saved == text) return;
      if (saved != null) continue;
      await _writeChecked(prefs, key, text);
      return;
    }
    throw StateError('No free setup backup slot');
  }

  void _savePrefs() {
    _hasEdited = true;
    final snapshot = jsonEncode(_setupSnapshot);
    final session = widget.session;
    Future<void> write() async {
      final prefs = await OwnedPrefs.instance(session.captureOwner);
      await prefs.reload();
      session.requireCurrent();
      final raw = prefs.get(_setupKey);
      if (raw != null && !_decodeSetup(raw)) {
        await _preserve(prefs, raw);
      }
      await _writeChecked(prefs, _setupKey, snapshot);
    }

    final previous = _pendingSave;
    final next =
        (previous == null ? write() : previous.then((_) => write())).then((_) {
      if (mounted &&
          snapshot == jsonEncode(_setupSnapshot) &&
          (_saveFailed || _loadFailed)) {
        setState(() {
          _saveFailed = false;
          _loadFailed = false;
        });
      }
    }).catchError((Object error) {
      if (mounted && snapshot == jsonEncode(_setupSnapshot)) {
        setState(() => _saveFailed = true);
      }
      debugPrint('bolt torque write: $error');
    });
    _pendingSave = next;
    next.whenComplete(() {
      if (identical(_pendingSave, next)) _pendingSave = null;
    });
  }

  @override
  void initState() {
    super.initState();
    final joint = widget.request._joint;
    if (joint != null) {
      final dn = joint.dn, cls = joint.cls;
      if (dn != null && cls != null && FlangeCatalog.lookup(dn, cls) != null) {
        _applyFlangePreset(dn, cls, persist: false);
        _matchedFlange = true;
        if (_grades.containsKey(joint.grade)) {
          _grade = joint.grade!;
          _matchedGrade = true;
        }
      }
      _needsConfirmation = true;
      _recalculate(persist: false);
      return;
    }
    final requested = widget.request.initialSize;
    if (requested != null) {
      // Never substitute a previous job for an unsupported search result.
      if (torqueBoltSize(requested) != null) {
        _selectSize(requested);
      } else {
        _needsConfirmation = true;
      }
      _recalculate(persist: false);
      return;
    }
    _recalculate(persist: false);
    _reading = true;
    _loadPrefs();
  }

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  String _number(num value, int digits) {
    final raw = value.toStringAsFixed(digits);
    return _tr(raw.replaceAll('.', ','), raw);
  }

  String get _gradeLabel =>
      _grade == 'B8M' ? _tr('B8M kl. 1', 'B8M Class 1') : _grade;
  int get _percent => (_preloadFraction * 100).round();
  String get _factor => _number(kBoltNutFactors[_lube]!, 2);
  String get _stress => _number(_grades[_grade]! * _preloadFraction, 1);
  String get _torque =>
      '${_torqueNm!.toStringAsFixed(0)} N·m (${_torqueFtLb!.toStringAsFixed(0)} ft·lb)';
  String get _caution => _tr(
      'Wynik orientacyjny dla jednej śruby. Potwierdź moment, smar i kolejność w procedurze złącza.',
      'Estimate per bolt. Confirm torque, lubrication and sequence in the joint procedure.');
  String _thread(String designation) =>
      _tr(designation.replaceAll('.', ','), designation);

  String get _description {
    final thread = _thread(_threadDesignation!);
    return _tr('Śruba $thread · $_gradeLabel', 'Bolt $thread · $_gradeLabel');
  }

  String _report() => [
        if (_flangeDn != null)
          'ASME B16.5 · DN$_flangeDn · Class $_flangeClass · $_flangeBoltCount ${_tr('śrub', 'bolts')}',
        _description,
        '${_lubeName(_lube, context)} · K=$_factor',
        '$_percent% SMYS (${_grades[_grade]} MPa) · $_stress MPa',
        '${_tr("Pole przekroju", "Stress area")} ${_number(_stressAreaMm2!, 2)} mm² · ${_number(_preloadKN!, 1)} kN',
        _tr('Moment obliczeniowy $_torque', 'Calculated torque $_torque'),
        _caution,
        _tr('Przykład dla kołnierza wg ASME PCC-1 (2019), tab. 1',
            'Flange example per ASME PCC-1 (2019), Table 1'),
        pcc1ShareLines(_torqueNm!, english: context.language == AppLanguage.en),
      ].join('\n');

  Future<void> _share(BuildContext button) async {
    if (_sharing) return;
    final box = button.findRenderObject() as RenderBox?;
    final report = _report();
    setState(() => _sharing = true);
    try {
      await Share.share(report,
          subject: _tr('Moment dokręcania', 'Bolt torque'),
          sharePositionOrigin: box != null && box.hasSize
              ? box.localToGlobal(Offset.zero) & box.size
              : null);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Nie udało się udostępnić zestawienia.',
            'Could not share summary.')),
        action: SnackBarAction(
            label: _tr('Kopiuj', 'Copy'),
            onPressed: () => copyToClipboard(context, report)),
      ));
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Widget _mode(String id, String label, bool selected, VoidCallback press) {
    final colors = Theme.of(context).colorScheme;
    return ChoiceChip(
      key: ValueKey('torque-mode-$id'),
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      selectedColor: colors.primary,
      labelStyle: TextStyle(
          color: selected ? colors.onPrimary : colors.onSurface,
          fontWeight: FontWeight.w700),
      onSelected: (_) {
        if (!selected) press();
      },
    );
  }

  void _manual(bool metric) {
    if (metric != _metric) _selectSize(metric ? 'M16' : '5/8');
    _flangeDn = _flangeClass = _flangeBoltCount = null;
    _recalculate();
  }

  void _setPercent(int value) {
    if (value == _percent || value < 30 || value > 75) return;
    _preloadFraction = value / 100;
    _recalculate();
  }

  Widget _step(int delta) {
    final next = _percent + delta;
    return IconButton(
      key: ValueKey(delta > 0 ? 'torque-plus' : 'torque-minus'),
      tooltip: delta > 0
          ? _tr('Zwiększ o 5 punktów procentowych',
              'Increase by 5 percentage points')
          : _tr('Zmniejsz o 5 punktów procentowych',
              'Decrease by 5 percentage points'),
      onPressed: next >= 30 && next <= 75 ? () => _setPercent(next) : null,
      icon: Icon(
          delta > 0 ? Icons.add_circle_outline : Icons.remove_circle_outline),
    );
  }

  Widget _section(String label, List<Widget> children) {
    return Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(label,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w700,
                    fontSize: 15)),
            const SizedBox(height: 10),
            ...children,
          ]),
        ));
  }

  Widget _readRecovery() => SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: _section(
            _tr('Nie udało się odczytać ustawień', 'Could not read settings'), [
          Text(_tr('Ponów odczyt albo sprawdź śrubę bez zapisywania zmian.',
              'Retry loading or check a bolt without saving changes.')),
          const SizedBox(height: 14),
          FilledButton.icon(
            key: const ValueKey('torque-reload'),
            onPressed: _reading
                ? null
                : () {
                    setState(() => _reading = true);
                    _loadPrefs();
                  },
            icon: const Icon(Icons.refresh),
            label: Text(_tr('Ponów odczyt', 'Retry loading')),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('torque-preview'),
            onPressed: _reading
                ? null
                : () => setState(() {
                      _readUnavailable = false;
                      _previewOnly = true;
                      _needsConfirmation = true;
                    }),
            child: Text(_tr('Oblicz bez zapisu', 'Use preview')),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final flange = _flangeDn != null;
    final compact = _useCompactLabel(context);
    final bar = workshopAppBar(context,
        title: Text(_tr('Moment dokręcania', 'Bolt torque')));
    if (_readUnavailable) {
      return Scaffold(
          appBar: bar,
          body: WorkspaceBody(maxWidth: 800, child: _readRecovery()));
    }
    return Scaffold(
      appBar: bar,
      body: WorkspaceBody(
          maxWidth: 800,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
                12, 10, 12, 24 + MediaQuery.viewPaddingOf(context).bottom),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_needsConfirmation)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        !_matchedFlange
                            ? _tr(
                                'Dobór ręczny. Wybierz rozmiar i gatunek śruby z dokumentacji. Sprawdź smar i naprężenie.',
                                'Manual setup. Select size and grade from the joint specification. Check lubricant and stress.')
                            : !_matchedGrade
                                ? _tr(
                                    'Przeniesiono DN i klasę. Sprawdź gatunek śruby, smar i naprężenie.',
                                    'DN and class imported. Verify bolt grade, lubricant and stress.')
                                : _tr(
                                    'Przeniesiono DN, klasę i gatunek. Sprawdź smar i naprężenie.',
                                    'DN, class and grade imported. Verify lubricant and stress.'),
                        style: TextStyle(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600),
                      ),
                    ),
                  if (_temporary && !_needsConfirmation)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                          _tr('Podgląd. Zmiany nie zastąpią zapisanych ustawień.',
                              'Preview. Changes won’t replace your saved settings.'),
                          style: TextStyle(color: colors.onSurfaceVariant)),
                    ),
                  if (_loadFailed || _saveFailed)
                    Material(
                      color: colors.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(children: [
                            Text(
                                _loadFailed
                                    ? _tr(
                                        'Nie udało się odtworzyć ustawień. Sprawdź śrubę i warunki montażu przed obliczeniem.',
                                        'Could not restore settings. Check the bolt and assembly conditions before calculating.')
                                    : _tr(
                                        'Nie zapisano ustawień. Wynik dotyczy bieżącego wyboru.',
                                        'Settings were not saved. Result reflects the current selection.'),
                                style:
                                    TextStyle(color: colors.onErrorContainer)),
                            if (!_loadFailed)
                              TextButton(
                                  key: const ValueKey('torque-retry'),
                                  onPressed: _savePrefs,
                                  style: TextButton.styleFrom(
                                      foregroundColor: colors.onErrorContainer),
                                  child:
                                      Text(_tr('Spróbuj ponownie', 'Retry'))),
                          ])),
                    ),
                  if (_loadFailed || _saveFailed) const SizedBox(height: 12),
                  _section(_tr('Dobór śruby', 'Bolt selection'), [
                    Wrap(spacing: 6, children: [
                      _mode('metric', _tr('Metryczna', 'Metric'), _metric,
                          () => _manual(true)),
                      _mode('inch', _tr('Calowa', 'Inch'), !_metric && !flange,
                          () => _manual(false)),
                      _mode('flange', _tr('Kołnierz', 'Flange'), flange,
                          () => _applyFlangePreset(50, 150)),
                    ]),
                    const SizedBox(height: 10),
                    if (flange) ...[
                      Text(_tr('Kołnierz ASME B16.5', 'ASME B16.5 flange'),
                          style: TextStyle(color: colors.onSurfaceVariant)),
                      const SizedBox(height: 8),
                      _pair(
                        _DropdownRow<int>(
                            id: 'dn',
                            label: 'DN',
                            value: _flangeDn!,
                            items: FlangeCatalog.dns,
                            labelOf: FlangeCatalog.dnLabel,
                            onChanged: (v) =>
                                _applyFlangePreset(v, _flangeClass!)),
                        _DropdownRow<int>(
                            id: 'class',
                            label: _tr('Klasa', 'Class'),
                            value: _flangeClass!,
                            items: FlangeCatalog.classes,
                            labelOf: (c) => '#$c',
                            onChanged: (v) =>
                                _applyFlangePreset(_flangeDn!, v)),
                      ),
                      const SizedBox(height: 10),
                      Container(
                          decoration: BoxDecoration(
                              color: colors.primaryContainer,
                              borderRadius: BorderRadius.circular(10)),
                          padding: const EdgeInsets.all(12),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                    _tr('$_flangeBoltCount × $_boltSize" śrub',
                                        '$_flangeBoltCount × $_boltSize" bolts'),
                                    style: TextStyle(
                                        color: colors.onPrimaryContainer,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 16)),
                                Text(_threadDesignation ?? '',
                                    style: TextStyle(
                                        color: colors.onPrimaryContainer)),
                              ])),
                      const SizedBox(height: 12),
                      _gradePicker(),
                    ] else
                      _pair(
                        _DropdownRow<String>(
                            id: 'size',
                            label: _tr('Rozmiar śruby', 'Bolt size'),
                            value: _boltSize,
                            items: [
                              for (final s in (_metric
                                  ? kMetricTorqueBolts
                                  : kFlangeBoltSizes))
                                s.label
                            ],
                            labelOf: (v) =>
                                _thread(torqueBoltSize(v)!.threadDesignation),
                            onChanged: (v) {
                              _selectSize(v);
                              _recalculate();
                            }),
                        _gradePicker(),
                      ),
                    const SizedBox(height: 6),
                    Text(
                        "${_tr('Min. granica plastyczności', 'Min. yield strength')}  ·  ${_grades[_grade]} MPa",
                        style: TextStyle(
                            color: colors.onSurfaceVariant, fontSize: 13)),
                  ]),
                  _section(_tr('Warunki montażu', 'Assembly conditions'), [
                    _DropdownRow<String>(
                        id: 'lube',
                        label: compact
                            ? _tr('Smar · K=$_factor', 'Lubricant · K=$_factor')
                            : _tr('Smar', 'Lubricant'),
                        compactLabel: (v) => _lubeName(v, context),
                        value: _lube,
                        items: kBoltNutFactors.keys.toList(),
                        labelOf: (v) =>
                            '${_lubeName(v, context)}  •  K=${_number(kBoltNutFactors[v]!, 2)}',
                        onChanged: (v) {
                          _lube = v;
                          _recalculate();
                        }),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(
                          child: Text(_tr('Naprężenie śruby', 'Bolt stress'),
                              style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                  fontSize: 14))),
                      Text('$_percent %',
                          style: TextStyle(
                              color: colors.primary,
                              fontSize: 17,
                              fontWeight: FontWeight.w800)),
                    ]),
                    Row(children: [
                      _step(-5),
                      Expanded(
                          child: Slider(
                        value: _preloadFraction,
                        min: 0.30,
                        max: 0.75,
                        divisions: 9,
                        semanticFormatterCallback: (v) =>
                            '${(v * 100).round()} % SMYS',
                        onChanged: (v) => _setPercent((v * 100).round()),
                      )),
                      _step(5),
                    ]),
                    Text(
                        _tr('$_stress MPa. Udział granicy plastyczności i K są założeniami. Sprawdź ograniczenia uszczelki, kołnierza i śrub.',
                            '$_stress MPa. Yield fraction and K are assumptions. Check the gasket, flange and bolt limits.'),
                        style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 13,
                            height: 1.35)),
                  ]),
                  if (_needsConfirmation)
                    FilledButton.icon(
                      key: const ValueKey('torque-confirm-joint'),
                      icon: const Icon(Icons.calculate_outlined),
                      onPressed: () =>
                          setState(() => _needsConfirmation = false),
                      label: Text(_tr(
                          'Potwierdzam i obliczam', 'Confirm and calculate')),
                    )
                  else if (_reading && !_hasEdited)
                    Text(_tr('Odczyt ustawień…', 'Loading settings…'))
                  else if (_loadFailed) ...[
                    Text(_tr(
                        'Sprawdź dane. Potwierdzenie zapisze widoczne ustawienia.',
                        'Check your inputs. Confirming saves the settings shown.')),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      key: const ValueKey('torque-retry'),
                      icon: const Icon(Icons.calculate_outlined),
                      onPressed: () {
                        setState(() {
                          _loadFailed = false;
                          _saveFailed = false;
                        });
                        _savePrefs();
                      },
                      label: Text(_tr(
                          'Potwierdzam i obliczam', 'Confirm and calculate')),
                    ),
                  ] else if (_torqueNm != null)
                    _result()
                  else
                    Text(_tr('Sprawdź rozmiar i klasę śruby.',
                        'Check bolt size and grade.')),
                ]),
          )),
    );
  }

  Widget _pair(Widget a, Widget b) => LayoutBuilder(builder: (context, size) {
        if (size.maxWidth < MediaQuery.textScalerOf(context).scale(334)) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [a, const SizedBox(height: 10), b]);
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: a),
          const SizedBox(width: 10),
          Expanded(child: b),
        ]);
      });

  Widget _gradePicker() => _DropdownRow<String>(
        id: 'grade',
        label: _metric
            ? _tr('Klasa ISO 898-1', 'Class ISO 898-1')
            : _tr('Gatunek A193', 'Grade A193'),
        value: _grade,
        items: _grades.keys.toList(),
        labelOf: (v) => v == 'B8M' ? _tr('B8M kl. 1', 'B8M Class 1') : v,
        onChanged: (v) {
          _grade = v;
          _recalculate();
        },
      );
  Widget _result() {
    final colors = Theme.of(context).colorScheme;
    final muted =
        TextStyle(color: colors.onSurfaceVariant, fontSize: 13, height: 1.35);
    final rounds = pcc1LegacyRounds(_torqueNm!);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Card(
          key: const ValueKey('torque-result'),
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_flangeDn != null)
                    Text('ASME B16.5 · DN$_flangeDn · Class\u00a0$_flangeClass',
                        style: muted),
                  Text(_description,
                      style: TextStyle(
                          color: colors.onSurface,
                          fontWeight: FontWeight.w700,
                          fontSize: 16)),
                  const SizedBox(height: 8),
                  Wrap(
                      spacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(_torqueNm!.toStringAsFixed(0),
                            style: TextStyle(
                                fontSize: 36,
                                fontWeight: FontWeight.w900,
                                color: colors.primary,
                                height: 1.15)),
                        Text('N·m',
                            style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: colors.primary)),
                        Text('${_torqueFtLb!.toStringAsFixed(0)} ft·lb',
                            style: muted),
                      ]),
                  const SizedBox(height: 8),
                  Text(
                      '${_lubeName(_lube, context)} · K=$_factor · $_percent%\u00a0SMYS',
                      style: muted),
                  Text(
                      _tr('Siła napięcia wstępnego: ${_number(_preloadKN!, 1)} kN',
                          'Preload: ${_number(_preloadKN!, 1)} kN'),
                      style: muted),
                  Text(
                      '${_tr("Pole przekroju", "Stress area")} ${_number(_stressAreaMm2!, 2)} mm² · ${_metric ? "ISO 898-1" : "ASME B1.1"}',
                      style: muted),
                  if (_flangeBoltCount != null)
                    Text(
                        _tr('$_flangeBoltCount śrub × ${_torqueNm!.toStringAsFixed(0)} N·m, rundy wg ASME PCC-1',
                            '$_flangeBoltCount bolts × ${_torqueNm!.toStringAsFixed(0)} N·m, rounds per ASME PCC-1'),
                        style: muted),
                  const SizedBox(height: 12),
                  DecoratedBox(
                      decoration: BoxDecoration(
                          color: colors.primaryContainer,
                          borderRadius: BorderRadius.circular(10)),
                      child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Text(_caution,
                              style: TextStyle(
                                  color: colors.onPrimaryContainer,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                  height: 1.35)))),
                  const SizedBox(height: 10),
                  _pair(
                    FilledButton.icon(
                        key: const ValueKey('torque-copy'),
                        onPressed: () => copyToClipboard(context, _report()),
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: Text(_tr('Kopiuj raport', 'Copy report'))),
                    Builder(
                        builder: (button) => OutlinedButton.icon(
                            key: const ValueKey('torque-share'),
                            onPressed: _sharing ? null : () => _share(button),
                            icon: const Icon(Icons.ios_share, size: 18),
                            label: Text(_tr('Udostępnij', 'Share')))),
                  ),
                  TextButton(
                      key: const ValueKey('torque-value'),
                      onPressed: () => copyToClipboard(context, _torque,
                          label: _tr('Moment', 'Torque')),
                      child:
                          Text(_tr('Kopiuj sam moment', 'Copy torque only'))),
                ],
              ))),
      _section(_tr('Przykład dla kołnierza', 'Flange example'), [
        Text(
            _tr('ASME PCC-1 (2019), tab. 1 · schemat klasyczny',
                'ASME PCC-1 (2019), Table 1 · legacy pattern'),
            style: muted),
        const SizedBox(height: 8),
        Text(
            _tr('Sprawdź stan gwintów i powierzchni oporowych. W obliczeniu przyjęto: ${_lubeName(_lube, context)}.',
                'Check threads and bearing surfaces. This calculation uses: ${_lubeName(_lube, context)}.'),
            style: muted),
        const SizedBox(height: 8),
        Text(
            _tr('Po wstępnym dokręceniu ręcznym sprawdzaj szczelinę. Rundy 1–3 na krzyż.',
                'After hand tightening, check the gap. Use the cross pattern for rounds 1–3.'),
            style: muted),
        for (final r in rounds) ...[
          const Divider(height: 18),
          Text(
              '${_tr("Runda", "Round")} ${r.round}: ${r.label} · ${r.formatNm()} N·m (${r.formatFtLb()} ft·lb)',
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                  fontSize: 14)),
        ],
        const Divider(height: 18),
        Text(
            _tr('Runda 4 · 100% okrężnie, aż nakrętki przestaną się obracać.',
                'Round 4 · 100% in a circle until there is no further nut rotation.'),
            style: muted),
        const SizedBox(height: 8),
        Text(
            _tr('Runda 5 · jeśli czas pozwala, po min. 4 h powtórz rundę 4.',
                'Round 5 · time permitting, after a minimum of 4 h repeat round 4.'),
            style: muted),
        const SizedBox(height: 8),
        Text(
            _tr('Dla wykładziny PTFE sprawdź moment i warunki ponownego dokręcania u producenta.',
                'For PTFE-lined flanges check the torque and retightening conditions with the manufacturer.'),
            style: muted),
      ]),
    ]);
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
        return context.tr(pl: 'Pasta MoS2', en: 'MoS2 paste');
    }
    return key;
  }
}

bool _useCompactLabel(BuildContext context) =>
    MediaQuery.sizeOf(context).width <
    MediaQuery.textScalerOf(context).scale(325);

class _DropdownRow<T> extends StatelessWidget {
  const _DropdownRow(
      {required this.id,
      required this.label,
      required this.value,
      required this.items,
      required this.labelOf,
      this.compactLabel,
      required this.onChanged});
  final String id;
  final String label;
  final T value;
  final List<T> items;
  final ValueChanged<T> onChanged;
  final String Function(T) labelOf;
  final String Function(T)? compactLabel;
  @override
  Widget build(BuildContext context) => DropdownButtonFormField<T>(
        key: ValueKey('torque-$id-$value'),
        initialValue: value,
        isExpanded: true,
        itemHeight: null,
        selectedItemBuilder: compactLabel != null && _useCompactLabel(context)
            ? (_) => [
                  for (final v in items)
                    Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(compactLabel!(v))))
                ]
            : null,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final e in items)
            DropdownMenuItem<T>(value: e, child: Text(labelOf(e)))
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );
}
