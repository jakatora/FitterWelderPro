/// Lossless finite number text for fields which accept decimals but reject
/// exponent notation. Ordinary input spelling (including .0) is preserved.
String decimalInputText(double value) {
  if (!value.isFinite) {
    throw ArgumentError.value(value, 'value', 'expected a finite number');
  }
  final text = value.toString();
  if (!text.contains('e')) return text;
  final negative = text.startsWith('-');
  final parts = (negative ? text.substring(1) : text).split('e');
  final mantissa = parts[0], exponent = int.parse(parts[1]);
  final point = mantissa.indexOf('.');
  final digits = mantissa.replaceAll('.', '');
  final split = (point < 0 ? mantissa.length : point) + exponent;
  final String expanded;
  if (split <= 0) {
    expanded = '0.${'0' * -split}$digits';
  } else if (split >= digits.length) {
    expanded = '$digits${'0' * (split - digits.length)}';
  } else {
    expanded = '${digits.substring(0, split)}.${digits.substring(split)}';
  }
  return negative ? '-$expanded' : expanded;
}

/// Shop-floor display of a stored number. A damaged database row can carry
/// NaN or Infinity; those print as an em dash instead of throwing and taking
/// the project list, cut list or BOM down with them.
String decimalDisplayText(double value, {bool stripTrailingZero = false}) {
  if (!value.isFinite) return '—';
  final text = decimalInputText(value);
  return stripTrailingZero ? text.replaceFirst(RegExp(r'\.0$'), '') : text;
}

/// Nesting and layout need a finite length. Corrupt stock / kerf / gap
/// values fall back to the same defaults [Project.fromRow] uses for a
/// missing column, so one bad row cannot block the whole cut plan.
double finiteOr(double value, double fallback) =>
    value.isFinite ? value : fallback;

/// Displays the absolute difference at the decimal precision of both readings.
/// Integer subtraction avoids showing binary rounding tails such as
/// 0.03999999999999915 when the user entered -20.04 and -20.
String decimalDifferenceText(double start, double end) {
  final first = decimalInputText(start).split('.');
  final second = decimalInputText(end).split('.');
  final a = first.length == 2 ? first.last : '';
  final b = second.length == 2 ? second.last : '';
  final places = a.length > b.length ? a.length : b.length;
  final scaledStart = BigInt.parse(first.first + a.padRight(places, '0'));
  final scaledEnd = BigInt.parse(second.first + b.padRight(places, '0'));
  final digits =
      (scaledEnd - scaledStart).abs().toString().padLeft(places + 1, '0');
  if (places == 0) return '$digits.0';
  final point = digits.length - places;
  final fraction = digits.substring(point).replaceFirst(RegExp(r'0+$'), '');
  return '${digits.substring(0, point)}.${fraction.isEmpty ? '0' : fraction}';
}
