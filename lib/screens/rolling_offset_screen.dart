import 'dart:math' as math;

import '../theme/app_theme.dart' show kWorkshopFontFamily;
import '../widgets/workshop_app_bar.dart';

import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';

import '../data/elbow_takeouts.dart';
import '../domain/fitter/rolling_offset.dart';
import '../i18n/app_language.dart';
import '../services/takeout_catalog.dart';
import '../utils/clipboard_helper.dart';
import '../widgets/help_button.dart';
import '../widgets/calculation_guide.dart';
import '../widgets/number_field.dart';
import '../widgets/field_caption.dart';
import '../widgets/fitter_measurement_diagram.dart';

// The geometry lives in lib/domain/fitter/rolling_offset.dart. These two
// helpers used to be defined here; re-exported so existing imports of this
// screen keep working.
export '../domain/fitter/rolling_offset.dart'
    show rollFromVerticalDeg, rollingCutLengthMm;

class RollingOffsetScreen extends StatefulWidget {
  const RollingOffsetScreen({super.key});

  @override
  State<RollingOffsetScreen> createState() => _RollingOffsetScreenState();
}

class _RollingOffsetScreenState extends State<RollingOffsetScreen> {
  final _riseController = TextEditingController();
  final _spreadController = TextEditingController();

  final _trueOffsetController = TextEditingController();
  final _travelController = TextEditingController();
  final _runController = TextEditingController();
  final _multiplierController = TextEditingController();
  final _rollVController = TextEditingController();
  final _rollHController = TextEditingController();

  // Optional cut length: B16.9 LR elbow size + weld gap.
  // Null = geometry only. Catalogue diameters are strictly positive.
  static const _measured = 0;
  int? _dn;
  final _first = TextEditingController();
  final _second = TextEditingController();
  final _resultsKey = GlobalKey();
  final _elbowSelector = GlobalKey();
  ({
    double first,
    double second,
    double gap,
    double length,
    ElbowTakeoutResult? source
  })? _cut;
  bool get _hasCut => _cutController.text.isNotEmpty;

  @override
  void initState() {
    super.initState();
    for (final input in [
      _first,
      _second,
      _gapController,
      _riseController,
      _spreadController,
      _customAngleController
    ]) {
      var last = input.text;
      input.addListener(() {
        if (input.text == last) return;
        last = input.text;
        setState(_clearComputed);
      });
    }
  }

  final _gapController = TextEditingController();
  final _takeoutController = TextEditingController();
  final _cutController = TextEditingController();

  String _selectedAngle = '45';
  final _customAngleController = TextEditingController();

  // P1-12: yellow banner when multiplier > 10 (extreme shallow angle → tiny
  // sin(θ) blows the Travel/Multiplier up; fitter should double-check kąt).
  bool _showMultiplierWarning = false;
  (double, double, double)? _lastCalculation;

  void _clearComputed() {
    _trueOffsetController.clear();
    _multiplierController.clear();
    _travelController.clear();
    _runController.clear();
    _rollVController.clear();
    _rollHController.clear();
    _takeoutController.clear();
    _cutController.clear();
    _cut = null;
    _showMultiplierWarning = false;
    _lastCalculation = null;
  }

  Widget _guide() {
    final (rise, spread, angle) = _lastCalculation ?? (300.0, 400.0, 45.0);
    final offset =
        _lastCalculation == null ? '500.0' : _trueOffsetController.text;
    final travel = _lastCalculation == null ? '707.1' : _travelController.text;
    return CalculationGuide(
      hasResult: _lastCalculation != null,
      inputs: context.tr(
          pl: 'Rise to przesunięcie pionowe osi rur. Spread to przesunięcie boczne osi, mierzone prostopadle do Rise. Wpisz oba wymiary w mm. Przy przesunięciu w jednej płaszczyźnie wpisz 0 dla drugiej.',
          en: 'Rise is the vertical offset of the pipe centrelines. Spread is the lateral offset, measured perpendicular to Rise. Enter both in mm. For an offset in one plane enter 0 for the other.'),
      steps: [
        context.tr(
            pl: 'Rzeczywiste odsunięcie osi:\n√(${guideNumber(rise)}² + ${guideNumber(spread)}²) = $offset mm',
            en: 'True offset of the centrelines:\n√(${guideNumber(rise)}² + ${guideNumber(spread)}²) = $offset mm'),
        context.tr(
            pl: 'Odległość między punktami przecięcia osi kolan:\n$offset / sin(${guideNumber(angle)}°) = $travel mm',
            en: 'Distance between the elbow centreline intersection points:\n$offset / sin(${guideNumber(angle)}°) = $travel mm'),
        if (rise == 0)
          context.tr(
              pl: 'Osie są na tej samej wysokości. Obrót od pionu wynosi 90°, od poziomu 0°.',
              en: 'Both axes are at the same height. Roll is 90° from vertical and 0° from horizontal.')
        else if (spread == 0)
          context.tr(
              pl: 'Osie są jedna nad drugą. Obrót od pionu wynosi 0°, od poziomu 90°.',
              en: 'One axis is directly above the other. Roll is 0° from vertical and 90° from horizontal.')
        else
          context.tr(
              pl: 'Obrót od pionu = atan(Spread / Rise). Obrót od poziomu = 90° − obrót od pionu.',
              en: 'Roll from vertical = atan(Spread / Rise). Roll from horizontal = 90° − roll from vertical.'),
        if (_cut case final cut?) ...[
          context.tr(
              pl: 'Od rozstawu osi odejmij zabudowy obu kolan i dwie szczeliny.',
              en: 'Deduct both elbow take-outs and both weld gaps from Travel.'),
          'Travel − T1 − T2 − 2 × g\n'
              '${_local(travel)} − ${_local(cut.first.toStringAsFixed(2))} − ${_local(cut.second.toStringAsFixed(2))} − 2 × ${_num(cut.gap)} '
              '${_hasCut ? '≈ ${_local(_cutController.text)} mm' : context.tr(pl: '(brak wstawki)', en: '(no insert)')}',
        ],
      ],
      caution: context.tr(
          pl: 'Travel nie jest długością cięcia ani długością kolana. Przed cięciem uwzględnij zabudowy obu kształtek, sposób wymiarowania i szczeliny z dokumentacji projektu. Obliczenia używają pełnej precyzji. Widoczne liczby są zaokrąglone.',
          en: 'Travel is not a cut length or an elbow length. Before cutting, account for both fitting take-outs, dimension references and gaps from the project documentation. Calculations use full precision. Displayed numbers are rounded.'),
    );
  }

  double _parse(String v) => parseDecimal(v) ?? double.nan;

  // P1-04: Wyczyść — reset all controllers + selected angle back to 45°
  // default. Multi-job shift = 3-4 calcs back-to-back; manual field clearing
  // in gloves is painful and inconsistent.
  void _resetAll() {
    setState(() {
      _riseController.clear();
      _spreadController.clear();
      _customAngleController.clear();
      _clearComputed();
      _gapController.clear();
      _first.clear();
      _second.clear();
      _dn = null;
      _selectedAngle = '45';
    });
  }

  // Rolling offset formulas (computed by rollingOffset() in the domain):
  //   True Offset = √(Rise² + Spread²)
  //   Travel      = True Offset / sin(θ)   [θ = elbow angle]
  //   Run         = True Offset / tan(θ)   = √(Travel² − True Offset²)
  //   Multiplier  = 1 / sin(θ)
  //
  // Verification (Rise=300, Spread=400, θ=45°):
  //   True Offset = √(90000+160000) = √250000 = 500mm
  //   Multiplier  = 1/sin(45°) = √2 ≈ 1.4142
  //   Travel      = 500 × 1.4142 = 707.1mm
  //   Run         = 500/tan(45°) = 500mm
  void _calculate() {
    // Invalidate all outputs together, including on early validation returns.
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context).clearSnackBars();
    setState(_clearComputed);

    final rise = _parse(_riseController.text);
    final spread = _parse(_spreadController.text);
    final angleDeg = _selectedAngle == 'custom'
        ? _parse(_customAngleController.text)
        : _parse(_selectedAngle);

    if (!rise.isFinite ||
        !spread.isFinite ||
        rise < 0 ||
        spread < 0 ||
        (rise == 0 && spread == 0)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Row(
          children: [
            const Icon(Icons.warning_amber_rounded,
                color: Colors.orangeAccent, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(context.tr(
                  pl: 'Podaj oba przesunięcia w mm. Jedno może wynosić 0.',
                  en: 'Enter both offsets in mm. One can be zero.')),
            ),
          ],
        ),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
          label: context.tr(pl: 'OK', en: 'OK'),
          onPressed: () {},
        ),
      ));
      return;
    }
    // P1-12: Reject angle ≤ 5° or ≥ 89°; allow exactly 90° as edge case
    // (Run = 0, Multiplier = 1). Below 5° sin(θ) collapses → multiplier
    // explodes; above 89° (except 90°) tan(θ) blows up.
    if (!rollingOffsetAngleValid(angleDeg)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Kąt musi być > 5° i < 89° (lub dokładnie 90°)',
          en: 'Angle must be > 5° and < 89° (or exactly 90°)',
        )),
      ));
      return;
    }

    // Inputs passed both checks above, so null here means a result that
    // is not finite.
    final result =
        rollingOffset(riseMm: rise, spreadMm: spread, angleDeg: angleDeg);
    if (result == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Wynik poza zakresem. Sprawdź wartości i jednostki.',
          en: 'Result out of range. Check the values and units.',
        )),
      ));
      return;
    }

    // Validate the full job before any value can be copied.
    final dn = _dn;
    if (dn != null) {
      final gap = _gapController.text.trim().isEmpty
          ? 0.0
          : _parse(_gapController.text);
      if (!gap.isFinite || gap < 0 || !(2 * gap).isFinite) {
        _warn(context.tr(
            pl: 'Podaj poprawną szczelinę spoiny od 0 mm.',
            en: 'Enter a valid root gap of at least 0 mm.'));
        return;
      }
      final catalog = dn == _measured
          ? null
          : rollingOffsetCut(
              travelMm: result.travelMm,
              angleDeg: angleDeg,
              dn: dn,
              gapMm: gap);
      if (dn != _measured && catalog == null) {
        _warn(context.tr(
            pl: 'Brak zabudowy dla tego DN i kąta.',
            en: 'No take-out available for this DN and angle.'));
        return;
      }
      final first = catalog?.takeout.mm ?? _parse(_first.text);
      final second = catalog?.takeout.mm ?? _parse(_second.text);
      final length = catalog?.cutMm ??
          rollingCutLengthMm(
              travelMm: result.travelMm,
              takeoutMm: first,
              secondTakeoutMm: second,
              gapMm: gap);
      if (first <= 0 || second <= 0 || !length.isFinite) {
        _warn(context.tr(
            pl: 'Podaj dodatnie zabudowy obu kolan w mm.',
            en: 'Enter positive take-outs for both elbows in mm.'));
        return;
      }
      _cut = (
        first: first,
        second: second,
        gap: gap,
        length: length,
        source: catalog?.takeout
      );
      if (catalog != null) _takeoutController.text = first.toStringAsFixed(1);
      if (length >= 0.05) _cutController.text = length.toStringAsFixed(1);
    }
    _trueOffsetController.text = result.trueOffsetMm.toStringAsFixed(1);
    _multiplierController.text = result.multiplier.toStringAsFixed(4);
    _travelController.text = result.travelMm.toStringAsFixed(1);
    _runController.text = result.runMm.toStringAsFixed(1);
    _rollVController.text = result.rollFromVerticalDeg.toStringAsFixed(1);
    _rollHController.text = result.rollFromHorizontalDeg.toStringAsFixed(1);

    setState(() {
      _showMultiplierWarning = result.multiplierWarning;
      _lastCalculation = (rise, spread, angleDeg);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _resultsKey.currentContext;
      if (target != null && _lastCalculation != null) {
        Scrollable.ensureVisible(target,
            alignment: 0,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOut);
      }
    });
  }

  void _warn(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  String _local(String text) =>
      context.language == AppLanguage.pl ? text.replaceAll('.', ',') : text;
  String _num(double v) => _local(guideNumber(v));

  String _source(ElbowTakeoutResult t) {
    final dn = t.row.dn;
    final half = _num(_lastCalculation!.$3 / 2);
    return switch (t.basis) {
      TakeoutBasis.tableA90 => context.tr(
          pl: 'ASME B16.9 tab. 6.1-1 · 90° LR DN$dn · A = ${t.a90Mm} mm',
          en: 'ASME B16.9 Table 6.1-1 · 90° LR DN$dn · A = ${t.a90Mm} mm'),
      TakeoutBasis.tableB45 => context.tr(
          pl: 'ASME B16.9 tab. 6.1-1 · 45° LR DN$dn · B = ${_num(t.mm)} mm',
          en: 'ASME B16.9 Table 6.1-1 · 45° LR DN$dn · B = ${_num(t.mm)} mm'),
      TakeoutBasis.segment => context.tr(
          pl: 'ASME B16.9 §6.2.4 · segment 90° LR DN$dn · ${t.a90Mm} × tan($half°)',
          en: 'ASME B16.9 §6.2.4 · segment of 90° LR DN$dn · ${t.a90Mm} × tan($half°)'),
    };
  }

  String get _deductions {
    final cut = _cut!;
    final ends = cut.source == null
        ? 'T1 ${_num(cut.first)} mm\nT2 ${_num(cut.second)} mm'
        : '${context.tr(pl: 'Kolana', en: 'Elbows')} 2 × ${_local(_takeoutController.text)} mm';
    return '$ends\n${context.tr(pl: 'Szczeliny', en: 'Gaps')} 2 × ${_num(cut.gap)} mm';
  }

  void _copyJob() {
    final job = _lastCalculation;
    if (job == null || (_cut != null && !_hasCut)) return;
    final text = [
      context.tr(pl: 'Odsadzka przestrzenna', en: 'Rolling offset'),
      'Rise ${_num(job.$1)} mm · Spread ${_num(job.$2)} mm',
      '${context.tr(pl: 'Kąt kolan', en: 'Elbow angle')} ${_num(job.$3)}°',
      'Travel ${_local(_travelController.text)} mm · Run ${_local(_runController.text)} mm',
      'True Offset ${_local(_trueOffsetController.text)} mm',
      '${context.tr(pl: 'Obrót od pionu', en: 'Roll from vertical')} ${_local(_rollVController.text)}°',
      '${context.tr(pl: 'Obrót od poziomu', en: 'Roll from horizontal')} ${_local(_rollHController.text)}°',
      if (_cut != null) ...[
        if (_cut!.source case final source?) _source(source),
        _deductions,
        '${context.tr(pl: 'Rura do cięcia', en: 'Pipe cut length')} ${_local(_cutController.text)} mm',
      ] else
        context.tr(
            pl: 'Tylko wymiary osiowe. Bez długości cięcia.',
            en: 'Centreline dimensions only. No pipe cut length.'),
      context.tr(
          pl: 'Wymiary zaokrąglone. Sprawdź z dokumentacją projektu.',
          en: 'Rounded dimensions. Check against the project drawings.'),
    ].join('\n');
    copyToClipboard(context, text,
        confirmationLabel:
            context.tr(pl: 'Skopiowano obliczenia', en: 'Calculations copied'));
  }

  // Accidental swipe-back in gloves would silently wipe the input.
  bool get _isDirty =>
      _riseController.text.trim().isNotEmpty ||
      _spreadController.text.trim().isNotEmpty ||
      _customAngleController.text.trim().isNotEmpty ||
      _dn != null;

  Future<bool> _confirmDiscard() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr(pl: 'Porzucić dane?', en: 'Discard inputs?')),
        content: Text(context.tr(
          pl: 'Wpisane wymiary i ustawienia zostaną utracone.',
          en: 'The entered dimensions and settings will be lost.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.tr(pl: 'Wróć do edycji', en: 'Keep editing')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.tr(pl: 'Porzuć', en: 'Discard')),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  void dispose() {
    for (final c in [
      _riseController,
      _spreadController,
      _customAngleController,
      _trueOffsetController,
      _travelController,
      _runController,
      _multiplierController,
      _rollVController,
      _rollHController,
      _first,
      _second,
      _gapController,
      _takeoutController,
      _cutController,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        final discard = await _confirmDiscard();
        if (discard && mounted) nav.pop();
      },
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          title: Text(
              context.tr(pl: 'Odsadzka przestrzenna', en: 'Rolling offset')),
          actions: [
            // P1-04: explicit reset of every controller + chip state. 48 dp
            // tap target via default IconButton constraints.
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
              onPressed: _resetAll,
            ),
            HelpButton(help: kHelpRollingOffset),
          ],
        ),
        body: WorkspaceBody(
            maxWidth: 760,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.tr(
                      pl: 'Dwie równoległe rury i dwa kolana o tym samym kącie.',
                      en: 'Two parallel pipes joined by elbows of the same angle.')),
                  const SizedBox(height: 12),
                  const FitterMeasurementDiagram(
                      FitterMeasurement.rollingOffset),
                  _sectionLabel(context.tr(pl: 'KĄT KOLAN', en: 'ELBOW ANGLE')),
                  const SizedBox(height: 8),
                  LayoutBuilder(builder: (context, box) {
                    final buttons = [
                      _angleBtn(cs, '45', '45°'),
                      const SizedBox(width: 8),
                      _angleBtn(cs, '60', '60°'),
                      const SizedBox(width: 8),
                      _angleBtn(cs, '30', '30°'),
                      const SizedBox(width: 8),
                      _angleBtn(
                          cs, 'custom', context.tr(pl: 'Inny', en: 'Custom')),
                    ];
                    if (box.maxWidth <
                        MediaQuery.textScalerOf(context).scale(248)) {
                      return Column(children: [
                        Row(children: buttons.take(3).toList()),
                        const SizedBox(height: 8),
                        Row(children: buttons.skip(4).toList())
                      ]);
                    }
                    return Row(children: buttons);
                  }),
                  if (_selectedAngle == 'custom') ...[
                    const SizedBox(height: 12),
                    _field(_customAngleController,
                        label: context.tr(
                            pl: 'Kąt kolana (°)', en: 'Elbow angle (°)'),
                        suffix: '°'),
                  ],
                  const SizedBox(height: 20),

                  _sectionLabel(
                      context.tr(pl: 'DANE WEJŚCIOWE', en: 'INPUT DATA')),
                  const SizedBox(height: 12),
                  LayoutBuilder(builder: (context, constraints) {
                    final rise = _field(_riseController,
                        label: context.tr(
                            pl: 'Rise (odchylenie pionowe)',
                            en: 'Rise (vertical offset)'),
                        suffix: 'mm');
                    final spread = _field(_spreadController,
                        label: context.tr(
                            pl: 'Spread (odchylenie boczne)',
                            en: 'Spread (lateral offset)'),
                        suffix: 'mm',
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _calculate());
                    if (constraints.maxWidth <
                        500 * MediaQuery.textScalerOf(context).scale(1)) {
                      return Column(
                          children: [rise, const SizedBox(height: 10), spread]);
                    }
                    return Row(children: [
                      Expanded(child: rise),
                      const SizedBox(width: 12),
                      Expanded(child: spread),
                    ]);
                  }),
                  const SizedBox(height: 16),

                  _sectionLabel(context.tr(
                      pl: 'DŁUGOŚĆ CIĘCIA (OPCJONALNIE)',
                      en: 'CUT LENGTH (OPTIONAL)')),
                  const SizedBox(height: 8),
                  FieldCaption(
                    key: _elbowSelector,
                    label: context.tr(
                        pl: 'Kolana ASME B16.9 LR lub pomiar',
                        en: 'ASME B16.9 LR elbows or measured'),
                    builder: (caption, _) => DropdownButtonFormField<int>(
                      initialValue: _dn,
                      isExpanded: true,
                      itemHeight: null,
                      selectedItemBuilder: caption == null
                          ? (_) => [
                              Text(context.tr(pl: 'Tylko osie', en: 'Axes only')),
                              Text(context.tr(pl: 'Własne T1 i T2', en: 'T1 and T2')),
                              for (final e in kElbowTakeouts)
                                Text('DN${e.dn} (${e.nps}")'),
                            ]
                          : null,
                      decoration: InputDecoration(
                          labelText: caption,
                          border: const OutlineInputBorder()),
                      items: [
                        DropdownMenuItem<int>(
                          value: null,
                          child: Text(context.tr(
                              pl: 'Tylko osie', en: 'Centrelines only')),
                        ),
                        DropdownMenuItem<int>(
                          value: _measured,
                          child: Text(context.tr(
                              pl: 'Własne T1 i T2', en: 'Measured T1 and T2')),
                        ),
                        for (final e in kElbowTakeouts)
                          DropdownMenuItem<int>(
                              value: e.dn,
                              child: Text('DN${e.dn} (${e.nps}")')),
                      ],
                      onChanged: (v) => setState(() {
                        if (v == _dn) return;
                        _clearComputed();
                        _first.clear();
                        _second.clear();
                        if (v == null) _gapController.clear();
                        _dn = v;
                      }),
                    ),
                  ),
                  if (_dn == _measured) ...[
                    const SizedBox(height: 8),
                    Text(
                        context.tr(
                            pl: 'Dla każdego kolana zmierz odległość od przecięcia osi do czoła od strony wstawki.',
                            en: 'For each elbow, measure from the centreline intersection to the end facing the insert.'),
                        style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 12),
                    _field(_first,
                        label: context.tr(pl: 'Zabudowa T1', en: 'Take-out T1'),
                        suffix: 'mm'),
                    const SizedBox(height: 12),
                    _field(_second,
                        label: context.tr(pl: 'Zabudowa T2', en: 'Take-out T2'),
                        suffix: 'mm'),
                  ],
                  if (_dn != null) ...[
                    const SizedBox(height: 12),
                    _field(_gapController,
                        label: context.tr(
                            pl: 'Szczelina spoiny (mm)',
                            en: 'Weld root gap (mm)'),
                        suffix: 'mm',
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _calculate()),
                    const SizedBox(height: 6),
                    Text(
                        context.tr(
                            pl: 'Na jedną spoinę. Odejmujemy dwie szczeliny. Puste pole oznacza 0 mm.',
                            en: 'Per weld. Two gaps are deducted. Blank means 0 mm.'),
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                  const SizedBox(height: 24),

                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _calculate,
                      icon: const Icon(Icons.calculate),
                      label: Text(context.tr(pl: 'OBLICZ', en: 'CALCULATE')),
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16)),
                    ),
                  ),
                  const SizedBox(height: 24),

                  SizedBox(
                      width: double.infinity,
                      child: Wrap(
                          key: _resultsKey,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _sectionLabel(
                                context.tr(pl: 'WYNIKI', en: 'RESULTS')),
                            if (_lastCalculation != null &&
                                (_cut == null || _hasCut))
                              TextButton.icon(
                                key: const ValueKey('rolling-copy'),
                                onPressed: _copyJob,
                                icon: const Icon(Icons.copy_all_outlined),
                                label: Text(context.tr(
                                    pl: 'Kopiuj całość', en: 'Copy all')),
                              ),
                          ])),
                  const SizedBox(height: 12),
                  // P1-12: yellow banner when multiplier > 10 → very shallow kąt,
                  // tiny sin(θ) blows Travel up; fitter should re-check angle.
                  if (_showMultiplierWarning) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.15),
                        border: Border.all(color: Colors.amber),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.warning_amber_rounded,
                              color: Colors.amber, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              context.tr(
                                pl: 'Mnożnik ponad 10. Sprawdź kąt kolan i rozstaw osi.',
                                en: 'Multiplier above 10. Check the elbow angle and centre distance.',
                              ),
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_cut case final cut?) ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color:
                            _hasCut ? cs.primaryContainer : cs.errorContainer,
                      ),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _result(_cutController,
                                label: context.tr(
                                    pl: 'Rura do cięcia',
                                    en: 'Pipe cut length')),
                            const SizedBox(height: 10),
                            if (_hasCut) ...[
                              _cutBar(
                                  cut.first, cut.second, cut.gap, cut.length),
                              const SizedBox(height: 8),
                            ] else ...[
                              Text(_cutProblem(cut.length, cut.gap),
                                  style: TextStyle(
                                      color: cs.onErrorContainer,
                                      fontWeight: FontWeight.bold)),
                              const SizedBox(height: 8),
                            ],
                            Text(_deductions,
                                style: TextStyle(
                                    color: _hasCut
                                        ? cs.onPrimaryContainer
                                        : cs.onErrorContainer,
                                    fontWeight: FontWeight.w600)),
                          ]),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (_lastCalculation != null && (_cut == null || _hasCut)) ...[
                    _offsetSketch(_lastCalculation!.$3),
                    const SizedBox(height: 14),
                  ],
                  _result(_travelController,
                      label: context.tr(
                          pl: 'Między osiami kolan (Travel)',
                          en: 'Elbow centre to centre (Travel)')),
                  const SizedBox(height: 12),
                  if (_lastCalculation != null) ...[
                    if (_cut?.source case final source?) ...[
                      _result(_takeoutController,
                          label: context.tr(
                              pl: 'Take-out kolana T', en: 'Elbow take-out T')),
                      Padding(
                          padding: const EdgeInsets.only(top: 4, left: 4),
                          child: Text(_source(source),
                              style: Theme.of(context).textTheme.bodySmall)),
                      const SizedBox(height: 12),
                    ],
                    _result(_trueOffsetController,
                        label: context.tr(
                            pl: 'True Offset = √(Rise²+Spread²)',
                            en: 'True Offset = √(Rise²+Spread²)')),
                    const SizedBox(height: 12),
                    _result(_multiplierController,
                        label: context.tr(
                            pl: 'Multiplier = 1/sin(θ)',
                            en: 'Multiplier = 1/sin(θ)'),
                        suffix: '×'),
                    const SizedBox(height: 12),
                    _result(_runController,
                        label: context.tr(
                          pl: 'Run = True Offset / tan(θ)',
                          en: 'Run = True Offset / tan(θ)',
                        )),
                    const SizedBox(height: 12),
                    _rollView(_lastCalculation!.$1, _lastCalculation!.$2),
                    const SizedBox(height: 8),
                    Text(
                      context.tr(
                        pl: 'Travel to wymiar osiowy między kolanami, nie długość cięcia. Run to rzut wzdłuż kierunku początkowej rury.',
                        en: 'Travel is the centreline dimension between elbows, not a cut length. Run is the projection along the original pipe direction.',
                      ),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 16),
                  _guide(),
                ],
              ),
            )),
      ),
    );
  }

  String _cutProblem(double length, double gap) {
    if (length > 0) {
      return context.tr(
          pl: 'Wstawka krótsza niż 0,05 mm. Sprawdź wymiary.',
          en: 'Insert shorter than 0.05 mm. Check dimensions.');
    }
    if (length == 0) {
      return context.tr(
          pl: 'Po odliczeniu zabudów i szczelin nie ma miejsca na wstawkę.',
          en: 'No room for an insert after take-outs and gaps.');
    }
    final shortfall = -length;
    final delta = shortfall < 0.01
        ? '< 0.01'
        : shortfall.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    final prefix = shortfall > 2 * gap
        ? context.tr(
            pl: 'Kolana nachodzą na siebie.', en: 'The elbows overlap.')
        : context.tr(
            pl: 'Za mało miejsca na szczeliny.',
            en: 'Not enough space for the gaps.');
    return context.tr(
        pl: '$prefix Brakuje ${_local(delta)} mm na obie zabudowy i szczeliny.',
        en: '$prefix Short by ${_local(delta)} mm before allowing for any pipe.');
  }

  Widget _rollView(double rise, double spread) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hint = context.tr(
      pl: 'Oba kąty opisują to samo ustawienie. Stronę odsadzki sprawdź na rysunku.',
      en: 'Both angles describe the same roll. Check the drawing for the offset direction.',
    );
    return Container(
      key: const ValueKey('rolling-end-view'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: cs.surfaceContainerLow,
      ),
      child: Column(children: [
        Row(children: [
          CustomPaint(
            size: const Size.square(108),
            painter: _RollPainter(
              roll: math.atan2(spread, rise),
              colors: cs,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.tr(pl: 'Widok od czoła', en: 'End view'),
                    style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(hint, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ]),
        const SizedBox(height: 14),
        LayoutBuilder(builder: (context, bounds) {
          final vertical = _result(_rollVController,
              label: context.tr(pl: 'Obrót od pionu', en: 'Roll from vertical'),
              suffix: '°');
          final horizontal = _result(_rollHController,
              label: context.tr(pl: 'Obrót od poziomu', en: 'Roll from horizontal'),
              suffix: '°');
          if (bounds.maxWidth < MediaQuery.textScalerOf(context).scale(410)) {
            return Column(children: [
              vertical,
              const SizedBox(height: 12),
              horizontal,
            ]);
          }
          return Row(children: [
            Expanded(child: vertical),
            const SizedBox(width: 12),
            Expanded(child: horizontal),
          ]);
        }),
      ]),
    );
  }

  Widget _offsetSketch(double angle) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final cut = _cut;
    final degrees = _num(angle);
    return Container(
      key: const ValueKey('rolling-sketch'),
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant),
        color: cs.surface,
      ),
      child: Column(children: [
        Text(
          context.tr(pl: 'Dwa kolana po $degrees°', en: 'Two $degrees° elbows'),
          style: theme.textTheme.titleSmall,
          textAlign: TextAlign.center,
        ),
        Text(
          context.tr(
            pl: 'Płaszczyzna odsadzki · bez\u00a0skali',
            en: 'Offset plane · not to scale',
          ),
          style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 430),
          child: CustomPaint(
            size: const Size(double.infinity, 118),
            painter: _OffsetSketchPainter(
              angle: angle,
              first: cut?.first,
              second: cut?.second,
              colors: cs,
              fontSize: MediaQuery.textScalerOf(context).scale(13).clamp(13.0, 18.0),
            ),
          ),
        ),
        if (cut == null) ...[
          Text(
            context.tr(
              pl: 'Tylko osie · brak długości cięcia',
              en: 'Centrelines only · no cut length',
            ),
            textAlign: TextAlign.center,
            style: theme.textTheme.labelLarge,
          ),
          TextButton.icon(
            key: const ValueKey('rolling-choose-elbows'),
            onPressed: () {
              final target = _elbowSelector.currentContext;
              if (target != null) {
                Scrollable.ensureVisible(target,
                    alignment: 0.25,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut);
              }
            },
            icon: const Icon(Icons.straighten_outlined),
            label: Text(
              context.tr(pl: 'Wybierz kolana', en: 'Select elbows'),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ]),
    );
  }

  Widget _cutBar(double first, double second, double gap, double length) {
    final cs = Theme.of(context).colorScheme;
    final total = first + second + 2 * gap + length;
    Widget band(double width, Color color) => Expanded(
        flex: (width / total * 10000).round().clamp(1, 10000),
        child: ColoredBox(color: color));
    return Column(children: [
      Row(children: [
        Text('T1', style: TextStyle(color: cs.onPrimaryContainer)),
        Expanded(
            child: Text(context.tr(pl: 'Wstawka', en: 'Insert'),
                textAlign: TextAlign.center,
                style:
                    TextStyle(color: cs.primary, fontWeight: FontWeight.bold))),
        Text('T2', style: TextStyle(color: cs.onPrimaryContainer)),
      ]),
      const SizedBox(height: 4),
      ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
              height: 12,
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    band(first, cs.outline),
                    if (gap > 0) band(gap, cs.surface),
                    band(length, cs.primary),
                    if (gap > 0) band(gap, cs.surface),
                    band(second, cs.outline)
                  ]))),
    ]);
  }

  Widget _sectionLabel(String text) => Text(
        text,
        style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.5),
      );

  Widget _angleBtn(ColorScheme cs, String value, String label) {
    final selected = _selectedAngle == value;
    return Expanded(
      child: InkWell(
        // P0r-06: tapping a different angle preset post-calc used to leave
        // the 45° Travel=707.1 visible while the chip jumped to 60° — fitter
        // copies 707.1 thinking it's the 60° value. Wipe results on every
        // chip change AND clear the custom-angle field when switching away.
        onTap: () => setState(() {
          if (_selectedAngle != value) {
            _clearComputed();
            if (value != 'custom') {
              _customAngleController.clear();
            }
          }
          _selectedAngle = value;
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: selected ? cs.primaryContainer : cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? cs.primary : cs.outlineVariant,
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: selected ? cs.onPrimaryContainer : cs.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  Widget _field(TextEditingController ctrl,
      {required String label,
      String? suffix,
      TextInputAction textInputAction = TextInputAction.next,
      ValueChanged<String>? onSubmitted}) {
    return FieldCaption(
        label: label,
        builder: (caption, _) => TextField(
              controller: ctrl,
              // Preserve the minus sign on paste so a negative value invalidates the job.
              keyboardType: numberKeyboard(),
              inputFormatters: numberInputFormatters(signed: true),
              textInputAction: textInputAction,
              onSubmitted:
                  onSubmitted ?? (_) => FocusScope.of(context).nextFocus(),
              decoration: InputDecoration(
                labelText: caption,
                suffixText: suffix,
                border: const OutlineInputBorder(),
              ),
            ));
  }

  Widget _result(TextEditingController ctrl,
      {required String label, String suffix = 'mm'}) {
    final style = Theme.of(context).textTheme.titleLarge?.copyWith(
      color: Theme.of(context).colorScheme.primary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return FieldCaption(
      label: label,
      builder: (caption, _) {
        final decoration = InputDecoration(
          hintText: '—',
          floatingLabelBehavior: FloatingLabelBehavior.always,
          labelText: caption,
          suffixText: suffix,
          border: const OutlineInputBorder(),
          filled: true,
          suffixIcon: IconButton(
            icon: const Icon(Icons.content_copy, size: 18),
            tooltip: context.tr(pl: 'Kopiuj', en: 'Copy'),
            onPressed: ctrl.text.trim().isEmpty
                ? null
                : () => copyToClipboard(context, ctrl.text, label: label),
          ),
        );
        // A horizontally scrolling read-only field can hide the last digit
        // under the unit on narrow phones with large accessibility fonts.
        if (caption == null && ctrl.text.isNotEmpty) {
          return InputDecorator(
            decoration: decoration,
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FittedBox(
                alignment: Alignment.centerLeft,
                fit: BoxFit.scaleDown,
                child: Text(ctrl.text, style: style),
              ),
            ),
          );
        }
        return TextField(
          controller: ctrl,
          readOnly: true,
          style: style,
          decoration: decoration,
        );
      },
    );
  }
}

/// In-plane view of the pair, as distinct from the end view at the inputs.
/// Angles are exact. Symbol sizes stay legible even for very short inserts.
/// The separate deduction bar shows the actual proportions along Travel.
class _OffsetSketchPainter extends CustomPainter {
  const _OffsetSketchPainter({
    required this.angle,
    required this.first,
    required this.second,
    required this.colors,
    required this.fontSize,
  });

  final double angle;
  final double? first;
  final double? second;
  final ColorScheme colors;
  final double fontSize;

  @override
  void paint(Canvas canvas, Size size) {
    final theta = angle * math.pi / 180;
    final direction = Offset(angle == 90 ? 0 : math.cos(theta), -math.sin(theta));
    final normal = Offset(-direction.dy, direction.dx);
    // Reserve lateral space for both parallel leads. Use a single scale for
    // both axes so 30°, 45° and 60° remain distinct at all viewport widths.
    final width = math.max(0.0, size.width - 110);
    final height = size.height - 42;
    final travel = direction.dx == 0
        ? height
        : math.min(height / -direction.dy, width / direction.dx);
    if (travel < 1) return;
    final centre = size.center(Offset.zero);
    final a = centre - direction * (travel / 2);
    final b = centre + direction * (travel / 2);
    final longer = math.max(first ?? 1.0, second ?? 1.0);
    final symbol = math.min(22.0, travel * 0.24);
    double takeout(double? t) => symbol * ((t ?? 1.0) / longer).clamp(0.55, 1.0);
    final t1 = takeout(first);
    final t2 = takeout(second);
    final left = a - Offset(t1, 0);
    final right = b + Offset(t2, 0);
    final start = a + direction * t1;
    final end = b - direction * t2;
    final pipe = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..color = colors.onSurfaceVariant;
    canvas.drawLine(Offset(4, a.dy), left, pipe);
    canvas.drawLine(right, Offset(size.width - 4, b.dy), pipe);
    if (first != null) pipe.color = colors.primary;
    canvas.drawLine(start, end, pipe);

    // Each conic is tangent to its two leads at the faces. The control
    // points are the theoretical axis intersections used to measure Travel.
    final weight = math.cos(theta / 2);
    final elbows = Path()
      ..moveTo(left.dx, left.dy)
      ..conicTo(a.dx, a.dy, start.dx, start.dy, weight)
      ..moveTo(end.dx, end.dy)
      ..conicTo(b.dx, b.dy, right.dx, right.dy, weight);
    canvas.drawPath(elbows, pipe
      ..color = colors.onSurface
      ..strokeWidth = 10);
    final line = Paint()
      ..color = colors.onSurface
      ..strokeWidth = 2;
    for (final face in [start, end]) {
      canvas.drawLine(face - normal * 8, face + normal * 8, line);
    }
    void label(String text, Offset at) {
      final painter = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: kWorkshopFontFamily,
            fontWeight: FontWeight.w700,
            fontSize: fontSize,
            color: colors.onSurface,
          ),
        ),
      )..layout();
      painter.paint(canvas, at - painter.size.center(Offset.zero));
      painter.dispose();
    }
    label(first == null ? '1' : 'T1', a - const Offset(29, 24));
    label(second == null ? '2' : 'T2', b + const Offset(29, 24));
  }

  @override
  bool shouldRepaint(_OffsetSketchPainter old) =>
      angle != old.angle || first != old.first || second != old.second ||
      colors != old.colors || fontSize != old.fontSize;
}

/// The input distances have no sign. This shows the magnitude of the roll
/// from vertical, without imposing a left/right installation direction.
class _RollPainter extends CustomPainter {
  const _RollPainter({required this.roll, required this.colors});

  final double roll;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    const origin = Offset(14, 94);
    final end = origin + Offset(math.sin(roll), -math.cos(roll)) * 80;
    final axis = Paint()
      ..style = PaintingStyle.stroke
      ..color = colors.outline
      ..strokeWidth = 1.5;
    canvas.drawLine(origin, const Offset(14, 4), axis);
    canvas.drawLine(origin, const Offset(104, 94), axis);
    if (roll > 0) {
      final arc = Rect.fromCircle(center: origin, radius: 42);
      canvas.drawArc(arc, -math.pi / 2, roll, true,
          Paint()..color = colors.primary.withValues(alpha: 0.14));
      canvas.drawArc(arc, -math.pi / 2, roll, false, axis
        ..color = colors.primary
        ..strokeWidth = 2);
    }
    canvas.drawLine(origin, end, axis
      ..color = colors.primary
      ..strokeWidth = 3);
    for (final point in [origin, end]) {
      canvas.drawCircle(point, 11, Paint()..color = colors.surface);
      canvas.drawCircle(point, 10, axis..color = colors.onSurface);
      canvas.drawCircle(point, 2.5, Paint()..color = colors.primary);
    }
  }

  @override
  bool shouldRepaint(_RollPainter old) => roll != old.roll || colors != old.colors;
}
