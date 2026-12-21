/// Tabele kołnierzy, śrub i nakrętek — czyste dane, bez UI.
///
/// ŹRÓDŁA (sprawdzone 2026-12-21; tabele publiczne, nie zastępują normy):
///
/// EN 1092-1:2018 (kołnierze stalowe PN):
///   * Wymiary przyłączeniowe D, K, n × L, śruba M — Zickwolff
///     „Flange dimensions PN 6 to PN 40 to EN 1092-1”
///     https://www.zickwolff.de/wissen/en/flanges/dimensions-pn/
///     oraz RoyMech BS EN 1092-1 PN16 / PN25 / PN40 (K, L, liczba, M).
///   * Grubość C2 kołnierza z szyjką typ 11 (z przylgą) — Instal Ostrowiec
///     „Type 11 welded neck flange”, tabele PN6…PN40 wg EN 1092-1:2018
///     https://instal.ostrowiec.pl/en/products/steel-flanges/type-11-welded-neck-flange
///     zgodne z Zickwolff typ 11 (np. DN100 PN16: C2 = 20 mm).
///   * PN10 DN10–DN150 = PN16; PN25 DN10–DN40 = PN40; PN25 DN50–DN150 = PN40
///     (uwagi pod tabelami Zickwolff / katalog producenta).
///   * DN65 PN10/PN16: stal EN 1092-1 ma 8 otworów; starsze DIN 2501 i
///     żeliwo EN 1092-2 mogą mieć 4 — przed zamówieniem sprawdzić kołnierz.
///
/// ASME B16.5 (Class 150 / 300 / 600, NPS ½…24):
///   * Liczba i średnica śrub, otwory, średnica podziałowa W, OD —
///     Engineering ToolBox „ASME/ANSI B16.5 Flanges and Bolt Dimensions”
///     https://www.engineeringtoolbox.com/flanges-bolts-dimensions-d_464.html
///     oraz Patriot Bolt / Rajendra handbook (te same wartości calowe).
///   * Grubość tf BEZ przylgi; przylga RF 0,06" (Class 150/300) albo 0,25"
///     (Class 600) doliczana osobno — Deck Twin / Rajendra, zgodnie z B16.5.
///   * Długość szpilki RF z istniejącej tabeli aplikacji (stud_length.dart)
///     dla DN15–DN300, gdy uszczelka ma grubość odniesienia.
///
/// Nakrętki i klucze:
///   * ISO 4032:2023 — m max i s (rozstaw klucza) M10…M39; M45 z ISO 4032
///     załącznik / DIN 934: s = 70 mm, m max = 36 mm.
///   * ASME B18.2.2 heavy hex nut — rozstaw klucza i wysokość ≈ d − 1/64".
///
/// Moment: ISO 898-1 Tab. 3/4 (metryczne) oraz istniejący model PCC-1
/// w bolt_torque.dart (calowe A193). Wartości orientacyjne.
library;

/// Norma wyboru kołnierza.
enum FlangeStandard { en1092, asmeB165 }

/// Jedna pozycja katalogu: wymiary przyłączeniowe + grubość do długości śruby.
class FlangeJointSpec {
  final FlangeStandard standard;
  final int dn;
  final String npsLabel;
  final int rating;
  final String ratingLabel;
  final double odMm;
  final double pcdMm;
  final double holeMm;
  final int boltCount;
  final String boltLabel;
  final bool metricBolt;

  /// Grubość jednego kołnierza w miejscu śrub [mm], z przylgą.
  /// EN: C2 typ 11. ASME: tf + wysokość RF.
  final double flangeThicknessMm;

  /// Wysokość przylgi RF [mm] (0 gdy płaska — tu zawsze RF).
  final double raisedFaceMm;

  /// Uwaga katalogowa (np. DN65 4 vs 8 otworów).
  final String? notePl;
  final String? noteEn;

  const FlangeJointSpec({
    required this.standard,
    required this.dn,
    required this.npsLabel,
    required this.rating,
    required this.ratingLabel,
    required this.odMm,
    required this.pcdMm,
    required this.holeMm,
    required this.boltCount,
    required this.boltLabel,
    required this.metricBolt,
    required this.flangeThicknessMm,
    required this.raisedFaceMm,
    this.notePl,
    this.noteEn,
  });

  String get key => '${standard.name}_${dn}_$rating';
}

/// Nakrętka: wysokość do długości śruby i klucz.
class FlangeNutSpec {
  final String boltLabel;
  final double heightMm;
  final String wrenchLabel;
  final double pitchMm;

  const FlangeNutSpec({
    required this.boltLabel,
    required this.heightMm,
    required this.wrenchLabel,
    required this.pitchMm,
  });
}

const double kInchMm = 25.4;

double _in(double inches) => inches * kInchMm;

const _dn65NotePl =
    'DN65 PN10/PN16: stal EN 1092-1 ma 8 otworów. Starsze kołnierze DIN 2501 '
    'i żeliwo EN 1092-2 mogą mieć 4 — sprawdź wiercenie przed montażem.';
const _dn65NoteEn =
    'DN65 PN10/PN16: EN 1092-1 steel flanges have 8 holes. Older DIN 2501 '
    'and EN 1092-2 cast-iron flanges may have 4 — check the drilling.';

FlangeJointSpec _en({
  required int dn,
  required int pn,
  required double od,
  required double pcd,
  required double hole,
  required int n,
  required String bolt,
  required double c2,
  String? notePl,
  String? noteEn,
}) =>
    FlangeJointSpec(
      standard: FlangeStandard.en1092,
      dn: dn,
      npsLabel: 'DN$dn',
      rating: pn,
      ratingLabel: 'PN$pn',
      odMm: od,
      pcdMm: pcd,
      holeMm: hole,
      boltCount: n,
      boltLabel: bolt,
      metricBolt: true,
      flangeThicknessMm: c2,
      raisedFaceMm: dn <= 32 ? 2 : (dn <= 250 ? 3 : (dn <= 500 ? 4 : 5)),
      notePl: notePl,
      noteEn: noteEn,
    );

FlangeJointSpec _asme({
  required int dn,
  required String nps,
  required int cls,
  required double odIn,
  required double pcdIn,
  required double holeIn,
  required int n,
  required String bolt,
  required double tfIn,
}) {
  final rfIn = cls <= 300 ? 0.06 : 0.25;
  return FlangeJointSpec(
    standard: FlangeStandard.asmeB165,
    dn: dn,
    npsLabel: nps,
    rating: cls,
    ratingLabel: 'Class $cls',
    odMm: _in(odIn),
    pcdMm: _in(pcdIn),
    holeMm: _in(holeIn),
    boltCount: n,
    boltLabel: bolt,
    metricBolt: false,
    flangeThicknessMm: _in(tfIn + rfIn),
    raisedFaceMm: _in(rfIn),
  );
}

/// Wszystkie pozycje EN 1092-1 PN6/10/16/25/40, DN10–DN600.
final List<FlangeJointSpec> kEn1092Flanges = [
  // ── PN 6 ────────────────────────────────────────────────────────────────
  _en(dn: 10, pn: 6, od: 75, pcd: 50, hole: 11, n: 4, bolt: 'M10', c2: 12),
  _en(dn: 15, pn: 6, od: 80, pcd: 55, hole: 11, n: 4, bolt: 'M10', c2: 12),
  _en(dn: 20, pn: 6, od: 90, pcd: 65, hole: 11, n: 4, bolt: 'M10', c2: 14),
  _en(dn: 25, pn: 6, od: 100, pcd: 75, hole: 11, n: 4, bolt: 'M10', c2: 14),
  _en(dn: 32, pn: 6, od: 120, pcd: 90, hole: 14, n: 4, bolt: 'M12', c2: 14),
  _en(dn: 40, pn: 6, od: 130, pcd: 100, hole: 14, n: 4, bolt: 'M12', c2: 14),
  _en(dn: 50, pn: 6, od: 140, pcd: 110, hole: 14, n: 4, bolt: 'M12', c2: 14),
  _en(dn: 65, pn: 6, od: 160, pcd: 130, hole: 14, n: 4, bolt: 'M12', c2: 14),
  _en(dn: 80, pn: 6, od: 190, pcd: 150, hole: 18, n: 4, bolt: 'M16', c2: 16),
  _en(dn: 100, pn: 6, od: 210, pcd: 170, hole: 18, n: 4, bolt: 'M16', c2: 16),
  _en(dn: 125, pn: 6, od: 240, pcd: 200, hole: 18, n: 8, bolt: 'M16', c2: 18),
  _en(dn: 150, pn: 6, od: 265, pcd: 225, hole: 18, n: 8, bolt: 'M16', c2: 18),
  _en(dn: 200, pn: 6, od: 320, pcd: 280, hole: 18, n: 8, bolt: 'M16', c2: 20),
  _en(dn: 250, pn: 6, od: 375, pcd: 335, hole: 18, n: 12, bolt: 'M16', c2: 22),
  _en(dn: 300, pn: 6, od: 440, pcd: 395, hole: 22, n: 12, bolt: 'M20', c2: 22),
  _en(dn: 350, pn: 6, od: 490, pcd: 445, hole: 22, n: 12, bolt: 'M20', c2: 22),
  _en(dn: 400, pn: 6, od: 540, pcd: 495, hole: 22, n: 16, bolt: 'M20', c2: 22),
  _en(dn: 450, pn: 6, od: 595, pcd: 550, hole: 22, n: 16, bolt: 'M20', c2: 22),
  _en(dn: 500, pn: 6, od: 645, pcd: 600, hole: 22, n: 20, bolt: 'M20', c2: 24),
  _en(dn: 600, pn: 6, od: 755, pcd: 705, hole: 26, n: 20, bolt: 'M24', c2: 30),
  // ── PN 10 (DN10–150 = PN16) ─────────────────────────────────────────────
  _en(dn: 10, pn: 10, od: 90, pcd: 60, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 15, pn: 10, od: 95, pcd: 65, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 20, pn: 10, od: 105, pcd: 75, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 25, pn: 10, od: 115, pcd: 85, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 32, pn: 10, od: 140, pcd: 100, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 40, pn: 10, od: 150, pcd: 110, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 50, pn: 10, od: 165, pcd: 125, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(
      dn: 65,
      pn: 10,
      od: 185,
      pcd: 145,
      hole: 18,
      n: 8,
      bolt: 'M16',
      c2: 18,
      notePl: _dn65NotePl,
      noteEn: _dn65NoteEn),
  _en(dn: 80, pn: 10, od: 200, pcd: 160, hole: 18, n: 8, bolt: 'M16', c2: 20),
  _en(dn: 100, pn: 10, od: 220, pcd: 180, hole: 18, n: 8, bolt: 'M16', c2: 20),
  _en(dn: 125, pn: 10, od: 250, pcd: 210, hole: 18, n: 8, bolt: 'M16', c2: 22),
  _en(dn: 150, pn: 10, od: 285, pcd: 240, hole: 22, n: 8, bolt: 'M20', c2: 22),
  _en(dn: 200, pn: 10, od: 340, pcd: 295, hole: 22, n: 8, bolt: 'M20', c2: 24),
  _en(dn: 250, pn: 10, od: 395, pcd: 350, hole: 22, n: 12, bolt: 'M20', c2: 26),
  _en(dn: 300, pn: 10, od: 445, pcd: 400, hole: 22, n: 12, bolt: 'M20', c2: 26),
  _en(dn: 350, pn: 10, od: 505, pcd: 460, hole: 22, n: 16, bolt: 'M20', c2: 26),
  _en(dn: 400, pn: 10, od: 565, pcd: 515, hole: 26, n: 16, bolt: 'M24', c2: 26),
  _en(dn: 450, pn: 10, od: 615, pcd: 565, hole: 26, n: 20, bolt: 'M24', c2: 28),
  _en(dn: 500, pn: 10, od: 670, pcd: 620, hole: 26, n: 20, bolt: 'M24', c2: 28),
  _en(dn: 600, pn: 10, od: 780, pcd: 725, hole: 30, n: 20, bolt: 'M27', c2: 30),
  // ── PN 16 ───────────────────────────────────────────────────────────────
  _en(dn: 10, pn: 16, od: 90, pcd: 60, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 15, pn: 16, od: 95, pcd: 65, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 20, pn: 16, od: 105, pcd: 75, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 25, pn: 16, od: 115, pcd: 85, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 32, pn: 16, od: 140, pcd: 100, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 40, pn: 16, od: 150, pcd: 110, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 50, pn: 16, od: 165, pcd: 125, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(
      dn: 65,
      pn: 16,
      od: 185,
      pcd: 145,
      hole: 18,
      n: 8,
      bolt: 'M16',
      c2: 18,
      notePl: _dn65NotePl,
      noteEn: _dn65NoteEn),
  _en(dn: 80, pn: 16, od: 200, pcd: 160, hole: 18, n: 8, bolt: 'M16', c2: 20),
  _en(dn: 100, pn: 16, od: 220, pcd: 180, hole: 18, n: 8, bolt: 'M16', c2: 20),
  _en(dn: 125, pn: 16, od: 250, pcd: 210, hole: 18, n: 8, bolt: 'M16', c2: 22),
  _en(dn: 150, pn: 16, od: 285, pcd: 240, hole: 22, n: 8, bolt: 'M20', c2: 22),
  _en(dn: 200, pn: 16, od: 340, pcd: 295, hole: 22, n: 12, bolt: 'M20', c2: 24),
  _en(dn: 250, pn: 16, od: 405, pcd: 355, hole: 26, n: 12, bolt: 'M24', c2: 26),
  _en(dn: 300, pn: 16, od: 460, pcd: 410, hole: 26, n: 12, bolt: 'M24', c2: 28),
  _en(dn: 350, pn: 16, od: 520, pcd: 470, hole: 26, n: 16, bolt: 'M24', c2: 30),
  _en(dn: 400, pn: 16, od: 580, pcd: 525, hole: 30, n: 16, bolt: 'M27', c2: 32),
  _en(dn: 450, pn: 16, od: 640, pcd: 585, hole: 30, n: 20, bolt: 'M27', c2: 34),
  _en(dn: 500, pn: 16, od: 715, pcd: 650, hole: 33, n: 20, bolt: 'M30', c2: 36),
  _en(dn: 600, pn: 16, od: 840, pcd: 770, hole: 36, n: 20, bolt: 'M33', c2: 40),
  // ── PN 25 (DN10–40 = PN40; DN50–150 = PN40) ──────────────────────────────
  _en(dn: 10, pn: 25, od: 90, pcd: 60, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 15, pn: 25, od: 95, pcd: 65, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 20, pn: 25, od: 105, pcd: 75, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 25, pn: 25, od: 115, pcd: 85, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 32, pn: 25, od: 140, pcd: 100, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 40, pn: 25, od: 150, pcd: 110, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 50, pn: 25, od: 165, pcd: 125, hole: 18, n: 4, bolt: 'M16', c2: 20),
  _en(dn: 65, pn: 25, od: 185, pcd: 145, hole: 18, n: 8, bolt: 'M16', c2: 22),
  _en(dn: 80, pn: 25, od: 200, pcd: 160, hole: 18, n: 8, bolt: 'M16', c2: 24),
  _en(dn: 100, pn: 25, od: 235, pcd: 190, hole: 22, n: 8, bolt: 'M20', c2: 24),
  _en(dn: 125, pn: 25, od: 270, pcd: 220, hole: 26, n: 8, bolt: 'M24', c2: 26),
  _en(dn: 150, pn: 25, od: 300, pcd: 250, hole: 26, n: 8, bolt: 'M24', c2: 28),
  _en(dn: 200, pn: 25, od: 360, pcd: 310, hole: 26, n: 12, bolt: 'M24', c2: 30),
  _en(dn: 250, pn: 25, od: 425, pcd: 370, hole: 30, n: 12, bolt: 'M27', c2: 32),
  _en(dn: 300, pn: 25, od: 485, pcd: 430, hole: 30, n: 16, bolt: 'M27', c2: 34),
  _en(dn: 350, pn: 25, od: 555, pcd: 490, hole: 33, n: 16, bolt: 'M30', c2: 38),
  _en(dn: 400, pn: 25, od: 620, pcd: 550, hole: 36, n: 16, bolt: 'M33', c2: 40),
  _en(dn: 450, pn: 25, od: 670, pcd: 600, hole: 36, n: 20, bolt: 'M33', c2: 46),
  _en(dn: 500, pn: 25, od: 730, pcd: 660, hole: 36, n: 20, bolt: 'M33', c2: 48),
  _en(dn: 600, pn: 25, od: 845, pcd: 770, hole: 39, n: 20, bolt: 'M36', c2: 48),
  // ── PN 40 ───────────────────────────────────────────────────────────────
  _en(dn: 10, pn: 40, od: 90, pcd: 60, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 15, pn: 40, od: 95, pcd: 65, hole: 14, n: 4, bolt: 'M12', c2: 16),
  _en(dn: 20, pn: 40, od: 105, pcd: 75, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 25, pn: 40, od: 115, pcd: 85, hole: 14, n: 4, bolt: 'M12', c2: 18),
  _en(dn: 32, pn: 40, od: 140, pcd: 100, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 40, pn: 40, od: 150, pcd: 110, hole: 18, n: 4, bolt: 'M16', c2: 18),
  _en(dn: 50, pn: 40, od: 165, pcd: 125, hole: 18, n: 4, bolt: 'M16', c2: 20),
  _en(dn: 65, pn: 40, od: 185, pcd: 145, hole: 18, n: 8, bolt: 'M16', c2: 22),
  _en(dn: 80, pn: 40, od: 200, pcd: 160, hole: 18, n: 8, bolt: 'M16', c2: 24),
  _en(dn: 100, pn: 40, od: 235, pcd: 190, hole: 22, n: 8, bolt: 'M20', c2: 24),
  _en(dn: 125, pn: 40, od: 270, pcd: 220, hole: 26, n: 8, bolt: 'M24', c2: 26),
  _en(dn: 150, pn: 40, od: 300, pcd: 250, hole: 26, n: 8, bolt: 'M24', c2: 28),
  _en(dn: 200, pn: 40, od: 375, pcd: 320, hole: 30, n: 12, bolt: 'M27', c2: 34),
  _en(dn: 250, pn: 40, od: 450, pcd: 385, hole: 33, n: 12, bolt: 'M30', c2: 38),
  _en(dn: 300, pn: 40, od: 515, pcd: 450, hole: 33, n: 16, bolt: 'M30', c2: 42),
  _en(dn: 350, pn: 40, od: 580, pcd: 510, hole: 36, n: 16, bolt: 'M33', c2: 46),
  _en(dn: 400, pn: 40, od: 660, pcd: 585, hole: 39, n: 16, bolt: 'M36', c2: 50),
  _en(dn: 450, pn: 40, od: 685, pcd: 610, hole: 39, n: 20, bolt: 'M36', c2: 57),
  _en(dn: 500, pn: 40, od: 755, pcd: 670, hole: 42, n: 20, bolt: 'M39', c2: 57),
  _en(dn: 600, pn: 40, od: 890, pcd: 795, hole: 48, n: 20, bolt: 'M45', c2: 72),
];

/// ASME B16.5 Class 150 / 300 / 600, NPS ½…24 (DN15–DN600). Bez NPS 3½.
final List<FlangeJointSpec> kAsmeB165Flanges = [
  // Class 150
  _asme(dn: 15, nps: '1/2"', cls: 150, odIn: 3.50, pcdIn: 2.375, holeIn: 0.62, n: 4, bolt: '1/2', tfIn: 0.38),
  _asme(dn: 20, nps: '3/4"', cls: 150, odIn: 3.88, pcdIn: 2.75, holeIn: 0.62, n: 4, bolt: '1/2', tfIn: 0.44),
  _asme(dn: 25, nps: '1"', cls: 150, odIn: 4.25, pcdIn: 3.125, holeIn: 0.62, n: 4, bolt: '1/2', tfIn: 0.50),
  _asme(dn: 32, nps: '1¼"', cls: 150, odIn: 4.62, pcdIn: 3.50, holeIn: 0.62, n: 4, bolt: '1/2', tfIn: 0.56),
  _asme(dn: 40, nps: '1½"', cls: 150, odIn: 5.00, pcdIn: 3.875, holeIn: 0.62, n: 4, bolt: '1/2', tfIn: 0.62),
  _asme(dn: 50, nps: '2"', cls: 150, odIn: 6.00, pcdIn: 4.75, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.69),
  _asme(dn: 65, nps: '2½"', cls: 150, odIn: 7.00, pcdIn: 5.50, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.81),
  _asme(dn: 80, nps: '3"', cls: 150, odIn: 7.50, pcdIn: 6.00, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.88),
  _asme(dn: 100, nps: '4"', cls: 150, odIn: 9.00, pcdIn: 7.50, holeIn: 0.75, n: 8, bolt: '5/8', tfIn: 0.88),
  _asme(dn: 125, nps: '5"', cls: 150, odIn: 10.00, pcdIn: 8.50, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 0.88),
  _asme(dn: 150, nps: '6"', cls: 150, odIn: 11.00, pcdIn: 9.50, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 0.94),
  _asme(dn: 200, nps: '8"', cls: 150, odIn: 13.50, pcdIn: 11.75, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 1.06),
  _asme(dn: 250, nps: '10"', cls: 150, odIn: 16.00, pcdIn: 14.25, holeIn: 1.00, n: 12, bolt: '7/8', tfIn: 1.12),
  _asme(dn: 300, nps: '12"', cls: 150, odIn: 19.00, pcdIn: 17.00, holeIn: 1.00, n: 12, bolt: '7/8', tfIn: 1.19),
  _asme(dn: 350, nps: '14"', cls: 150, odIn: 21.00, pcdIn: 18.75, holeIn: 1.12, n: 12, bolt: '1', tfIn: 1.31),
  _asme(dn: 400, nps: '16"', cls: 150, odIn: 23.50, pcdIn: 21.25, holeIn: 1.12, n: 16, bolt: '1', tfIn: 1.38),
  _asme(dn: 450, nps: '18"', cls: 150, odIn: 25.00, pcdIn: 22.75, holeIn: 1.25, n: 16, bolt: '1-1/8', tfIn: 1.50),
  _asme(dn: 500, nps: '20"', cls: 150, odIn: 27.50, pcdIn: 25.00, holeIn: 1.25, n: 20, bolt: '1-1/8', tfIn: 1.62),
  _asme(dn: 600, nps: '24"', cls: 150, odIn: 32.00, pcdIn: 29.50, holeIn: 1.38, n: 20, bolt: '1-1/4', tfIn: 1.81),
  // Class 300
  _asme(dn: 15, nps: '1/2"', cls: 300, odIn: 3.75, pcdIn: 2.625, holeIn: 0.62, n: 4, bolt: '1/2', tfIn: 0.50),
  _asme(dn: 20, nps: '3/4"', cls: 300, odIn: 4.62, pcdIn: 3.25, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.56),
  _asme(dn: 25, nps: '1"', cls: 300, odIn: 4.88, pcdIn: 3.50, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.62),
  _asme(dn: 32, nps: '1¼"', cls: 300, odIn: 5.25, pcdIn: 3.875, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.69),
  _asme(dn: 40, nps: '1½"', cls: 300, odIn: 6.12, pcdIn: 4.50, holeIn: 0.88, n: 4, bolt: '3/4', tfIn: 0.75),
  _asme(dn: 50, nps: '2"', cls: 300, odIn: 6.50, pcdIn: 5.00, holeIn: 0.75, n: 8, bolt: '5/8', tfIn: 0.81),
  _asme(dn: 65, nps: '2½"', cls: 300, odIn: 7.50, pcdIn: 5.875, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 0.94),
  _asme(dn: 80, nps: '3"', cls: 300, odIn: 8.25, pcdIn: 6.625, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 1.06),
  _asme(dn: 100, nps: '4"', cls: 300, odIn: 10.00, pcdIn: 7.875, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 1.19),
  _asme(dn: 125, nps: '5"', cls: 300, odIn: 11.00, pcdIn: 9.25, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 1.31),
  _asme(dn: 150, nps: '6"', cls: 300, odIn: 12.50, pcdIn: 10.625, holeIn: 0.88, n: 12, bolt: '3/4', tfIn: 1.38),
  _asme(dn: 200, nps: '8"', cls: 300, odIn: 15.00, pcdIn: 13.00, holeIn: 1.00, n: 12, bolt: '7/8', tfIn: 1.56),
  _asme(dn: 250, nps: '10"', cls: 300, odIn: 17.50, pcdIn: 15.25, holeIn: 1.12, n: 16, bolt: '1', tfIn: 1.81),
  _asme(dn: 300, nps: '12"', cls: 300, odIn: 20.50, pcdIn: 17.75, holeIn: 1.25, n: 16, bolt: '1-1/8', tfIn: 1.94),
  _asme(dn: 350, nps: '14"', cls: 300, odIn: 23.00, pcdIn: 20.25, holeIn: 1.25, n: 20, bolt: '1-1/8', tfIn: 2.06),
  _asme(dn: 400, nps: '16"', cls: 300, odIn: 25.50, pcdIn: 22.50, holeIn: 1.38, n: 20, bolt: '1-1/4', tfIn: 2.19),
  _asme(dn: 450, nps: '18"', cls: 300, odIn: 28.00, pcdIn: 24.75, holeIn: 1.38, n: 24, bolt: '1-1/4', tfIn: 2.31),
  _asme(dn: 500, nps: '20"', cls: 300, odIn: 30.50, pcdIn: 27.00, holeIn: 1.38, n: 24, bolt: '1-1/4', tfIn: 2.44),
  _asme(dn: 600, nps: '24"', cls: 300, odIn: 36.00, pcdIn: 32.00, holeIn: 1.62, n: 24, bolt: '1-1/2', tfIn: 2.69),
  // Class 600
  _asme(dn: 15, nps: '1/2"', cls: 600, odIn: 3.75, pcdIn: 2.625, holeIn: 0.62, n: 4, bolt: '1/2', tfIn: 0.56),
  _asme(dn: 20, nps: '3/4"', cls: 600, odIn: 4.62, pcdIn: 3.25, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.62),
  _asme(dn: 25, nps: '1"', cls: 600, odIn: 4.88, pcdIn: 3.50, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.69),
  _asme(dn: 32, nps: '1¼"', cls: 600, odIn: 5.25, pcdIn: 3.875, holeIn: 0.75, n: 4, bolt: '5/8', tfIn: 0.81),
  _asme(dn: 40, nps: '1½"', cls: 600, odIn: 6.12, pcdIn: 4.50, holeIn: 0.88, n: 4, bolt: '3/4', tfIn: 0.88),
  _asme(dn: 50, nps: '2"', cls: 600, odIn: 6.50, pcdIn: 5.00, holeIn: 0.75, n: 8, bolt: '5/8', tfIn: 1.00),
  _asme(dn: 65, nps: '2½"', cls: 600, odIn: 7.50, pcdIn: 5.875, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 1.12),
  _asme(dn: 80, nps: '3"', cls: 600, odIn: 8.25, pcdIn: 6.625, holeIn: 0.88, n: 8, bolt: '3/4', tfIn: 1.25),
  _asme(dn: 100, nps: '4"', cls: 600, odIn: 10.75, pcdIn: 8.50, holeIn: 1.00, n: 8, bolt: '7/8', tfIn: 1.50),
  _asme(dn: 125, nps: '5"', cls: 600, odIn: 13.00, pcdIn: 10.50, holeIn: 1.12, n: 8, bolt: '1', tfIn: 1.75),
  _asme(dn: 150, nps: '6"', cls: 600, odIn: 14.00, pcdIn: 11.50, holeIn: 1.12, n: 12, bolt: '1', tfIn: 1.88),
  _asme(dn: 200, nps: '8"', cls: 600, odIn: 16.50, pcdIn: 13.75, holeIn: 1.25, n: 12, bolt: '1-1/8', tfIn: 2.19),
  _asme(dn: 250, nps: '10"', cls: 600, odIn: 20.00, pcdIn: 17.00, holeIn: 1.38, n: 16, bolt: '1-1/4', tfIn: 2.50),
  _asme(dn: 300, nps: '12"', cls: 600, odIn: 22.00, pcdIn: 19.25, holeIn: 1.38, n: 20, bolt: '1-1/4', tfIn: 2.62),
  _asme(dn: 350, nps: '14"', cls: 600, odIn: 23.75, pcdIn: 20.75, holeIn: 1.50, n: 20, bolt: '1-3/8', tfIn: 2.75),
  _asme(dn: 400, nps: '16"', cls: 600, odIn: 27.00, pcdIn: 23.75, holeIn: 1.62, n: 20, bolt: '1-1/2', tfIn: 3.00),
  _asme(dn: 450, nps: '18"', cls: 600, odIn: 29.25, pcdIn: 25.75, holeIn: 1.75, n: 20, bolt: '1-5/8', tfIn: 3.25),
  _asme(dn: 500, nps: '20"', cls: 600, odIn: 32.00, pcdIn: 28.50, holeIn: 1.75, n: 24, bolt: '1-5/8', tfIn: 3.50),
  _asme(dn: 600, nps: '24"', cls: 600, odIn: 37.00, pcdIn: 33.00, holeIn: 2.00, n: 24, bolt: '1-7/8', tfIn: 4.00),
];

final Map<String, FlangeJointSpec> kFlangeJointIndex = {
  for (final s in [...kEn1092Flanges, ...kAsmeB165Flanges]) s.key: s,
};

FlangeJointSpec? lookupFlangeJoint(
        FlangeStandard standard, int dn, int rating) =>
    kFlangeJointIndex['${standard.name}_${dn}_$rating'];

List<int> flangeDns(FlangeStandard standard, int rating) {
  final src =
      standard == FlangeStandard.en1092 ? kEn1092Flanges : kAsmeB165Flanges;
  return [
    for (final s in src)
      if (s.rating == rating) s.dn
  ];
}

const kEnRatings = <int>[6, 10, 16, 25, 40];
const kAsmeRatings = <int>[150, 300, 600];

/// ISO 4032 m max + klucz; skok gwintu zwykłego.
const kMetricNuts = <String, FlangeNutSpec>{
  'M10': FlangeNutSpec(
      boltLabel: 'M10', heightMm: 8.4, wrenchLabel: '16 mm', pitchMm: 1.5),
  'M12': FlangeNutSpec(
      boltLabel: 'M12', heightMm: 10.8, wrenchLabel: '18 mm', pitchMm: 1.75),
  'M16': FlangeNutSpec(
      boltLabel: 'M16', heightMm: 14.8, wrenchLabel: '24 mm', pitchMm: 2),
  'M20': FlangeNutSpec(
      boltLabel: 'M20', heightMm: 18.0, wrenchLabel: '30 mm', pitchMm: 2.5),
  'M24': FlangeNutSpec(
      boltLabel: 'M24', heightMm: 21.5, wrenchLabel: '36 mm', pitchMm: 3),
  'M27': FlangeNutSpec(
      boltLabel: 'M27', heightMm: 23.8, wrenchLabel: '41 mm', pitchMm: 3),
  'M30': FlangeNutSpec(
      boltLabel: 'M30', heightMm: 25.6, wrenchLabel: '46 mm', pitchMm: 3.5),
  'M33': FlangeNutSpec(
      boltLabel: 'M33', heightMm: 28.7, wrenchLabel: '50 mm', pitchMm: 3.5),
  'M36': FlangeNutSpec(
      boltLabel: 'M36', heightMm: 31.0, wrenchLabel: '55 mm', pitchMm: 4),
  'M39': FlangeNutSpec(
      boltLabel: 'M39', heightMm: 33.4, wrenchLabel: '60 mm', pitchMm: 4),
  'M45': FlangeNutSpec(
      boltLabel: 'M45', heightMm: 36.0, wrenchLabel: '70 mm', pitchMm: 4.5),
};

/// ASME B18.2.2 heavy hex: klucz i wysokość ≈ d − 1/64".
final kInchNuts = <String, FlangeNutSpec>{
  '1/2': FlangeNutSpec(
      boltLabel: '1/2',
      heightMm: _in(0.5 - 1 / 64),
      wrenchLabel: '7/8"',
      pitchMm: _in(1 / 13)),
  '5/8': FlangeNutSpec(
      boltLabel: '5/8',
      heightMm: _in(0.625 - 1 / 64),
      wrenchLabel: '1-1/16"',
      pitchMm: _in(1 / 11)),
  '3/4': FlangeNutSpec(
      boltLabel: '3/4',
      heightMm: _in(0.75 - 1 / 64),
      wrenchLabel: '1-1/4"',
      pitchMm: _in(1 / 10)),
  '7/8': FlangeNutSpec(
      boltLabel: '7/8',
      heightMm: _in(0.875 - 1 / 64),
      wrenchLabel: '1-7/16"',
      pitchMm: _in(1 / 9)),
  '1': FlangeNutSpec(
      boltLabel: '1',
      heightMm: _in(1 - 1 / 64),
      wrenchLabel: '1-5/8"',
      pitchMm: _in(1 / 8)),
  '1-1/8': FlangeNutSpec(
      boltLabel: '1-1/8',
      heightMm: _in(1.125 - 1 / 64),
      wrenchLabel: '1-13/16"',
      pitchMm: _in(1 / 8)),
  '1-1/4': FlangeNutSpec(
      boltLabel: '1-1/4',
      heightMm: _in(1.25 - 1 / 64),
      wrenchLabel: '2"',
      pitchMm: _in(1 / 8)),
  '1-3/8': FlangeNutSpec(
      boltLabel: '1-3/8',
      heightMm: _in(1.375 - 1 / 64),
      wrenchLabel: '2-3/16"',
      pitchMm: _in(1 / 8)),
  '1-1/2': FlangeNutSpec(
      boltLabel: '1-1/2',
      heightMm: _in(1.5 - 1 / 64),
      wrenchLabel: '2-3/8"',
      pitchMm: _in(1 / 8)),
  '1-5/8': FlangeNutSpec(
      boltLabel: '1-5/8',
      heightMm: _in(1.625 - 1 / 64),
      wrenchLabel: '2-9/16"',
      pitchMm: _in(1 / 8)),
  '1-7/8': FlangeNutSpec(
      boltLabel: '1-7/8',
      heightMm: _in(1.875 - 1 / 64),
      wrenchLabel: '2-15/16"',
      pitchMm: _in(1 / 8)),
};

FlangeNutSpec? lookupNut(FlangeJointSpec spec) =>
    spec.metricBolt ? kMetricNuts[spec.boltLabel] : kInchNuts[spec.boltLabel];

/// Pole czynne ISO 898-1 Tab. 4; M45 z wzoru As = π/4·(d − 0,9382·P)².
const kMetricStressAreaMm2 = <String, double>{
  'M10': 58,
  'M12': 84.3,
  'M16': 157,
  'M20': 245,
  'M24': 353,
  'M27': 459,
  'M30': 561,
  'M33': 694,
  'M36': 817,
  'M39': 976,
  'M45': 1306,
};

const kMetricPitchMm = <String, double>{
  'M10': 1.5,
  'M12': 1.75,
  'M16': 2,
  'M20': 2.5,
  'M24': 3,
  'M27': 3,
  'M30': 3.5,
  'M33': 3.5,
  'M36': 4,
  'M39': 4,
  'M45': 4.5,
};

int metricRp02Mpa(String grade, String boltLabel) {
  final d = int.parse(boltLabel.substring(1));
  if (grade == '10.9') return 940;
  return d <= 16 ? 640 : 660;
}

const kFlangeJointSourcesPl =
    'Wymiary EN 1092-1:2018 z tabel publicznych (Zickwolff, RoyMech, Instal '
    'Ostrowiec, wyd. 2018). ASME B16.5 z Engineering ToolBox / Patriot Bolt / '
    'Rajendra. Nakrętki ISO 4032 i ASME B18.2.2. To nie jest kopia normy — '
    'przed zamówieniem i montażem sprawdź aktualne wydanie i procedurę złącza.';

const kFlangeJointSourcesEn =
    'EN 1092-1:2018 dimensions from public tables (Zickwolff, RoyMech, Instal '
    'Ostrowiec, 2018 edition). ASME B16.5 from Engineering ToolBox / Patriot '
    'Bolt / Rajendra. Nuts ISO 4032 and ASME B18.2.2. This is not a copy of '
    'the standard — check the current edition and the joint procedure before '
    'ordering and assembly.';
