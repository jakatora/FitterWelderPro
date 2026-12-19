/// Centralised length-input parser.
///
/// Pipefitters / welders type dimensions in mixed units: plain millimetres,
/// straight inches (`59"`, `2.5 in`), or imperial feet-inch combos
/// (`4' 11"`, `4 feet 11.5 inches`). Both the PrefabEngine and the dimension
/// sheet UI need to interpret these the same way, so the parsing rules live
/// here instead of being duplicated.
///
/// Internal base unit across the app is millimetres — every successful parse
/// returns mm. Conversions use exact factors: 1 in = 25.4 mm, 1 ft = 12 in.
library;

class UnitParser {
  static const double _mmPerInch = 25.4;
  static const double _inchesPerFoot = 12.0;

  /// Parses a length expression into millimetres, or returns null if the
  /// input cannot be understood. Whitespace and case are ignored.
  static double? parseToMm(String text) {
    final raw = text.trim();
    if (raw.isEmpty) return null;

    // Polish / ISO keyboards type a decimal comma (`1,5"`). Fractions keep
    // their slash, so the comma can become a dot before any other rule.
    final normalised = raw.toLowerCase().replaceAll(',', '.');

    // Try feet-inch combo first — it's the most specific shape and the inch
    // / millimetre branches would otherwise greedily match the leading feet
    // number.
    final feetInch = _tryFeetInch(normalised);
    if (feetInch != null) return feetInch;

    final inches = _tryInches(normalised);
    if (inches != null) return inches;

    return _tryMillimetres(normalised);
  }

  /// Returns null when the input is a valid length, otherwise a short
  /// human-readable reason suitable for `TextField.errorText`.
  static String? validate(String text) {
    if (text.trim().isEmpty) return 'missing value';
    return parseToMm(text) == null ? 'invalid number' : null;
  }

  // --- internal helpers ---------------------------------------------------

  /// Feet, then optional inches: `4' 11"`, `4'-6"` (drawing notation with a
  /// hyphen), `2'-1 1/2"`, `1' 1/2"` (fractional inches).
  static final RegExp _feetInchRe = RegExp(
    r'''^\s*(\d+(?:\.\d+)?)\s*(?:'|ft|feet|foot)\s*-?\s*(?:(\d+(?:\.\d+)?|\d+\s+\d+\s*/\s*\d+|\d+\s*/\s*\d+)\s*(?:"|in|inch|inches|''))?\s*$''',
  );

  /// Inches as written after feet: `6`, `6.5`, `1 1/2`, `3/4`. Null for a
  /// zero denominator.
  static double? _inchPart(String raw) {
    final t = raw.trim();
    final mixed = RegExp(r'^(\d+)\s+(\d+)\s*/\s*(\d+)$').firstMatch(t);
    if (mixed != null) {
      final den = double.parse(mixed.group(3)!);
      if (den == 0) return null;
      return double.parse(mixed.group(1)!) + double.parse(mixed.group(2)!) / den;
    }
    final frac = RegExp(r'^(\d+)\s*/\s*(\d+)$').firstMatch(t);
    if (frac != null) {
      final den = double.parse(frac.group(2)!);
      if (den == 0) return null;
      return double.parse(frac.group(1)!) / den;
    }
    return double.tryParse(t);
  }

  static final RegExp _inchesRe = RegExp(
    r'''^\s*(\d+(?:\.\d+)?|\.\d+)\s*(?:"|in|inch|inches|'')\s*$''',
  );

  static final RegExp _mixedInchesRe = RegExp(
    r'''^\s*(\d+)\s+(\d+)\s*/\s*(\d+)\s*(?:"|in|inch|inches|'')\s*$''',
  );

  /// Bare inch fraction: `1/2"`, `3/4 in`. Unambiguous because the inch
  /// unit is present — unlike a unit-less `3/4`, which could be division.
  static final RegExp _fracInchesRe = RegExp(
    r'''^\s*(\d+)\s*/\s*(\d+)\s*(?:"|in|inch|inches|'')\s*$''',
  );

  static final RegExp _mmRe = RegExp(
    r'^\s*(\d+(?:\.\d+)?|\.\d+)\s*(?:mm|millimetre|millimetres|millimeter|millimeters)?\s*$',
  );

  static double? _tryFeetInch(String s) {
    final m = _feetInchRe.firstMatch(s);
    if (m == null) return null;
    final feet = double.tryParse(m.group(1)!);
    if (feet == null) return null;
    double inches = 0;
    if (m.group(2) != null) {
      final parsed = _inchPart(m.group(2)!);
      if (parsed == null) return null;
      inches = parsed;
    }
    return (feet * _inchesPerFoot + inches) * _mmPerInch;
  }

  static double? _tryInches(String s) {
    final mixed = _mixedInchesRe.firstMatch(s);
    if (mixed != null) {
      final whole = double.parse(mixed.group(1)!);
      final numerator = double.parse(mixed.group(2)!);
      final denominator = double.parse(mixed.group(3)!);
      if (denominator == 0) return null;
      return (whole + numerator / denominator) * _mmPerInch;
    }

    final frac = _fracInchesRe.firstMatch(s);
    if (frac != null) {
      final numerator = double.parse(frac.group(1)!);
      final denominator = double.parse(frac.group(2)!);
      if (denominator == 0) return null;
      return (numerator / denominator) * _mmPerInch;
    }

    final m = _inchesRe.firstMatch(s);
    if (m == null) return null;
    final inches = double.tryParse(m.group(1)!);
    if (inches == null) return null;
    return inches * _mmPerInch;
  }

  static double? _tryMillimetres(String s) {
    final m = _mmRe.firstMatch(s);
    if (m == null) return null;
    return double.tryParse(m.group(1)!);
  }
}
