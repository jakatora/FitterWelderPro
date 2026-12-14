import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/fitter/unit_conversion.dart';
import '../domain/fitter/size_query.dart' show normalizeInchFractions;
import '../domain/spool_check/spool_units.dart'
    show parseSpoolInches, spoolInchFraction;
import '../i18n/app_language.dart';
import '../utils/clipboard_helper.dart';
import '../utils/decimal_input_text.dart';
import '../utils/haptic.dart';
import '../widgets/calculation_guide.dart';
import '../widgets/number_field.dart';

/// Offline conversions; all four original categories remain available.
class QuickConverterScreen extends StatefulWidget {
  const QuickConverterScreen({super.key});
  @override
  State<QuickConverterScreen> createState() => _QuickConverterScreenState();
}

class _QuickConverterScreenState extends State<QuickConverterScreen>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 4, vsync: this);
  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: workshopAppBar(
          context,
          title:
              Text(context.tr(pl: 'Konwerter jednostek', en: 'Unit converter')),
          bottom: TabBar(
              controller: _tabs,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelPadding: const EdgeInsets.symmetric(horizontal: 10),
              tabs: [
                Tab(text: context.tr(pl: 'Długość', en: 'Length')),
                Tab(text: context.tr(pl: 'Temperatura', en: 'Temperature')),
                Tab(text: context.tr(pl: 'Ciśnienie', en: 'Pressure')),
                Tab(text: context.tr(pl: 'Przepływ gazu', en: 'Gas flow')),
              ]),
        ),
        body: SafeArea(
            top: false,
            child: TabBarView(controller: _tabs, children: [
              for (final kind in _Kind.values)
                _ConversionTab(key: ValueKey(kind), kind: kind),
            ])),
      );
}

enum _Kind { length, temperature, pressure, flow }

// Units, factors (NIST SP 811 App. B) and the conversions themselves live in
// lib/domain/fitter/unit_conversion.dart; this screen only parses, formats
// and explains. Units are kept as their screen symbols ('mm', 'in', '°C'…).
final _decimal = RegExp(r'^[+-]?(?:\d+(?:[.,]\d*)?|[.,]\d+)$');

double? _parse(String text) {
  final value = text.trim();
  if (!_decimal.hasMatch(value)) return null;
  // The shape was validated above, so the shared parser can only refuse it
  // as non-finite — a 300-digit paste. Keep that as infinity so the screen
  // says "out of range" rather than "not a number".
  return parseDecimal(value) ?? double.infinity;
}

// Preserve invalid pastes so a failed edit cannot leave an older result
// available for copying. Mixed feet and inches keep internal spaces.
final _numericInput = NumberInputFormatter(signed: true);
final _converterInput = TextInputFormatter.withFunction((oldValue, newValue) {
  final normalized = _numericInput.normalise(newValue);
  if (normalized.text.isEmpty || _decimal.hasMatch(normalized.text)) {
    return normalized;
  }
  return newValue;
});

String _fmt(double value) {
  // Preserve useful fractions at large dimensions and don't display a
  // small but nonzero measurement as zero.
  if (value != 0 && (value.abs() < .001 || value.abs() >= 1e9)) {
    return value.toStringAsExponential(6);
  }
  if (value.abs() < 1 && value != 0) {
    var formatted = value.toStringAsFixed(6);
    while (formatted.endsWith('0') &&
        formatted.length - formatted.indexOf('.') > 4) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    return formatted;
  }
  return (value == 0 ? 0.0 : value).toStringAsFixed(3);
}

String _label(String unit) => unit == 'in' ? 'in (")' : unit;

class _ConversionTab extends StatefulWidget {
  const _ConversionTab({super.key, required this.kind});
  final _Kind kind;
  @override
  State<_ConversionTab> createState() => _ConversionTabState();
}

class _ConversionTabState extends State<_ConversionTab>
    with AutomaticKeepAliveClientMixin {
  bool get _inches => widget.kind == _Kind.length && _src == 'in';

  double? get _inputValue {
    final decimal = _parse(_ctrl.text);
    return decimal ?? (_inches ? _asInches : null);
  }

  double? get _asInches => _ctrl.text.length > 256
      ? null
      : parseSpoolInches(
          normalizeInchFractions(_ctrl.text).replaceAll('”', '"'));

  final _ctrl = TextEditingController();
  late String _src = _units.first;
  @override
  bool get wantKeepAlive => true;

  int _divisions = 16;
  final _scroll = ScrollController();

  String _reading(String unit, double value) {
    if (widget.kind == _Kind.length &&
        value.abs() >= .001 &&
        value.abs() < 1e9) {
      return value
          .toStringAsFixed(unit == 'm'
              ? 9
              : unit == 'cm'
                  ? 7
                  : 6)
          .replaceFirstMapped(RegExp(r'(\.\d{3}\d*?)0+$'), (m) => m[1]!);
    }
    return _fmt(value);
  }

  void _useResult(String unit, double value) {
    if (unit == _src || !value.isFinite) return;
    FocusScope.of(context).unfocus();
    final converted = decimalInputText(value);
    setState(() {
      _src = unit;
      _ctrl.value = TextEditingValue(
          text: converted,
          selection: TextSelection.collapsed(offset: converted.length));
    });
    if (_scroll.hasClients) {
      _scroll.animateTo(0,
          duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
  }

  String _markText(TapeMark mark) {
    final inch = mark.inches;
    final feet = inch ~/ 12;
    final remainder = inch - feet * 12;
    final f = spoolInchFraction(remainder)!;
    final label = feet == 0
        ? '$f″'
        : remainder == 0
            ? '$feet′'
            : '$feet′ $f″';
    return mark.exact ? label : '≈ $label';
  }

  String _deviation(TapeMark mark) {
    if (mark.exact) {
      return context.tr(pl: 'Dokładny wymiar', en: 'Exact measurement');
    }
    final delta = mark.errorMm.abs();
    final amount = delta < .000001
        ? '< 0.000001'
        : guideNumber(double.parse(delta.toStringAsFixed(6)));
    final mm = context.language == AppLanguage.pl
        ? amount.replaceAll('.', ',')
        : amount;
    return mark.errorMm > 0
        ? context.tr(pl: 'Dłużej o $mm mm', en: 'Longer by $mm mm')
        : context.tr(pl: 'Krócej o $mm mm', en: 'Shorter by $mm mm');
  }

  String get _tapeLabel => context.tr(pl: 'Miarka calowa', en: 'Inch tape');

  Widget _tape(double mm) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mark = TapeMark.nearest(mm, _divisions);
    return DecoratedBox(
        key: const ValueKey('converter-tape'),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: scheme.primaryContainer),
        child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Icon(Icons.straighten, color: scheme.onPrimaryContainer),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(_tapeLabel,
                            style: theme.textTheme.titleMedium
                                ?.copyWith(color: scheme.onPrimaryContainer))),
                  ]),
                  const SizedBox(height: 4),
                  Wrap(spacing: 8, runSpacing: 2, children: [
                    for (final div in [16, 32, 64])
                      ChoiceChip(
                        key: ValueKey('tape-$div'),
                        label: Text('1/$div″'),
                        selected: _divisions == div,
                        selectedColor: scheme.primary,
                        labelStyle: TextStyle(
                            color: _divisions == div
                                ? scheme.onPrimary
                                : scheme.onSurface,
                            fontWeight: _divisions == div
                                ? FontWeight.w700
                                : FontWeight.w500),
                        showCheckmark: false,
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        onSelected: (_) => setState(() => _divisions = div),
                      ),
                  ]),
                  if (mark == null)
                    Text(
                        context.tr(
                            pl:
                                'Wymiar mniejszy niż połowa działki. Użyj dokładniejszej miarki.',
                            en:
                                'Less than half a division. Use a finer scale.'),
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: scheme.onPrimaryContainer))
                  else ...[
                    Text(_markText(mark),
                        style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: scheme.onPrimaryContainer)),
                    Text(_deviation(mark),
                        style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onPrimaryContainer,
                            fontWeight: FontWeight.w600)),
                  ],
                ])));
  }

  Future<void> _copyAll(Map<String, double> results) async {
    final mm = results['mm'];
    final mark = mm == null ? null : TapeMark.nearest(mm, _divisions);
    final original = _ctrl.text.trim();
    final input = _inches && _parse(original) == null
        ? '$original (in)'
        : '$original $_src';
    final lines = [
      context.tr(pl: 'Wpisano: $input', en: 'Input: $input'),
      for (final entry in results.entries)
        '${entry.key} = ${_reading(entry.key, entry.value)}',
      if (mark != null)
        '$_tapeLabel 1/$_divisions″ · ${_markText(mark)} · ${_deviation(mark)}',
    ];
    await copyToClipboard(context, lines.join('\n'),
        confirmationLabel: context.tr(
            pl: 'Skopiowano wyniki z jednostkami',
            en: 'Results copied with units'));
  }

  List<MeasureUnit> get _unitValues {
    switch (widget.kind) {
      case _Kind.length:
        return LengthUnit.values;
      case _Kind.temperature:
        return TemperatureUnit.values;
      case _Kind.pressure:
        return PressureUnit.values;
      case _Kind.flow:
        return FlowUnit.values;
    }
  }

  List<String> get _units => [for (final unit in _unitValues) unit.symbol];

  void _clear() {
    Haptic.tap();
    setState(() {
      _ctrl.clear();
      _divisions = 16;
      _src = _units.first;
    });
  }

  /// [value] in the selected unit → every unit of this tab (or the reason it
  /// is refused), from the domain conversion.
  ConversionTable<MeasureUnit> _convert(double value) {
    switch (widget.kind) {
      case _Kind.length:
        return convertLengthAll(value, LengthUnit.fromSymbol(_src)!);
      case _Kind.temperature:
        return convertTemperatureAll(value, TemperatureUnit.fromSymbol(_src)!);
      case _Kind.pressure:
        return convertPressureAll(value, PressureUnit.fromSymbol(_src)!);
      case _Kind.flow:
        return convertFlowAll(value, FlowUnit.fromSymbol(_src)!);
    }
  }

  static Map<String, double> _bySymbol(ConversionTable<MeasureUnit> table) =>
      {for (final e in table.values.entries) e.key.symbol: e.value};

  // Actual and standardized flow are different quantities: see FlowUnit.
  bool get _srcIsStandardFlow => FlowUnit.fromSymbol(_src)!.standard;

  String? _error(double? value, ConversionIssue? issue) {
    if (_ctrl.text.trim().isEmpty) return null;
    if (value == null) {
      if (widget.kind == _Kind.length && !_inches && _asInches != null) {
        return context.tr(
            pl: 'Czy to wymiar w calach?', en: 'Is this an inch measurement?');
      }
      if (_inches) {
        return context.tr(
            pl: 'Wpisz cale, np. 2 3/8, lub stopy i cale, np. 4′ 2 1/2″.',
            en: 'Enter inches, e.g. 2 3/8, or feet and inches, e.g. 4′ 2 1/2″.');
      }
      return context.tr(
          pl: 'Wpisz liczbę z jednym przecinkiem lub kropką, bez jednostki.',
          en: 'Enter a number with one decimal separator, without a unit.');
    }
    switch (issue) {
      case null:
        return null;
      case ConversionIssue.outOfRange:
        return context.tr(
            pl: 'Wartość poza zakresem. Sprawdź liczbę i jednostkę.',
            en: 'Value out of range. Check the number and unit.');
      case ConversionIssue.belowAbsoluteZero:
        final floor = TemperatureUnit.fromSymbol(_src)!.absoluteZero;
        return context.tr(
            pl: 'Temperatura nie może być niższa niż $floor $_src (zero absolutne).',
            en: 'Temperature cannot be below $floor $_src (absolute zero).');
      case ConversionIssue.negative:
        return context.tr(
            pl: 'Ten przelicznik obsługuje wartości od 0. Sprawdź znak.',
            en: 'This converter accepts values from 0. Check the sign.');
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final value = _inputValue;
    final conversion = value == null ? null : _convert(value);
    final error = _error(value, conversion?.issue);
    final valid = value != null && error == null;
    final results = valid ? _bySymbol(conversion!) : const <String, double>{};
    final inch = widget.kind == _Kind.length ? results['in'] : null;
    final fraction = inch != null &&
            TapeMark.nearest(results['mm']!, _divisions)?.exact == true
        ? spoolInchFraction(inch)
        : null;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      child: Center(
          child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _input(error),
          if (widget.kind == _Kind.length &&
              !_inches &&
              value == null &&
              _asInches != null)
            TextButton.icon(
                key: const ValueKey('as-inches'),
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  setState(() => _src = 'in');
                },
                icon: const Icon(Icons.straighten),
                label: Text(context.tr(
                    pl: 'Odczytaj jako cale', en: 'Read as inches'))),
          const SizedBox(height: 12),
          if (valid) ...[
            Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                children: [
                  Text(context.tr(pl: 'Wyniki', en: 'Results'),
                      style: theme.textTheme.titleMedium),
                  TextButton.icon(
                    key: const ValueKey('converter-copy-all'),
                    onPressed: () => _copyAll(results),
                    icon: const Icon(Icons.copy_all_outlined),
                    label: Text(context.tr(
                        pl: 'Kopiuj z jednostkami', en: 'Copy with units')),
                  ),
                ]),
            Card.outlined(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                for (final entry in results.entries) ...[
                  if (entry.key != results.keys.first) const Divider(height: 1),
                  _ResultRow(
                      unit: _label(entry.key),
                      value: _reading(entry.key, entry.value),
                      onUse: entry.key == _src
                          ? null
                          : () => _useResult(entry.key, entry.value),
                      fraction: entry.key == 'in' &&
                              fraction != null &&
                              fraction.contains('/')
                          ? '$fraction″'
                          : null),
                ],
              ]),
            ),
            const SizedBox(height: 8),
            Text(
                context.tr(
                    pl: 'Dotknij wyniku, aby użyć go jako wartości wejściowej. Ikona kopiuje wyświetloną liczbę po zaokrągleniu.',
                    en: 'Tap a result to use it as input. The icon copies the rounded number shown.'),
                style: theme.textTheme.bodySmall),
            if (inch != null && inch > 0 && results['mm']! <= 1e9) ...[
              const SizedBox(height: 12),
              _tape(results['mm']!),
            ],
          ] else if (error == null)
            Text(
                context.tr(
                    pl: _inches
                        ? 'Wpisz ułamek lub stopy i cale, np. 4′ 2 1/2″.'
                        : widget.kind == _Kind.length
                            ? 'Wybierz „in”, aby wpisać stopy i cale.'
                            : 'Wpisz wartość, aby ją przeliczyć.',
                    en: _inches
                        ? 'Enter a fraction or feet and inches, e.g. 4′ 2 1/2″.'
                        : widget.kind == _Kind.length
                            ? 'Choose in for fractions or feet and inches.'
                            : 'Enter a value to convert.'),
                style: theme.textTheme.bodyMedium),
          if (widget.kind == _Kind.flow) ...[
            const SizedBox(height: 16),
            Text(
                context.tr(
                    pl: _srcIsStandardFlow
                        ? 'Przepływ standardowy. Dla slpm i scfh przyjmujemy te same warunki odniesienia.'
                        : 'Przepływ rzeczywisty. Do przeliczenia na slpm lub scfh potrzebne są warunki pomiaru i odniesienia.',
                    en: _srcIsStandardFlow
                        ? 'Standard flow. Both slpm and scfh use the same reference conditions here.'
                        : 'Actual flow. Conversion to slpm or scfh requires measurement and reference conditions.'),
                style: theme.textTheme.bodyMedium),
          ],
          const SizedBox(height: 24),
          _guide(valid ? value : null, valid ? results : null),
        ]),
      )),
    );
  }

  Widget _input(String? error) {
    final valueField = TextField(
      controller: _ctrl,
      // Never filter a pasted '-10' into a different, valid number '10':
      // the minus key is only on the temperature keyboard, but every tab
      // ACCEPTS '-' so a pasted negative stays visible and gets its error.
      keyboardType: _inches
          ? TextInputType.text
          : numberKeyboard(signed: widget.kind == _Kind.temperature),
      autocorrect: false,
      enableSuggestions: false,
      inputFormatters: _inches ? null : [_converterInput],
      textInputAction: TextInputAction.done,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
          labelText: context.tr(pl: 'Wartość', en: 'Value'),
          suffixText: _src,
          hintText:
              _inches ? context.tr(pl: 'np. 2 3/8', en: 'e.g. 2 3/8') : null,
          errorText: error,
          errorMaxLines: 4,
          border: const OutlineInputBorder()),
    );
    final unitField = DropdownButtonFormField<String>(
      key: ValueKey(_src),
      initialValue: _src,
      isExpanded: true,
      decoration: InputDecoration(
          labelText: context.tr(pl: 'Jednostka wejściowa', en: 'Input unit'),
          border: const OutlineInputBorder()),
      items: [
        for (final unit in _units)
          DropdownMenuItem(value: unit, child: Text(unit))
      ],
      onChanged: (unit) {
        if (unit == null) return;
        Haptic.tap();
        setState(() => _src = unit);
      },
    );
    final reset = IconButton(
        tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
        icon: const Icon(Icons.refresh),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        onPressed: _clear);
    return LayoutBuilder(builder: (context, constraints) {
      final stacked = constraints.maxWidth < 520 ||
          MediaQuery.textScalerOf(context).scale(16) > 24;
      if (stacked) {
        return Column(children: [
          valueField,
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: unitField),
            const SizedBox(width: 8),
            reset
          ])
        ]);
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: valueField),
        const SizedBox(width: 16),
        Expanded(child: unitField),
        const SizedBox(width: 8),
        reset
      ]);
    });
  }

  // Suppress binary tails in worked examples without changing calculations.
  String _step(double value) {
    final compact = double.parse(value.toStringAsPrecision(15));
    return guideNumber(compact.isFinite ? compact : value);
  }

  Widget _guide(double? value, Map<String, double>? results) {
    final hasResult = value != null;
    final sample = value ??
        switch (widget.kind) {
          _Kind.length => 25.4,
          _Kind.temperature => 100.0,
          _Kind.pressure => 2.0,
          _Kind.flow => 10.0,
        };
    final converted = results ?? _bySymbol(_convert(sample));
    final input = _step(sample);
    late String inputs;
    late String caution;
    late List<String> steps;
    switch (widget.kind) {
      case _Kind.length:
        final factor = guideNumber(LengthUnit.fromSymbol(_src)!.toMm);
        final mm = _reading('mm', converted['mm']!);
        inputs = context.tr(
            pl: 'Wybierz jednostkę odczytaną z rysunku. 1 cal (in) = 25,4 mm; 1 stopa (ft) = 304,8 mm.',
            en: 'Select the unit used on the drawing. 1 inch (in) = 25.4 mm; 1 foot (ft) = 304.8 mm.');
        steps = [
          '$input $_src × $factor mm/$_src = $mm mm',
          '${_step(converted['mm']!)} / 25.4 = ${_reading('in', converted['in']!)} in'
        ];
        caution = context.tr(
            pl: 'DN jest oznaczeniem nominalnym, nie zmierzoną średnicą. Nie przeliczaj DN jak długości w mm.',
            en: 'DN is a nominal designation, not a measured diameter. Do not convert DN as a length in mm.');
      case _Kind.temperature:
        final formula = switch (_src) {
          '°C' => '$input + 273.15',
          '°F' => '($input + 459.67) / 1.8',
          _ => input
        };
        final kelvin = _step(converted['K']!);
        inputs = context.tr(
            pl: 'Wybierz skalę podaną w dokumentacji. Przeliczamy temperaturę, nie różnicę temperatur.',
            en: 'Select the scale used in the documentation. This converts a temperature, not a temperature difference.');
        steps = [
          '$formula = $kelvin K',
          '$kelvin − 273.15 = ${_fmt(converted['°C']!)} °C'
        ];
        caution = context.tr(
            pl: 'Zero absolutne to 0 K = −273,15 °C = −459,67 °F. Konwerter nie dobiera temperatury podgrzewania — sprawdź WPS.',
            en: 'Absolute zero is 0 K = −273.15 °C = −459.67 °F. The converter does not select a preheat temperature — check the WPS.');
      case _Kind.pressure:
        final factor = guideNumber(PressureUnit.fromSymbol(_src)!.toBar);
        final bar = _step(converted['bar']!);
        inputs = context.tr(
            pl: 'Wybierz jednostkę odczytaną z dokumentacji lub manometru. 1 MPa = 10 bar; 1 bar = 100 kPa.',
            en: 'Select the unit from the documentation or pressure gauge. 1 MPa = 10 bar; 1 bar = 100 kPa.');
        steps = [
          '$input $_src × $factor bar/$_src = $bar bar',
          '$bar / 10 = ${_fmt(converted['MPa']!)} MPa'
        ];
        caution = context.tr(
            pl: 'Przeliczamy tylko jednostkę, nie punkt odniesienia: ciśnienie względne nie staje się absolutnym. Wartości nieujemne. Ciśnienie próby określa dokumentacja.',
            en: 'Only the unit changes, not the reference: gauge pressure does not become absolute pressure. Non-negative values only. Test pressure comes from the documentation.');
      case _Kind.flow:
        final litreUnit = _srcIsStandardFlow ? 'slpm' : 'l/min';
        final feetUnit = _srcIsStandardFlow ? 'scfh' : 'cfh';
        final factor = guideNumber(FlowUnit.fromSymbol(_src)!.toLpm);
        final lpm = _step(converted[litreUnit]!);
        inputs = context.tr(
            pl: 'Przepisz dokładną jednostkę z przepływomierza. Litera „s” oznacza przepływ sprowadzony do warunków standardowych urządzenia.',
            en: 'Use the exact unit on the flow meter. The letter “s” means flow referenced to the instrument’s standard conditions.');
        steps = [
          '$input $_src × $factor $litreUnit/$_src = $lpm $litreUnit',
          '$lpm / ${guideNumber(FlowUnit.cfh.toLpm)} = ${_fmt(converted[feetUnit]!)} $feetUnit'
        ];
        caution = context.tr(
            pl: 'Przeliczenie między slpm i scfh zakłada te same warunki odniesienia. Sprawdź gaz i kalibrację urządzenia. Dobór przepływu osłonowego wynika z WPS, nie z konwertera.',
            en: 'Conversion between slpm and scfh assumes identical reference conditions. Check the gas and instrument calibration. Shielding flow selection comes from the WPS, not this converter.');
    }
    return CalculationGuide(
        inputs: inputs, steps: steps, caution: caution, hasResult: hasResult);
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow(
      {required this.unit,
      required this.value,
      required this.onUse,
      this.fraction});
  final String? fraction;
  final String unit;
  final String value;
  final VoidCallback? onUse;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = onUse == null;
    final unitLabel = Text(unit,
        style: theme.textTheme.titleSmall?.copyWith(
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
            fontWeight: FontWeight.w700));
    final number = Text(value,
        style: theme.textTheme.titleMedium?.copyWith(
            color: selected ? scheme.primary : scheme.onSurface,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()]));
    final colors = selected
        ? scheme.primaryContainer.withValues(alpha: .45)
        : Colors.transparent;
    return ColoredBox(
        color: colors,
        child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            child: Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                    CopyOnLongPress(
                        onTap: onUse,
                        value: value,
                        label: unit,
                        child: LayoutBuilder(builder: (context, c) {
                          final width = c.maxWidth *
                              14 /
                              MediaQuery.textScalerOf(context).scale(14);
                          final compact =
                              width < 195 || value.length * 10 + 86 > width;
                          return compact
                              ? SizedBox(
                                  width: double.infinity,
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        unitLabel,
                                        number,
                                      ]))
                              : Row(children: [
                                  SizedBox(width: 76, child: unitLabel),
                                  Expanded(child: number),
                                ]);
                        })),
                    if (fraction != null)
                      Text(
                          context.tr(
                              pl: 'Na miarce: $fraction',
                              en: 'On the tape: $fraction'),
                          style: theme.textTheme.bodyMedium),
                  ])),
              IconButton(
                  tooltip: context.tr(pl: 'Kopiuj $unit', en: 'Copy $unit'),
                  icon: const Icon(Icons.content_copy_outlined, size: 21),
                  constraints:
                      const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: () =>
                      copyToClipboard(context, value, label: unit)),
            ])));
  }
}
