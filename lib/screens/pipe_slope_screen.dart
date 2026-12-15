import '../widgets/workshop_app_bar.dart';
import '../widgets/field_mode_sheet.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/slope_draft_notice.dart';

import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';

import '../domain/fitter/pipe_slope.dart';
import '../i18n/app_language.dart';
import '../services/calculation_history.dart';
import '../utils/clipboard_helper.dart';
import '../widgets/help_button.dart';
import '../widgets/calculation_guide.dart';
import '../widgets/number_field.dart';
import '../widgets/field_caption.dart';

class PipeSlopeScreen extends StatefulWidget {
  const PipeSlopeScreen({super.key, this.initialSlope, this.history});
  final Map<String, String>? history;
  final String? initialSlope;

  @override
  State<PipeSlopeScreen> createState() => _PipeSlopeScreenState();
}

class _PipeSlopeScreenState extends State<PipeSlopeScreen> {

  // Mode: calculate rise from length+slope, OR length from rise+slope, OR slope from length+rise
  String _mode = 'length_to_rise';

  final _lengthController = TextEditingController();
  late final _slopeController = TextEditingController(text: widget.initialSlope);
  final _riseController = TextEditingController();
  final _slopeFocus = FocusNode();

  final _angleController = TextEditingController();
  final _mmPerMController = TextEditingController();
  final _elevationStart = TextEditingController();
  bool _downward = true;
  PipeSlopeResult? _lastCalculation;
  ({String text, bool calculated})? _previousSlope;

  // Some phone decimal pads have no colon. Preserve the entered digits
  // and start the denominator without switching to a text keyboard.
  void _beginRatio() {
    final raw = _slopeController.text.trim();
    if (raw.contains(RegExp('[:%]'))) return;
    if (raw.isNotEmpty && (parseDecimal(raw) ?? 0) <= 0) {
      _showError(context.tr(
        pl: 'Wpisz dodatnią liczbę przed dwukropkiem.',
        en: 'Enter a positive number before the colon.',
      ));
      return;
    }
    final value = raw.isEmpty ? '1:' : '$raw:';
    _slopeController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _onInput();
    _slopeFocus.requestFocus();
  }

  void _onInput() {
    setState(_editInput);
    _saveDraft();
  }

  void _editInput() {
    _previousSlope = null;
    _clearComputed();
  }

  String _measurement(double value, int decimals) {
    final fixed = value.toStringAsFixed(decimals);
    final display = value != 0 && double.tryParse(fixed) == 0
        ? value.toStringAsPrecision(3)
        : fixed;
    return context.tr(pl: display.replaceAll('.', ','), en: display);
  }

  double _parse(String v) => parseDecimal(v) ?? 0;

  // Pipe slope formulas:
  //   Rise = Length × slope% / 100
  //   Angle = atan(Rise / Length) = atan(slope% / 100)  [in degrees]
  //   mm per metre = slope% × 10
  //
  // Verification (Length=6000mm, slope=1%):
  //   Rise = 6000 × 0.01 = 60mm
  //   Angle = atan(0.01) ≈ 0.5729°
  //   mm/m  = 10
  void _clearComputed() {
    if (_mode == 'length_to_rise') _riseController.clear();
    if (_mode == 'rise_to_length') _lengthController.clear();
    if (_mode == 'slope_from_lr') _slopeController.clear();
    _angleController.clear();
    _mmPerMController.clear();
    _lastCalculation = null;
  }

  // Numbers come from lib/domain/fitter/pipe_slope.dart; the screen keeps
  // its own input check only to pick the right message (bad input vs a
  // result out of range).
  void _calculate() {
    setState(_clearComputed);
    final PipeSlopeResult? result;
    if (_mode == 'length_to_rise') {
      final length = _parse(_lengthController.text);
      final slope = parsePipeSlopePercent(_slopeController.text) ?? 0;
      if (!length.isFinite || !slope.isFinite || length <= 0 || slope <= 0) {
        _showError(context.tr(
            pl: 'Wpisz dodatni rzut poziomy i nachylenie',
            en: 'Enter length and slope > 0'));
        return;
      }
      result = slopeRiseFromLength(lengthMm: length, slopePct: slope);
      if (result == null) {
        _showRangeError();
        return;
      }

      _riseController.text = _measurement(result.riseMm, 1);
    } else if (_mode == 'rise_to_length') {
      final rise = _parse(_riseController.text);
      final slope = parsePipeSlopePercent(_slopeController.text) ?? 0;
      if (!rise.isFinite || !slope.isFinite || rise <= 0 || slope <= 0) {
        _showError(context.tr(
            pl: 'Wpisz wznios i nachylenie > 0',
            en: 'Enter rise and slope > 0'));
        return;
      }
      result = slopeLengthFromRise(riseMm: rise, slopePct: slope);
      if (result == null) {
        _showRangeError();
        return;
      }

      _lengthController.text = _measurement(result.lengthMm, 1);
    } else {
      // slope from length + rise
      final length = _parse(_lengthController.text);
      final rise = _parse(_riseController.text);
      if (!length.isFinite || !rise.isFinite || length <= 0 || rise <= 0) {
        _showError(context.tr(
            pl: 'Wpisz dodatni rzut poziomy i wznios', en: 'Enter length and rise > 0'));
        return;
      }
      result = slopeFromLengthAndRise(lengthMm: length, riseMm: rise);
      if (result == null) {
        _showRangeError();
        return;
      }

      _slopeController.text = _measurement(result.slopePct, 3);
    }

    _angleController.text = _measurement(result.angleDeg, 3);
    _mmPerMController.text = _measurement(result.mmPerM, 1);
    _lastCalculation = result;
    _saveDraft();
    FocusScope.of(context).unfocus();

    setState(() {});
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _showRangeError() => _showError(context.tr(
      pl: 'Wynik poza zakresem. Sprawdź wartości i jednostki.',
      en: 'Result out of range. Check the values and units.'));

  Widget _guide() {
    final length = _lastCalculation?.lengthMm ?? 6000.0;
    final slope = _lastCalculation?.slopePct ?? 1.0;
    final rise = _lastCalculation?.riseMm ?? 60.0;
    String number(double value) {
      final text = guideNumber(value);
      return context.tr(pl: text.replaceAll('.', ','), en: text);
    }
    final l = number(length);
    final s = number(slope);
    final r = number(rise);
    return CalculationGuide(
      hasResult: _lastCalculation != null,
      inputs: context.tr(
          pl: 'Długość oznacza rzut poziomy odcinka, nie długość po skosie. Wznios to różnica wysokości końców. Wpisuj wymiary w mm; 1 m = 1000 mm.',
          en: 'Length is the horizontal projection, not the sloping pipe length. Rise is the height difference between the ends. Enter dimensions in mm; 1 m = 1000 mm.'),
      steps: [
        if (_mode == 'length_to_rise')
          context.tr(
              pl: 'Wznios = długość × nachylenie / 100\n$l × $s / 100 = ${_measurement(rise, 1)} mm',
              en: 'Rise = length × slope / 100\n$l × $s / 100 = ${_measurement(rise, 1)} mm'),
        if (_mode == 'rise_to_length')
          context.tr(
              pl: 'Długość = wznios / (nachylenie / 100)\n$r / ($s / 100) = ${_measurement(length, 1)} mm',
              en: 'Length = rise / (slope / 100)\n$r / ($s / 100) = ${_measurement(length, 1)} mm'),
        if (_mode == 'slope_from_lr')
          context.tr(
              pl: 'Nachylenie = wznios / długość × 100\n$r / $l × 100 = ${_measurement(slope, 3)}%',
              en: 'Slope = rise / length × 100\n$r / $l × 100 = ${_measurement(slope, 3)}%'),
        context.tr(
            pl: 'Na każdy metr poziomy: $s × 10 = ${_measurement((slope * 10), 1)} mm różnicy wysokości.',
            en: 'For each horizontal metre: $s × 10 = ${_measurement((slope * 10), 1)} mm height difference.'),
      ],
      caution: context.tr(
          pl: '1% nie oznacza 1°. Wymagany spadek i kierunek ustala dokumentacja projektu. Przyciski procentów to skróty wpisywania, nie zalecenia projektowe.',
          en: '1% does not mean 1°. The project documentation determines the required slope and direction. Percentage presets are input shortcuts, not design recommendations.'),
    );
  }

  void _showFormulaInfo() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr(pl: 'Źródło wzorów', en: 'Formula source')),
        content: SingleChildScrollView(
          child: Text(
            context.tr(
              pl: 'Geometria liniowa (długość w rzucie poziomym):\n'
                  '  Rise = Długość × (% / 100)\n'
                  '  Kąt  = atan(Rise / Długość)\n'
                  '  mm/m = % × 10\n\n'
                  'Przykłady przeliczeń, nie zalecenia projektowe:\n'
                  '  1:100 = 1% = 10 mm/m\n'
                  '  1:200 = 0,5% = 5 mm/m\n'
                  '  1:50 = 2% = 20 mm/m\n\n'
                  'Wymagany spadek dobierz z dokumentacji projektu.',
              en: 'Linear geometry (horizontal length):\n'
                  '  Rise = Length × (% / 100)\n'
                  '  Angle = atan(Rise / Length)\n'
                  '  mm/m  = % × 10\n\n'
                  'Conversion examples, not design recommendations:\n'
                  '  1:100 = 1% = 10 mm/m\n'
                  '  1:200 = 0.5% = 5 mm/m\n'
                  '  1:50 = 2% = 20 mm/m\n\n'
                  'Use the project documentation to select the required slope.',
            ),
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

  @override
  void initState() {
    super.initState();
    _recorder = CalculationRecorder(_historyRecord);
    final f = widget.history;
    if (f == null) {
      if (widget.initialSlope == null) _draft = SlopeDraftController(_session);
      return;
    }
    _fill(f);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _session.isCurrent) _calculate();
    });
  }

  final _session = LocalRecordSession.capture();
  SlopeDraftController? _draft;
  bool _restored = false;
  bool _started = false;

  Map<String, String> _inputs() => {
    'mode': _mode,
    'length': _mode == 'rise_to_length' ? '' : _lengthController.text,
    'rise': _mode == 'length_to_rise' ? '' : _riseController.text,
    'slope': _mode == 'slope_from_lr' ? '' : _slopeController.text,
    'start': _elevationStart.text,
    'down': _downward ? '1' : '0',
  };

  CalculationRecord? _historyRecord() => _lastCalculation == null
      ? null
      : CalculationRecord.create('pipe_slope', _inputs());

  void _saveDraft() {
    if (_draft == null) return;
    final data = _inputs();
    final empty = ['length', 'rise', 'slope', 'start']
        .every((k) => data[k]!.trim().isEmpty);
    if (empty && !_started && !_restored) return;
    _started = true;
    _draft!.update(empty || _historyRecord() != null ? null : data);
  }

  void _restore(Map<String, String> fields) {
    if (!mounted || !_session.isCurrent) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _fill(fields);
      _editInput();
      _restored = true;
    });
  }

  void _fill(Map<String, String> f) {
    _mode = f['mode']!;
    _lengthController.text = f['length']!;
    _riseController.text = f['rise']!;
    _slopeController.text = f['slope']!;
    _elevationStart.text = f['start']!;
    _downward = f['down'] == '1';
  }

  late final CalculationRecorder _recorder;

  @override
  void dispose() {
    _slopeFocus.dispose();
    _draft?.dispose();
    _recorder.dispose();
    for (final c in [
      _lengthController,
      _slopeController,
      _riseController,
      _angleController,
      _mmPerMController,
      _elevationStart,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LocalRecordScope(
    originSession: _session,
    restartOnAccountChange: false,
    builder: (context, _) => _buildCalculator(context),
  );

  Widget _buildCalculator(BuildContext context) {
    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(context.tr(pl: 'Spadek rury', en: 'Pipe slope')),
        actions: [
          if (FieldModeScope.maybeOf(context) != null)
            const FieldModeButton(),
          HelpButton(help: kHelpPipeSlope),
        ],
      ),
      body: WorkspaceBody(maxWidth: 740, child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_draft case final draft?)
              SlopeDraftNotice(controller: draft, onRestore: _restore),
            _sectionLabel(
                context.tr(pl: 'TRYB OBLICZEŃ', en: 'CALCULATION MODE')),
            const SizedBox(height: 8),
            _modeSelector(),
            const SizedBox(height: 20),

            _sectionLabel(context.tr(pl: 'DANE WEJŚCIOWE', en: 'INPUT DATA')),
            const SizedBox(height: 12),

            if (_mode == 'length_to_rise' || _mode == 'slope_from_lr') ...[
              _field(
                _lengthController,
                label: context.tr(pl: 'Rzut poziomy', en: 'Horizontal run'),
                suffix: 'mm',
                helperText: context.tr(
                    pl: 'Odległość w poziomie. 1 m = 1000 mm',
                    en: 'Horizontal distance. 1 m = 1000 mm'),
              ),
              const SizedBox(height: 12),
            ],

            if (_mode != 'slope_from_lr') ...[
              TextField(
                controller: _slopeController,
                focusNode: _slopeFocus,
                keyboardType: numberKeyboard(),
                inputFormatters: [
                  CharsetInputFormatter(RegExp(r'[0-9.,:%\s]')),
                ],
                textInputAction: _mode == 'rise_to_length'
                    ? TextInputAction.next
                    : TextInputAction.done,
                onChanged: (_) => _onInput(),
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr(pl: 'Nachylenie', en: 'Slope'),
                  suffixText: _slopeController.text.contains(RegExp('[:%]')) ? null : '%',
                  suffixIcon: _slopeController.text.contains(RegExp('[:%]'))
                      ? null
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
                          child: IconButton(
                            key: const ValueKey('slope-colon'),
                            style: IconButton.styleFrom(
                              backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                              minimumSize: const Size(48, 48),
                            ),
                            tooltip: context.tr(
                              pl: 'Wstaw dwukropek do proporcji',
                              en: 'Insert a ratio separator',
                            ),
                            icon: Text(
                              _slopeController.text.trim().isEmpty ? '1:…' : ':',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).colorScheme.onPrimaryContainer,
                              ),
                            ),
                            onPressed: _beginRatio,
                          ),
                        ),
                  helperText: context.tr(
                    pl: 'Wpisz procent (1,25) lub użyj dwukropka do proporcji (1:150).',
                    en: 'Enter a percent (1.25) or use the colon for a ratio (1:150).',
                  ),
                  helperMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              _slopePresets(),
              const SizedBox(height: 12),
            ],

            if (_mode != 'length_to_rise') ...[
              _field(
                _riseController,
                label: context.tr(pl: 'Wznios', en: 'Rise'),
                suffix: 'mm',
              ),
              const SizedBox(height: 12),
            ],

            const SizedBox(height: 12),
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

            _sectionLabel(context.tr(pl: 'WYNIKI', en: 'RESULTS')),
            const SizedBox(height: 12),

            if (_mode == 'length_to_rise')
              _result(_riseController,
                  label: context.tr(pl: 'Wznios', en: 'Rise'),
                  suffix: 'mm'),

            if (_mode == 'rise_to_length') ...[
              _result(_lengthController,
                  label: context.tr(pl: 'Rzut poziomy', en: 'Horizontal run'),
                  suffix: 'mm'),
            ],

            if (_mode == 'slope_from_lr')
              _result(_slopeController,
                  label: context.tr(pl: 'Nachylenie', en: 'Slope'),
                  suffix: '%'),

            const SizedBox(height: 12),
            if (_lastCalculation?.inclinedLengthMm case final distance?) ...[
              _inclinedLength(distance),
              const SizedBox(height: 12),
            ],
            _result(_angleController,
                label: context.tr(pl: 'Kąt nachylenia', en: 'Slope angle'),
                suffix: '°'),
            const SizedBox(height: 12),
            _result(_mmPerMController,
                label: context.tr(
                    pl: 'mm na metr bieżący', en: 'mm per running metre'),
                suffix: 'mm/m'),

            const SizedBox(height: 16),
            _elevationPanel(),
            const SizedBox(height: 12),
            _guide(),
            const SizedBox(height: 16),
            // Formula reference remains available alongside the worked guide.
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    context.tr(
                      pl: 'Wznios = rzut poziomy × % / 100\nKąt = atan(wznios / rzut poziomy)\nmm/m = % × 10',
                      en: 'Rise = horizontal run × % / 100\nAngle = atan(rise / horizontal run)\nmm/m = % × 10',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.info_outline, size: 18),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 48, minHeight: 48),
                  tooltip:
                      context.tr(pl: 'Źródło wzorów', en: 'Formula source'),
                  onPressed: _showFormulaInfo,
                ),
              ],
            ),
          ],
        ),
      )),
    );
  }

  void _selectMode(String mode) {
    if (_mode == mode) return;
    setState(() {
      _editInput();
      _mode = mode;
      _clearComputed();
    });
    _saveDraft();
  }

  Widget _modeSelector() {
    final large = FieldModeScope.maybeOf(context)?.enhanced == true;
    final cs = Theme.of(context).colorScheme;
    final modes = [
      (
        'length_to_rise',
        context.tr(pl: 'Oblicz wznios', en: 'Calculate rise')
      ),
      (
        'rise_to_length',
        context.tr(pl: 'Oblicz rzut poziomy', en: 'Calculate horizontal run')
      ),
      ('slope_from_lr', context.tr(pl: 'Wyznacz %', en: 'Find slope %')),
    ];
    return Column(
      children: modes.map((m) {
        final selected = _mode == m.$1;
        // Custom radio row: expose selection + group membership to screen
        // readers; the visual radio icon is decorative once Semantics conveys
        // the state, so it is excluded to avoid double announcement.
        return Semantics(
          button: true,
          inMutuallyExclusiveGroup: true,
          selected: selected,
          label: m.$2,
          child: InkWell(
            onTap: () => _selectMode(m.$1),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: large ? 17 : 12),
              decoration: BoxDecoration(
                color: selected
                    ? cs.primaryContainer.withValues(alpha: 0.4)
                    : null,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: selected ? cs.primary : cs.outlineVariant,
                ),
              ),
              child: Row(children: [
                ExcludeSemantics(
                  child: Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: selected ? cs.primary : cs.onSurfaceVariant,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                    child: Text(m.$2,
                        style: TextStyle(
                            color: selected ? cs.onPrimaryContainer : null))),
              ]),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _sectionLabel(String text) => Text(
        text,
        style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.5),
      );

  /// Drainage-slope presets. In food & pharma the line must self-drain, so the
  /// slope is a spec requirement — these are the values that actually appear
  /// on hygienic-piping drawings (1:100 is the common default).
  void _selectPreset(String value) {
    setState(() {
      if (_slopeController.text != value) {
        _previousSlope = (
          text: _slopeController.text,
          calculated: _lastCalculation != null,
        );
      }
      _slopeController.text = value;
      _clearComputed();
    });
    final source = _mode == 'length_to_rise' ? _lengthController : _riseController;
    if (source.text.trim().isNotEmpty) _calculate();
    _saveDraft();
  }

  void _undoPreset() {
    final previous = _previousSlope;
    if (previous == null) return;
    setState(() {
      _slopeController.text = previous.text;
      _editInput();
    });
    if (previous.calculated) _calculate();
    _saveDraft();
  }

  Widget _slopePresets() {
    final cs = Theme.of(context).colorScheme;
    final large = FieldModeScope.maybeOf(context)?.enhanced == true;
    const presets = pipeSlopePresets;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(
              pl: 'Skróty wpisywania — dotknij, aby wstawić i przeliczyć:',
              en: 'Input shortcuts — tap to apply and recalculate:'),
          style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: presets.map((preset) {
            final (ratio, percent) = preset;
            final selected = parsePipeSlopePercent(_slopeController.text) == parsePipeSlopePercent(ratio);
            final displayPercent = context.tr(pl: percent.replaceAll('.', ','), en: percent);
            return Tooltip(
              message: context.tr(
                pl: 'Wstaw spadek $ratio i przelicz',
                en: 'Apply slope $ratio and recalculate',
              ),
              child: ActionChip(
                padding: large ? const EdgeInsets.symmetric(horizontal: 8, vertical: 13) : null,
                label: Text('$ratio  ($displayPercent%)',
                    style: TextStyle(fontSize: large ? 15 : 12)),
                backgroundColor:
                    selected ? cs.primaryContainer : cs.surfaceContainerHigh,
                side: BorderSide(
                    color: selected ? cs.primary : (large ? cs.outline : cs.outlineVariant),
                    width: large && selected ? 2 : 1),
                onPressed: () => _selectPreset(ratio),
              ),
            );
          }).toList(),
        ),
        if (_previousSlope != null)
          TextButton.icon(
            key: const ValueKey('slope-undo-preset'),
            onPressed: _undoPreset,
            icon: const Icon(Icons.undo),
            label: Text(context.tr(pl: 'Cofnij zmianę spadku', en: 'Undo slope change')),
          ),
      ],
    );
  }

  Widget _inclinedLength(double distance) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = context.tr(pl: 'Długość po skosie', en: 'Sloping length');
    final value = _measurement(distance, 2);
    return DecoratedBox(
      key: const ValueKey('inclined-length'),
      decoration: BoxDecoration(color: colors.primaryContainer, borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: theme.textTheme.titleSmall?.copyWith(color: colors.onPrimaryContainer)),
              Text('$value mm', style: theme.textTheme.headlineSmall?.copyWith(color: colors.onPrimaryContainer)),
            ])),
            IconButton(
              tooltip: context.tr(pl: 'Kopiuj długość po skosie', en: 'Copy sloping length'),
              icon: const Icon(Icons.content_copy, size: 20),
              onPressed: () => copyToClipboard(context, '$value mm', label: label),
            ),
          ]),
          const SizedBox(height: 6),
          Text(context.tr(
            pl: 'Po osi rury, przed odliczeniem kształtek i szczelin.',
            en: 'Along the pipe centreline, before deducting fittings and gaps.'),
            style: theme.textTheme.bodyMedium?.copyWith(color: colors.onPrimaryContainer)),
        ]),
      ),
    );
  }

  Widget _elevationPanel() {
    final rise = _lastCalculation?.riseMm;
    final start = parseDecimal(_elevationStart.text);
    final end = start == null || rise == null
        ? null
        : slopeEndElevationMeters(startMeters: start, riseMm: rise, downward: _downward);
    final small = rise != null && rise > 0 && rise < 1;
    final value = end?.toStringAsFixed(small ? 6 : 3);
    final display = value == null ? null : context.tr(pl: value.replaceAll('.', ','), en: value);
    final theme = Theme.of(context);
    return ExpansionTile(
      key: ValueKey(_restored),
      initiallyExpanded: widget.history?['start']?.isNotEmpty == true ||
          (_restored && (_elevationStart.text.isNotEmpty || !_downward)),
      tilePadding: const EdgeInsets.symmetric(horizontal: 6),
      childrenPadding: const EdgeInsets.fromLTRB(6, 10, 6, 12),
      leading: const Icon(Icons.height),
      title: Text(context.tr(pl: 'Rzędna końca odcinka', en: 'End elevation')),
      children: [
        FieldCaption(
          label: context.tr(pl: 'Rzędna początku', en: 'Start elevation'),
          builder: (label, _) => TextField(
            key: const ValueKey('slope-start-elevation'),
            controller: _elevationStart,
            keyboardType: numberKeyboard(signed: true),
            inputFormatters: numberInputFormatters(signed: true),
            decoration: InputDecoration(labelText: label, suffixText: 'm',
                border: const OutlineInputBorder()),
            onChanged: (_) { setState(() {}); _saveDraft(); },
          ),
        ),
        const SizedBox(height: 10),
        Align(alignment: AlignmentDirectional.centerStart, child: Text(context.tr(
          pl: 'Kierunek od początku do końca', en: 'Direction from start to end'))),
        Align(alignment: AlignmentDirectional.centerStart, child: Wrap(spacing: 8, children: [
          for (final falling in [true, false])
            ChoiceChip(
              label: Text(falling ? context.tr(pl: 'W dół', en: 'Downhill')
                  : context.tr(pl: 'W górę', en: 'Uphill')),
              selected: _downward == falling,
              onSelected: (_) { setState(() => _downward = falling); _saveDraft(); },
            ),
        ])),
        const SizedBox(height: 6),
        if (display != null)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('$display m', style: theme.textTheme.headlineSmall),
            subtitle: Text(context.tr(pl: 'Rzędna końca', en: 'End elevation')),
            trailing: IconButton(
              tooltip: context.tr(pl: 'Kopiuj rzędną', en: 'Copy elevation'),
              icon: const Icon(Icons.copy),
              onPressed: () => copyToClipboard(context, '$display m',
                  label: context.tr(pl: 'Rzędna końca', en: 'End elevation')),
            ),
          )
        else
          Align(alignment: AlignmentDirectional.centerStart, child: Text(
            rise == null ? context.tr(pl: 'Najpierw oblicz różnicę wysokości odcinka.',
                en: 'Calculate the height difference first.')
                : context.tr(pl: 'Wpisz rzędną początku w metrach.', en: 'Enter the start elevation in metres.'),
          )),
        Align(alignment: AlignmentDirectional.centerStart, child: Text(context.tr(
          pl: 'Obie rzędne odnieś do tego samego punktu przekroju, np. osi rury.',
          en: 'Use the same reference on both ends, such as the pipe centreline.'),
          style: theme.textTheme.bodySmall)),
      ],
    );
  }

  Widget _field(TextEditingController ctrl,
      {required String label,
      String? suffix,
      bool readOnly = false,
      String? helperText}) {
    return TextField(
      controller: ctrl,
      readOnly: readOnly,
      onChanged: (_) => _onInput(),
      keyboardType: numberKeyboard(),
      inputFormatters: numberInputFormatters(),
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
        helperText: helperText,
        helperMaxLines: 3,
        border: const OutlineInputBorder(),
        filled: readOnly,
      ),
    );
  }

  Widget _result(TextEditingController ctrl,
      {required String label, String suffix = 'mm'}) {
    return TextField(
      controller: ctrl,
      readOnly: true,
      style: Theme.of(context).textTheme.titleLarge?.copyWith(
        color: Theme.of(context).colorScheme.primary,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      decoration: InputDecoration(
        hintText: '—',
        floatingLabelBehavior: FloatingLabelBehavior.always,
        labelText: label,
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
      ),
    );
  }
}
