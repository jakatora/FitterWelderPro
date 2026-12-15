import '../../utils/decimal_parse.dart';
import 'heat_input.dart';
import 'pressure_conversion.dart';
import 'welder_calculator_input.dart';

/// Rebuild a preview from checked inputs, never a stored verdict. A WPS
/// selection and a live cylinder gauge reading must be checked afresh.
typedef WeldPreview = ({String en, String pl});

String _display(double value, int digits) {
  final s = value.toStringAsFixed(digits);
  if (value != 0 && double.tryParse(s) == 0) {
    return value.toStringAsPrecision(4);
  }
  return s.contains('e') || !s.contains('.')
      ? s
      : s.replaceFirst(RegExp(r'\.?0+$'), '');
}

WeldPreview? heatPreview(Map<String, String> f) {
  if (f.keys.join(' ') !=
      'amps arc bead eta process speed standard unit volts') {
    return null;
  }
  final process =
      {for (final p in WeldingProcess.values) p.code: p}[f['process']];
  final standard = HeatInputStandard.values.asNameMap()[f['standard']];
  final unit = HeatInputUnit.values.asNameMap()[f['unit']];
  if (process == null || standard == null || unit == null) return null;
  final en = standard == HeatInputStandard.en1011;
  if (!en && f['eta'] != '') return null;
  final efficiency =
      f['eta'] == '' ? process.thermalEfficiency : parseDecimal(f['eta']);
  if (efficiency == null) return null;
  final measured = f['speed'] == '';
  if (!measured && (f['arc'] != '' || f['bead'] != '')) return null;
  final speed = measured
      ? travelSpeedMmPerMin(
          lengthMm: parseDecimal(f['bead']) ?? 0,
          seconds: parseDecimal(f['arc']) ?? 0)
      : parseDecimal(f['speed']);
  final result = heatInputKJPerMm(
      volts: parseDecimal(f['volts']) ?? 0,
      amps: parseDecimal(f['amps']) ?? 0,
      travelMmPerMin: speed ?? 0,
      standard: standard,
      efficiency: efficiency);
  if (result == null || !unit.fromKjPerMm(result).isFinite) return null;
  final value = unit.format(result);
  final convention = en ? 'EN 1011-1' : 'ASME IX';
  final speedText =
      measured ? "${f['bead']} mm / ${f['arc']} s" : "${f['speed']} mm/min";
  final readout =
      "${process.euName} · $convention · ${f['volts']} V · ${f['amps']} A · $speedText · $value ${unit.label}";
  return (en: readout, pl: readout);
}

WeldPreview? welderPreview(Map<String, String> f) {
  try {
    switch (f['tab']) {
      case 'pressure':
        if (!{'from tab value', 'from tab to value'}.contains(f.keys.join(' '))) {
          return null;
        }
        final pressure = PressureCalculatorInput.fromFields({
          'tab': 'pressure', 'from': f['from'], 'value': parseDecimal(f['value'])
        });
        final target = f['to'] ?? (f['from'] == 'bar' ? 'psi' : 'bar');
        if (target == f['from'] || !pressure.results.containsKey(target)) {
          return null;
        }
        final display = formatWelderPressure(pressure.results[target]!, target);
        final compact = display.contains('.') && !display.contains('e')
            ? display.replaceFirst(RegExp(r'\.?0+$'), '')
            : display;
        final text = "${f['value']} ${f['from']} ≈ $compact $target";
        return (en: text, pl: text);
      case 'purge':
        if (f.length != PurgeCalculatorInput.keys.length + 1 ||
            !f.keys.toSet().containsAll(PurgeCalculatorInput.keys)) {
          return null;
        }
        final purge = PurgeCalculatorInput.fromFields({
          'tab': 'purge',
          for (final k in PurgeCalculatorInput.keys) k: parseDecimal(f[k])
        });
        if (purge.values['initial_ppm']! > 1000000) return null;
        final seconds = purge.estimate.timeSec;
        final duration =
            seconds >= 1e12 ? _display(seconds, 3) : seconds.ceil();
        final text =
            "${f['od_mm']} × ${f['wall_mm']} mm · ${f['flow_lpm']} L/min · ${f['target_ppm']} ppm · ~$duration s";
        return (en: text, pl: text);
      case 'gas':
        final keys = {...GasCalculatorInput.keys}..remove('current_bar');
        final expected = {...keys, 'tab', 'purge_seconds'};
        if (f.length != expected.length || !expected.containsAll(f.keys)) {
          return null;
        }
        final values = <String, double>{};
        for (final key in keys) {
          final v = f[key] == '' &&
                  GasCalculatorInput.defaults.containsKey(key) &&
                  !{'water_l', 'fill_bar'}.contains(key)
              ? 0.0
              : parseDecimal(f[key]);
          if (v == null || v < 0) return null;
          values[key] = v;
        }
        final seconds =
            f['purge_seconds'] == '' ? 0.0 : parseDecimal(f['purge_seconds']);
        if (seconds == null ||
            seconds < 0 ||
            seconds >= 60 ||
            seconds != seconds.truncateToDouble() ||
            values['welds'] != values['welds']!.truncateToDouble()) {
          return null;
        }
        values['purge_minutes'] = values['purge_minutes']! + seconds / 60;
        final gas = GasCalculatorInput.fromFields({'tab': 'gas', ...values});
        if (gas.bottles >= 1e12 || gas.bottles <= 0) return null;
        final value =
            "${f['welds']} × ${f['weld_minutes']} min · ${f['torch_lpm']} L/min · ${_display(gas.consumption.totalL, 3)} L";
        return gas.consumption.purgeL > 0
            ? (en: '$value incl. purge', pl: '$value z formowaniem')
            : (en: value, pl: value);
      default:
        return null;
    }
  } on FormatException {
    return null;
  }
}
