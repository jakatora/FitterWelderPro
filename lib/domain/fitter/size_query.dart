// Search-box matching for pipe-size tables (elbow take-outs, schedules…).
//
// A fitter types the size the way it is written on the ISO or said on site:
// `DN50`, `DN 50`, `50`, `2"`, `2 cale`, `2 in`, `1 1/2"`, `1-1/2"`, `1,5"`.
// Plain numbers keep the old substring behaviour (typing `5` → DN50, DN500…);
// anything with an inch marker is compared to the NPS value exactly, so `2"`
// finds NPS 2 only (not 1/2 or 1 1/2).

import '../../utils/decimal_parse.dart';

/// Inch markers: " '' ″ ” in inch inches cal cala cale cali.
final RegExp _inchSuffix = RegExp(
  r'''^(.*?)\s*(?:"|''|″|”|in\.?|inch(?:es)?|cal[aei]?)$''',
);

/// NPS text ("1 1/2", "3/4", "2", "1-1/2", "1.5", "1,5", `2"`) → inches, or
/// null when it is not a size.
double? parseNpsInches(String text) {
  // Pasted malformed values should never crash live table filtering.
  if (text.length > 128) return null;
  var t = text.trim();
  if (t.endsWith('"') || t.endsWith('″') || t.endsWith('”')) {
    t = t.substring(0, t.length - 1).trimRight();
  }
  if (RegExp(r'["″”]').hasMatch(t)) return null;
  if (t.isEmpty) return null;
  t = t.replaceAll(',', '.');
  // "1-1/2" / "1 1/2"
  final mixed =
      RegExp(r'^(\d+)(?:\s*-\s*|\s+)(\d+)\s*/\s*(\d+)$').firstMatch(t);
  if (mixed != null) {
    final whole = int.tryParse(mixed.group(1)!);
    final numerator = int.tryParse(mixed.group(2)!);
    final den = int.tryParse(mixed.group(3)!);
    if (whole == null || numerator == null || den == null || den == 0) {
      return null;
    }
    return whole + numerator / den;
  }
  final frac = RegExp(r'^(\d+)\s*/\s*(\d+)$').firstMatch(t);
  if (frac != null) {
    final numerator = int.tryParse(frac.group(1)!);
    final den = int.tryParse(frac.group(2)!);
    if (numerator == null || den == null || den == 0) return null;
    return numerator / den;
  }
  if (RegExp(r'^\d+(\.\d+)?$').hasMatch(t)) {
    final value = double.tryParse(t);
    return value != null && value.isFinite ? value : null;
  }
  return null;
}

/// An OD with a unit, diameter symbol or decimal separator never means a
/// partial DN or an elbow radius. Do not select a neighbouring OD.
final _outsideDiameter = RegExp(
  r'^(?:(?:od|[ø⌀])\s*)?(\d+(?:[.,]\d+)?)\s*(?:mm)?$',
);

/// A table can prefer a complete DN while still supporting type-ahead for
/// a prefix that has no exact row.
int? markedDn(String query) {
  final m =
      RegExp(r'^dn\s*(\d+)$', caseSensitive: false).firstMatch(query.trim());
  return m == null ? null : int.tryParse(m[1]!);
}

String normalizeInchFractions(String q) {
  const values = {
    '½': '1/2',
    '¼': '1/4',
    '¾': '3/4',
    '⅛': '1/8',
    '⅜': '3/8',
    '⅝': '5/8',
    '⅞': '7/8'
  };
  return q
      .replaceAll(RegExp('[‑–‐]'), '-')
      .replaceAll('⁄', '/')
      .replaceAllMapped(RegExp('[½¼¾⅛⅜⅝⅞]'), (m) => ' ${values[m[0]]}')
      .trim();
}

bool sizeQueryMatches(String query,
    {required int dn, required String nps, double? odMm}) {
  if (query.length > 256) return false;
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  if (q.startsWith('dn')) {
    if (q == 'dn') return true;
    final digits = markedDn(q);
    return digits != null && '$dn'.startsWith('$digits');
  }
  final explicitNps = q.startsWith('nps');
  final number = normalizeInchFractions(explicitNps ? q.substring(3).trim() : q);
  final inch = _inchSuffix.firstMatch(number);
  if (explicitNps || inch != null || number.contains('/')) {
    final text = inch?.group(1) ?? number;
    if (RegExp(r'''["″”']''').hasMatch(text) || text.contains('--')) {
      return false;
    }
    final want = parseNpsInches(text);
    final have = parseNpsInches(nps);
    return want != null && have != null && want == have;
  }
  if (RegExp(r'^\d+$').hasMatch(q)) {
    return '$dn'.contains(q) || nps.contains(q);
  }
  final od = _outsideDiameter.firstMatch(q);
  return od != null && odMm != null && parseDecimal(od[1]) == odMm;
}

final _tubeDimensions = RegExp(
  r'^(?:(?:od|[ø⌀])\s*)?(\d+(?:[.,]\d+)?)\s*(?:mm)?\s*[x×*]\s*(\d+(?:[.,]\d+)?)\s*(?:mm)?$',
);

/// Hygienic tube is sized by actual OD (BPE) or a DIN label. Do not equate
/// nominal pipe size with tube OD, or round an OD to a different size.
bool sanitarySizeMatches(String query,
    {required String size, required double odMm, required double wallMm}) {
  if (query.length > 128) return false;
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final dn = markedDn(size);
  if (q.startsWith('dn')) {
    return dn != null && (q == 'dn' || markedDn(q) == dn);
  }
  final pair = _tubeDimensions.firstMatch(q);
  if (pair != null) {
    return parseDecimal(pair[1]) == odMm && parseDecimal(pair[2]) == wallMm;
  }
  final od = _outsideDiameter.firstMatch(q);
  if (od != null) {
    if (parseDecimal(od[1]) == odMm) return true;
    if (!RegExp(r'^\d+$').hasMatch(q)) return false;
    return dn != null ? '$dn' == q : parseNpsInches(size) == parseDecimal(q);
  }
  if (dn != null || q.startsWith('nps')) return false;
  final number = normalizeInchFractions(q);
  final inch = _inchSuffix.firstMatch(number);
  if (inch == null && !number.contains('/')) return false;
  final text = inch?.group(1) ?? number;
  if (RegExp(r'''["″”']''').hasMatch(text)) return false;
  final want = parseNpsInches(text);
  return want != null && want == parseNpsInches(size);
}
