import '../utils/decimal_parse.dart';
// Maximum pipe support spacing for standard-weight (and heavier) steel pipe:
//  • ANSI/MSS SP-58-2018 Table 4 (formerly MSS SP-69 Table 3), metric column,
//    "water service" and "vapor service";
//  • ASME B31.1 Table 121.5 — same numbers where it lists the size
//    (NPS 1, 2, 3, 4, 6, 8, 12, 16, 20, 24). B31.1 bases the table on
//    INSULATED pipe filled with water (or the equivalent weight of steel pipe
//    for steam / gas / air), a sag of 2.5 mm and ≤ 400 °C; it does not apply
//    to concentrated loads (valves, flanges) between supports.
// Pinned value by value in test/data/support_spacing_norm_test.dart.
//
// Real spacing on a project is set by the stress engineer for that line —
// these are the standard reference numbers a fitter checks against on site.
// All values in millimetres.

class SupportSpan {
  final int dn;
  final String nps;

  /// Max spacing for VAPOR / gas / steam service (empty pipe).
  final int vaporMm;

  /// Max spacing for WATER (liquid-filled) service.
  final int waterMm;
  const SupportSpan({
    required this.dn,
    required this.nps,
    required this.vaporMm,
    required this.waterMm,
  });
}

const List<SupportSpan> kSupportSpans = [
  // MSS SP-58 Tab. 4 — water ft / vapor ft → metric column.
  SupportSpan(dn: 15, nps: '1/2', vaporMm: 2400, waterMm: 2100), //  7 /  8 ft
  SupportSpan(dn: 20, nps: '3/4', vaporMm: 2700, waterMm: 2100), //  7 /  9 ft
  SupportSpan(dn: 25, nps: '1', vaporMm: 2700, waterMm: 2100), //  7 /  9 ft
  SupportSpan(dn: 32, nps: '1 1/4', vaporMm: 2700, waterMm: 2100), //  7 /  9 ft
  SupportSpan(dn: 40, nps: '1 1/2', vaporMm: 3700, waterMm: 2700), //  9 / 12 ft
  SupportSpan(dn: 50, nps: '2', vaporMm: 4000, waterMm: 3000), // 10 / 13 ft
  SupportSpan(dn: 65, nps: '2 1/2', vaporMm: 4300, waterMm: 3400), // 11 / 14 ft
  SupportSpan(dn: 80, nps: '3', vaporMm: 4600, waterMm: 3700), // 12 / 15 ft
  SupportSpan(dn: 90, nps: '3 1/2', vaporMm: 4900, waterMm: 4000), // 13 / 16 ft
  SupportSpan(dn: 100, nps: '4', vaporMm: 5200, waterMm: 4300), // 14 / 17 ft
  SupportSpan(dn: 125, nps: '5', vaporMm: 5800, waterMm: 4900), // 16 / 19 ft
  SupportSpan(dn: 150, nps: '6', vaporMm: 6400, waterMm: 5200), // 17 / 21 ft
  SupportSpan(dn: 200, nps: '8', vaporMm: 7300, waterMm: 5800), // 19 / 24 ft
  SupportSpan(dn: 250, nps: '10', vaporMm: 7900, waterMm: 6700), // 22 / 26 ft
  SupportSpan(dn: 300, nps: '12', vaporMm: 9100, waterMm: 7000), // 23 / 30 ft
  SupportSpan(dn: 350, nps: '14', vaporMm: 9800, waterMm: 7600), // 25 / 32 ft
  SupportSpan(dn: 400, nps: '16', vaporMm: 10700, waterMm: 8200), // 27 / 35 ft
  SupportSpan(dn: 450, nps: '18', vaporMm: 11300, waterMm: 8500), // 28 / 37 ft
  SupportSpan(dn: 500, nps: '20', vaporMm: 11900, waterMm: 9100), // 30 / 39 ft
  SupportSpan(dn: 600, nps: '24', vaporMm: 12800, waterMm: 9800), // 32 / 42 ft
];

SupportSpan? supportSpanForDn(int dn) {
  for (final s in kSupportSpans) {
    if (s.dn == dn) return s;
  }
  return null;
}

/// Closest tabulated entry by DN (never returns null inside the table).
SupportSpan closestSpanByDn(int dn) {
  SupportSpan best = kSupportSpans.first;
  int bestDiff = (best.dn - dn).abs();
  for (final s in kSupportSpans) {
    final d = (s.dn - dn).abs();
    if (d < bestDiff) {
      bestDiff = d;
      best = s;
    }
  }
  return best;
}

// ── Spacing calculator ───────────────────────────────────────────────────────

/// Max support spacing in whole millimetres for the closest tabulated DN.
///
/// No reduction for insulation: B31.1 Table 121.5 is already based on
/// insulated pipe. [ownMarginPct] is the user's OWN, non-normative safety
/// margin (e.g. 10 → spacing × 0.90); 0 by default, clamped to 0…50 %.
int maxSupportSpacingMm(
  int dn, {
  required bool liquidFilled,
  double ownMarginPct = 0,
}) {
  final span = closestSpanByDn(dn);
  final base = liquidFilled ? span.waterMm : span.vaporMm;
  final pct = ownMarginPct.isFinite ? ownMarginPct.clamp(0.0, 50.0) : 0.0;
  if (pct == 0) return base;
  return (base * (1 - pct / 100)).round();
}

/// Number of supports on a straight run: ⌈run ÷ spacing⌉ + 1 (the first one).
/// Integer arithmetic only, so a run that is an exact multiple of the spacing
/// never gains a phantom support from floating-point noise.
/// Returns null for a non-positive run or spacing.
int? supportsOnRun(int runMm, int spacingMm) {
  if (runMm <= 0 || spacingMm <= 0) return null;
  return (runMm + spacingMm - 1) ~/ spacingMm + 1;
}

/// Parses a run length typed in metres (comma or dot) into whole millimetres.
/// Returns null when the text is not a number.
int? runLengthMm(String text) {
  final v = parseDecimal(text);
  if (v == null || !v.isFinite) return null;
  final mm = v * 1000;
  if (!mm.isFinite || mm.abs() >= 9.22e18) return null;
  return mm.round();
}

/// Długość do rozkładu podpór. Odmowa zaokrąglenia w dół jest istotna
/// tuż za granicą przęsła. Wklejone wymiary mogą zawierać jednostkę.
enum SupportLengthError { invalid, tooLong, fraction }

typedef SupportLength = ({int? mm, SupportLengthError? error});

SupportLength parseSupportLength(String text) {
  final clean = text.trim().toLowerCase();
  if (clean.isEmpty) return (mm: null, error: null);
  final match = RegExp(
    r'^((?:\d{1,3}(?:\s\d{3})+|\d+)(?:[.,]\d*)?|[.,]\d+)\s*(mm|m)?$',
  ).firstMatch(clean);
  if (match == null) return (mm: null, error: SupportLengthError.invalid);
  final raw = match.group(1)!;
  final inMm = match.group(2) == 'mm';
  final value = parseDecimal(raw);
  if (value == null || value > (inMm ? 500000 : 500)) {
    return (mm: null, error: SupportLengthError.tooLong);
  }
  final parts = raw.split(RegExp('[.,]'));
  final digits = inMm ? 0 : 3;
  if (parts.length == 2 &&
      parts.last.length > digits &&
      parts.last.substring(digits).contains(RegExp('[1-9]'))) {
    return (mm: null, error: SupportLengthError.fraction);
  }
  final mm = inMm ? value.round() : runLengthMm(raw);
  if (mm == null || mm < 1) {
    return (mm: null, error: SupportLengthError.invalid);
  }
  return (mm: mm, error: null);
}

/// Model geometryczny z dwiema podporami skrajnymi. Każdy punkt liczony
/// od początku, więc zaokrąglenia kolejnych przęseł się nie kumulują.
class SupportLayout {
  SupportLayout._(this.positions);
  final List<int> positions;
  int get spans => positions.length - 1;
  int get intermediate => spans - 1;
  int get shortestMm => positions.last ~/ spans;
  int get longestMm => (positions.last + spans - 1) ~/ spans;

  static SupportLayout? calculate(int lengthMm, int limitMm) {
    if (lengthMm < 1 || lengthMm > 500000 || limitMm < 1) return null;
    final n = supportsOnRun(lengthMm, limitMm)! - 1;
    return SupportLayout._(List.unmodifiable([
      for (var i = 0; i <= n; i++) (lengthMm * i + n ~/ 2) ~/ n,
    ]));
  }
}

/// Millimetres shown as metres without hiding significant digits:
/// 3000 → "3.0", 2640 → "2.64", 3784 → "3.784".
String formatMmAsMetres(int mm) {
  final m = mm / 1000;
  if (mm % 100 == 0) return m.toStringAsFixed(1);
  if (mm % 10 == 0) return m.toStringAsFixed(2);
  return m.toStringAsFixed(3);
}

// ── Support types ────────────────────────────────────────────────────────────
//
// The mechanical role each type plays on a piping system. Pure reference;
// the engineer's drawing always decides what gets installed where.

enum SupportRole { anchor, guide, rest, hanger, spring, uBolt }

class SupportTypeInfo {
  final SupportRole role;
  final String namePl;
  final String nameEn;
  final String descPl;
  final String descEn;
  final String wherePl;
  final String whereEn;
  const SupportTypeInfo({
    required this.role,
    required this.namePl,
    required this.nameEn,
    required this.descPl,
    required this.descEn,
    required this.wherePl,
    required this.whereEn,
  });
}

const List<SupportTypeInfo> kSupportTypes = [
  SupportTypeInfo(
    role: SupportRole.anchor,
    namePl: 'Punkt stały (anchor)',
    nameEn: 'Anchor',
    descPl: 'Blokuje rurę we wszystkich 6 stopniach swobody — żadnego ruchu.',
    descEn: 'Locks the pipe in all 6 degrees of freedom — no movement.',
    wherePl: 'Końce odcinków kompensacyjnych, między dwoma kompensatorami, '
        'przy wejściu/wyjściu z aparatu.',
    whereEn: 'Ends of expansion legs, between two expansion joints, at vessel '
        'in/out nozzles.',
  ),
  SupportTypeInfo(
    role: SupportRole.guide,
    namePl: 'Prowadnica (guide)',
    nameEn: 'Guide',
    descPl: 'Kieruje ruchem rury. Sprawdź kierunek przesuwu i luzy na rysunku.',
    descEn:
        'Directs pipe movement. Check the travel direction and gaps on the drawing.',
    wherePl: 'Wzdłuż odcinków prostych pomiędzy punktami stałymi, '
        'przed i za kompensatorem.',
    whereEn: 'Along straight runs between anchors, before and after expansion '
        'joints.',
  ),
  SupportTypeInfo(
    role: SupportRole.rest,
    namePl: 'Oparcie / shoe',
    nameEn: 'Resting support / shoe',
    descPl: 'Przenosi ciężar rury. Możliwość przesuwu zależy od zamocowania.',
    descEn: 'Carries the pipe weight. Travel depends on the restraint details.',
    wherePl: 'Estakady, mosty rurowe, ślizgi nad belką nośną.',
    whereEn: 'Pipe racks, pipe bridges, slides over a support beam.',
  ),
  SupportTypeInfo(
    role: SupportRole.hanger,
    namePl: 'Zawieszenie (hanger)',
    nameEn: 'Rigid hanger',
    descPl: 'Sztywne zawieszenie pod stropem / belką, ciężar w górę.',
    descEn: 'Rigid rod or strap below a ceiling / beam, weight goes up.',
    wherePl: 'Tam, gdzie nie ma posadowienia od dołu — sufity, belki nośne.',
    whereEn: 'Where there is nothing to rest on — ceilings, overhead beams.',
  ),
  SupportTypeInfo(
    role: SupportRole.spring,
    namePl: 'Zawieszenie sprężynowe',
    nameEn: 'Spring hanger',
    descPl:
        'Przejmuje pionowy ruch rury. Siła zależy od skoku w typie zmiennosiłowym, a w stałosiłowym pozostaje prawie stała.',
    descEn:
        'Accommodates vertical travel. A variable spring changes force with travel. A constant support maintains nearly constant force.',
    wherePl: 'Linie o znacznym rozszerzeniu termicznym, w pobliżu maszyn.',
    whereEn:
        'Lines with significant thermal expansion, near rotating machinery.',
  ),
  SupportTypeInfo(
    role: SupportRole.uBolt,
    namePl: 'U-bolt / strzemiączko',
    nameEn: 'U-bolt / clamp',
    descPl: 'Lekkie mocowanie rury do belki — głównie utrzymanie pozycji.',
    descEn: 'Light fastening of pipe to a beam — mostly position-holding.',
    wherePl: 'Małe średnice na konstrukcji, linie pomocnicze, instrumenty.',
    whereEn: 'Small bores on steelwork, utility lines, instrument tubing.',
  ),
];

// ── Placement rules ──────────────────────────────────────────────────────────
//
// A fitter's checklist of "must-haves" that a stress engineer rarely puts on
// the iso explicitly but expects to find on site.

class PlacementRule {
  final String pl;
  final String en;
  const PlacementRule(this.pl, this.en);
}

const List<PlacementRule> kPlacementRules = [
  PlacementRule(
    'Sprawdź numer linii, rewizję izometrii i rysunek podpór. Zaznacz punkty stałe, prowadnice i kierunki ruchu.',
    'Check the line number, isometric revision and support drawing. Identify anchors, guides and directions of travel.',
  ),
  PlacementRule(
    'Rozstaw tabelaryczny dotyczy prostego poziomego odcinka ze stali o standardowej lub grubszej ściance. Dla pionów, rur cienkościennych, miedzi i tworzyw sprawdź wymagania projektu.',
    'Tabulated spacing covers straight horizontal runs of standard or heavier steel pipe. Check the project requirements for risers, thin walls, copper and plastics.',
  ),
  PlacementRule(
    'Przy kolanie lub trójniku sprawdź podparcie obu ramion i odgałęzienia. Nie przenoś automatycznie rozstawu przez zmianę kierunku.',
    'At an elbow or tee check both legs and the branch. Do not extend the straight-run spacing around a change of direction.',
  ),
  PlacementRule(
    'Zawory, kołnierze i inne obciążenia skupione między podporami wykluczają prosty dobór z tabeli. Sprawdź ich podparcie w dokumentacji.',
    'Valves, flanges and other concentrated loads between supports rule out simple table selection. Check how they are supported in the drawings.',
  ),
  PlacementRule(
    'Przy kompensatorach i króćcach urządzeń porównaj położenie ograniczników, luzy i kierunki przesuwu z rysunkiem. Zmiany uzgodnij z projektantem.',
    'At expansion joints and equipment nozzles, check stops, clearances and movement directions against the drawing. Refer changes to the designer.',
  ),
  PlacementRule(
    'Potwierdź masę medium i izolacji oraz warunki próby wodnej. Dla linii gazowej obciążenie w czasie próby może być inne niż w pracy.',
    'Confirm fluid and insulation weights and hydrotest conditions. The test load on a gas line may differ from its operating load.',
  ),
  PlacementRule(
    'Przy podporze sprężynowej sprawdź oznaczenie, przewidziany skok i położenie na zimno według karty producenta i projektu.',
    'For a spring support, check the tag, specified travel and cold position against the vendor sheet and design.',
  ),
  PlacementRule(
    'Sprawdź materiał stykający się z rurą i przekładki wymagane w projekcie, zwłaszcza dla instalacji ze stali nierdzewnej.',
    'Check contact materials and specified liners, particularly on stainless steel lines.',
  ),
];
