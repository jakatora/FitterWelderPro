import '../domain/fitter/pipe_slope.dart';
import '../domain/welding/pressure_conversion.dart';

/// Parse the entire raw query before punctuation folding. Missing units,
/// nominal sizes and extra numbers must not turn into physical dimensions.
typedef WorkshopInput = ({String id, Map<String, String> fields});
const _number = r'([0-9]{1,8}(?:[.,][0-9]{1,6})?)';
const _material =
    r'(ss\s*316l?|ss\s*304l?|aisi\s*316l?|aisi\s*304l?|cs|stal węglowa|stal weglowa|carbon steel|aluminium|aluminum|al)';
final _weight = RegExp(
    r'^(?:(?:ile wa[żz]y|waga|masa|ci[eę][żz]ar) (?:ta )?rur[ay]|pipe weight|weight of (?:a |the )?pipe|how much does (?:a |the |this )?pipe)'
    r'\s+(?:'
    '$_material'
    r'\s+)?(?:od\s*|[ø⌀]\s*)?'
    '$_number'
    r'\s*(?:mm\s*)?[x×]\s*'
    '$_number'
    r'\s*mm'
    r'(?:\s+(?:[x×]\s*|l\s*=?\s*|length\s+|o d[łl]ugo[śs]ci\s+)?'
    '$_number'
    r'\s*(mm|cm|m))?'
    r'(?:\s+'
    '$_material'
    r')?(?:\s+(\d{1,7})\s*(?:szt\.?|pcs|pieces))?(?:\s+weigh)?$',
    caseSensitive: false);
final _pressure = RegExp(
    r'^(?:(?:ile to|przelicz|convert|how much is|what is) )?'
    '$_number'
    r'\s*([a-zA-Z]+)\s+(?:to|in|na|w|ile to|ile|=)\s+([a-zA-Z]+)$',
    caseSensitive: false);
final _grade = RegExp(
    r'^(spadek|wznios|fall|rise|pipe fall|pipe rise)(?: rury)?\s+'
    r'(\d{1,4}\s*:\s*\d{1,6}|\d{1,4}(?:[.,]\d{1,6})?\s*%)'
    r'\s+(?:na|over|on)\s+'
    '$_number'
    r'\s*(mm|cm|m)$',
    caseSensitive: false);

String _decimal(String value) => value.replaceAll(',', '.');
// Decimal shift instead of converting e.g. 1.001 m to 1000.9999999999999.
String _mm(String raw, String unit) {
  final parts = _decimal(raw).split('.');
  final shift = switch (unit.toLowerCase()) { 'm' => 3, 'cm' => 1, _ => 0 };
  final fraction = (parts.length == 2 ? parts.last : '').padRight(shift, '0');
  final whole = int.parse(parts.first + fraction.substring(0, shift));
  final rest = fraction.substring(shift).replaceFirst(RegExp(r'0+$'), '');
  return rest.isEmpty ? '$whole' : '$whole.$rest';
}

String? _pressureUnit(String value) {
  if (value == 'mPa') return null;
  return switch (value.toLowerCase()) {
    'mpa' => 'MPa',
    'kpa' => 'kPa',
    'pa' => 'Pa',
    'psi' || 'bar' || 'mbar' || 'atm' => value.toLowerCase(),
    _ => null,
  };
}

WorkshopInput? parseWorkshopInput(String raw) {
  if (raw.length > 160) return null;
  final text = raw
      .trim()
      .replaceFirst(RegExp(r'\s*\?$'), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  final pressure = _pressure.firstMatch(text);
  if (pressure != null) {
    final from = _pressureUnit(pressure[2]!), to = _pressureUnit(pressure[3]!);
    final value = _decimal(pressure[1]!);
    if (from == null ||
        to == null ||
        from == to ||
        convertWelderPressure(double.parse(value), from)?[to] == null) {
      return null;
    }
    return (
      id: 'welder_calculators',
      fields: {'tab': 'pressure', 'from': from, 'to': to, 'value': value}
    );
  }
  final grade = _grade.firstMatch(text);
  if (grade != null) {
    final length = _mm(grade[3]!, grade[4]!);
    final slope = _decimal(grade[2]!.replaceAll(' ', '').replaceAll('%', ''));
    if (length == '0' || parsePipeSlopePercent(slope) == null) return null;
    final up = RegExp(r'rise|wznios', caseSensitive: false).hasMatch(grade[1]!);
    return (
      id: 'pipe_slope',
      fields: {
        'mode': 'length_to_rise',
        'length': length,
        'rise': '',
        'slope': slope,
        'start': '',
        'down': up ? '0' : '1'
      }
    );
  }
  final m = _weight.firstMatch(text);
  if (m == null || m[1] != null && m[6] != null) return null;
  final od = _decimal(m[2]!), wall = _decimal(m[3]!);
  if (double.parse(wall) <= 0 || double.parse(od) <= 2 * double.parse(wall)) {
    return null;
  }
  final length = m[4] == null ? '' : _mm(m[4]!, m[5]!);
  final qty = m[7] ?? '';
  if (length == '0' || qty != '' && (length == '' || int.parse(qty) == 0)) {
    return null;
  }
  final token = (m[1] ?? m[6] ?? '').toLowerCase();
  final material = switch (token) {
    '' => '',
    'cs' || 'stal węglowa' || 'stal weglowa' || 'carbon steel' => 'cs',
    'al' || 'aluminum' || 'aluminium' => 'al',
    _ => token.contains('304') ? 'ss304' : 'ss316',
  };
  return (
    id: 'pipe_weight',
    fields: {
      'od': od,
      'wall': wall,
      'length': length,
      'qty': qty,
      'material': material
    }
  );
}
