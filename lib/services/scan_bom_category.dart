/// Shared by the material comparison and scan planner. A fitting with
/// “pipe” in its description must not set the properties of a run.
String? scanBomCategory(String description) {
  final d = description.toUpperCase();
  if (RegExp(r'GASKET|USZCZ|BOLT|STUD|NUT\b|ŚRUB|SRUB|NAKRĘT|NAKRET')
      .hasMatch(d)) {
    return null;
  }
  if (RegExp(r'OLET').hasMatch(d)) return 'olet';
  if (RegExp(r'\bTEE\b|TRÓJNIK|TROJNIK').hasMatch(d)) return 'tee';
  if (RegExp(r'ELBOW|\bELL\b|KOLANO').hasMatch(d)) {
    return RegExp(r'(?<!\d)45').hasMatch(d) ? 'elbow45' : 'elbow90';
  }
  if (RegExp(r'RED(UCER|\.|\b)|REDUKCJ').hasMatch(d)) return 'reducer';
  if (RegExp(r'BLIND|ŚLEP|SLEP').hasMatch(d)) return 'blindFlange';
  if (RegExp(r'FLANGE|KOŁNIERZ|KOLNIERZ|\bFLG\b').hasMatch(d)) return 'flange';
  if (RegExp(r'\bCAP\b|DENNIC|ZAŚLEPK|ZASLEPK').hasMatch(d)) return 'cap';
  if (RegExp(r'VALVE|ZAWÓR|ZAWOR|ZASUW|PRZEPUSTNIC').hasMatch(d)) {
    return 'valve';
  }
  if (RegExp(
          r'SUPPORT|CLAMP|HANGER|SHOE|SLEEVE|INSULAT|FITTING|BRACKET|COUPLING|UNION|PODPOR|OBEJM|UCHWYT|IZOLAC|SCHELLE|HALTER|ISOLIER')
      .hasMatch(d)) {
    return null;
  }
  if (RegExp(r'\b(?:PIPES?|RUR[AY]?|TUBES?|TUBING|ROHRE?)\b').hasMatch(d)) {
    return 'pipe';
  }
  return null;
}
