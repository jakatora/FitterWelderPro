import '../domain/fitter/size_query.dart';
import '../utils/decimal_parse.dart';

/// Scanner text can contain IDs alongside size callouts. A bare number
/// is left to the caller, which knows the drawing's size notation.
const scanNpsNumber =
    r'\d+(?:(?:\s+|\s*-\s*)\d+\s*/\s*\d+|\s*/\s*\d+|[.,]\d+)?';

String normalizeScanSizes(String text) => text
    .toUpperCase()
    .replaceAll('½', ' 1/2')
    .replaceAll('¼', ' 1/4')
    .replaceAll('¾', ' 3/4')
    .replaceAll('⁄', '/')
    .replaceAll(RegExp('[‑–]'), '-');

final _sizeCallout = RegExp(
  r'\bDN\s*(\d{1,4})\b'
  '|\\bNPS\\s*($scanNpsNumber)\\b'
  '|(?<![\\w/.,-])($scanNpsNumber)\\s*(?:"|”|″|\\bIN(?:CH(?:ES)?)?\\b|\\bCAL[AEI]?\\b)',
);

/// A malformed or conflicting explicit size must never fall back to a
/// partial number, e.g. the denominator of a mixed fraction.
({bool marked, int? dn}) scanExplicitSize(
  String normalized,
  int? Function(double?) dnForInches,
) {
  // The reducer parser reads paired dimensions separately. Never let a
  // single-size lookup silently keep just one end of the fitting.
  if (RegExp(
          r'\bDN\s*\d+\s*(?:[X×*]\s*(?:DN\s*)?\d|/\s*\d+\b(?!\s*["″”])|[.,]\d)')
      .hasMatch(normalized)) {
    return (marked: true, dn: null);
  }
  int? size;
  for (final m in _sizeCallout.allMatches(normalized)) {
    final dn = m[1] != null
        ? int.tryParse(m[1]!)
        : dnForInches(parseNpsInches(m[2] ?? m[3]!));
    if (dn == null || dn <= 0 || (size != null && dn != size)) {
      return (marked: true, dn: null);
    }
    size = dn;
  }
  return (marked: size != null, dn: size);
}

class ScanElbowMarking {
  ScanElbowMarking(String raw)
      : _text = raw
            .toLowerCase()
            .replaceAllMapped(
                RegExp(r'\b(sr|lr)(45|90)\b'), (m) => '${m[1]} ${m[2]}')
            .replaceAllMapped(
                RegExp(r'\b(45|90)(sr|lr)\b'), (m) => '${m[1]} ${m[2]}');
  final String _text;

  bool get short =>
      RegExp(r'\b(?:sr|short(?:[ -]radius)?|kr[oó]tki promie[nń])\b')
          .hasMatch(_text);
  bool get long =>
      RegExp(r'\b(?:lr|long[ -]radius|d[lł]ugi promie[nń])\b').hasMatch(_text);
  bool get ambiguousRadius =>
      (short && long) || RegExp(r'\b(?:3d|5d)\b').hasMatch(_text);

  // Avoid interpreting DN450, E-45 and lengths like 45 mm as angles.
  late final Set<double> angles = {
    for (final m in RegExp(
      r'(?<![\d.,])(\d{1,4}(?:[.,]\d+)?)\s*(?:°|deg(?:rees?)?\b|stopni\b)'
      r'|\b(?:elbow|kolano|kolanko|lr|sr)\s*(45|90)\b(?!\s*(?:mm\b|["″”]|[.,]\d))'
      r'|(?<![\w.,-])(45|90)\s*(?:lr|sr)\b',
    ).allMatches(_text))
      if (parseDecimal(m[1] ?? m[2] ?? m[3]) case final angle?) angle,
  };
}
