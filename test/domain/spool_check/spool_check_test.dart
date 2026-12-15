// „Tolerancje spoola” — ocena pozycji i protokołu: tolerancje PFI ES-3
// (pasma DN, obrót otworów, wyrównanie czoła), zestawy wpisywane
// (EN 13480-4, projekt), granica włącznie, brak danych = brak werdyktu,
// kumulacja w protokole, kalkulatory, JSON i „następny spool”.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/domain/spool_check/spool_check.dart';

SpoolCheck _check({
  int? dn = 150,
  SpoolToleranceSet? set = SpoolToleranceSet.pfiEs3,
  SpoolUnit unit = SpoolUnit.mm,
  List<SpoolItem> items = const [],
}) =>
    SpoolCheck(
      id: 'c1',
      spoolNo: '100-P-1203-S02',
      date: '2026-10-18',
      dn: dn,
      unit: unit,
      toleranceSet: set,
      items: items,
    );

SpoolItem _ff(double? drawing, double? measured,
        {String id = 'i1', int? dn, double? tol}) =>
    SpoolItem(
      id: id,
      kind: SpoolItemKind.faceToFace,
      drawingMm: drawing,
      measuredMm: measured,
      dn: dn,
      toleranceMm: tol,
    );

SpoolItemResult _one(SpoolCheck c) => c.evaluate().items.single;

void main() {
  test('przeskalowanie skrajnej szczeliny nie blokuje zapisu protokołu', () {
    const it = SpoolItem(
        id: 'F1',
        kind: SpoolItemKind.faceTilt,
        baseMm: 300,
        tiltGaps: (a: double.maxFinite, b: 0.0, confirmed: true));
    final raw = jsonEncode(_check(items: [it]).toJson());
    final back = SpoolCheck.fromJson(jsonDecode(raw))!;
    expect(back.items.single.measuredMm, double.maxFinite);
    expect(_one(back).verdict, SpoolVerdict.out);
    expect(back.damagedOnLoad, 0);
    expect(spoolFloorMm(double.maxFinite), double.maxFinite);
  });

  test('zaokrąglenie do mikrometra stosuje ten sam zapas w mm co siatka spoola',
      () {
    // π × 300 × 0,572958 / 360 = 1,50000053634625… mm.
    expect(boltArcFromAngle(0.572958, 300), 1.501);
    expect(spoolCeilMicron(1.5), 1.5);
    expect(spoolCeilMicron(1.50000000001), 1.5);
    expect(spoolCeilMicron(1.50000001), 1.501);
    final check = _check(items: [
      const SpoolItem(
          id: 'F1',
          kind: SpoolItemKind.boltRotation,
          rotationByAngle: true,
          angleDeg: 0.572958,
          baseMm: 300,
          toleranceMm: 1.5)
    ]);
    expect(_one(check).verdict, SpoolVerdict.out);
  });

  test('niezgodność zapisanej odchyłki ze szczelinami wymaga potwierdzenia',
      () {
    final row = {
      'id': 'F1',
      'kind': 'faceTilt',
      'baseMm': 300,
      'measuredMm': 0.6,
      'gapAMm': 1.6,
      'gapBMm': 0.3
    };
    final check = SpoolCheck.fromJson(_check().toJson()..['items'] = [row])!;
    expect(check.damagedOnLoad, 1);
    expect(_one(check).verdict, SpoolVerdict.none);
    expect(_one(check).gaps, contains(SpoolGap.confirmGaps));
    final saved = SpoolCheck.fromJson(check.toJson())!;
    expect(saved.damagedOnLoad, 0);
    expect(saved.items.single.tiltGaps?.a, 1.6);
    expect(_one(saved).verdict, SpoolVerdict.none);
    final corrected = saved.withItem(saved.items.single
        .copyWith(tiltGaps: (a: 1.6, b: 0.3, confirmed: true)));
    expect(_one(corrected).verdict, SpoolVerdict.out);
    expect(SpoolCheck.fromJson(corrected.toJson())!.damagedOnLoad, 0);
    final duplicate = corrected.duplicateFor(
        newId: 'copy', now: DateTime(2026, 12, 15), itemId: (i) => 'id$i');
    expect(duplicate.items.single.tiltGaps, isNull);
    expect(duplicate.items.single.measuredMm, isNull);
    expect(_one(duplicate).verdict, SpoolVerdict.none);
  });

  test('uszkodzony wybór kąta nie zatwierdza ukrytego przesunięcia', () {
    for (final mode in [null, 'true', 1, 'false', false, true]) {
      final row = {
        'id': 'b1',
        'kind': 'boltRotation',
        'measuredMm': 0.1,
        'angleDeg': 1.0,
        'baseMm': 300,
        'tolMm': 1.5,
        'byAngle': mode
      };
      final c = SpoolCheck.fromJson(_check().toJson()..['items'] = [row])!;
      if (mode is bool) {
        expect(c.damagedOnLoad, 0);
        expect(_one(c).verdict, mode ? SpoolVerdict.out : SpoolVerdict.ok);
        continue;
      }
      expect(_one(c).verdict, SpoolVerdict.none);
      expect(_one(c).deviationMm, isNull);
      expect(c.damagedOnLoad, 1);
      final back = SpoolCheck.fromJson(c.toJson())!;
      expect(back.damagedOnLoad, 0);
      expect(_one(back).verdict, SpoolVerdict.none);
      final it = back.items.single;
      expect(it.measuredMm, 0.1);
      expect(it.angleDeg, 1);
      final angle = back.withItem(it.copyWith(rotationByAngle: true));
      expect(_one(angle).deviationMm, 2.618);
      expect(_one(angle).verdict, SpoolVerdict.out);
      expect(_one(back.withItem(it.copyWith(rotationByAngle: false))).verdict,
          SpoolVerdict.ok);
    }
  });

  test(
      'starszy zapis bez byAngle: sam łuk jest jednoznaczny, dwa pomiary wymagają wyboru',
      () {
    final row = <String, Object?>{
      'id': 'x',
      'kind': 'boltRotation',
      'measuredMm': 0.5
    };
    SpoolCheck read() =>
        SpoolCheck.fromJson(_check().toJson()..['items'] = [row])!;
    expect(read().damagedOnLoad, 0);
    expect(_one(read()).verdict, SpoolVerdict.ok);
    row['angleDeg'] = 1;
    expect(_one(read()).verdict, SpoolVerdict.none);
    expect(read().damagedOnLoad, 1);
  });

  test('JSON: zero jest prawidłową odchyłką, ale nie długością liniową', () {
    final c = _check(items: [
      _ff(2, 0),
      const SpoolItem(id: 'b', kind: SpoolItemKind.boltRotation, measuredMm: 0)
    ]);
    expect(c.evaluate().overall, SpoolOverall.incomplete);
    final back = SpoolCheck.fromJson(c.toJson())!;
    expect(back.evaluate().overall, SpoolOverall.incomplete);
    expect(back.items.first.measuredMm, isNull);
    expect(back.evaluate().items.last.verdict, SpoolVerdict.ok);
    expect(back.damagedOnLoad, 1);
  });

  test('JSON: brak rodzaju pozycji nie może dać zielonego protokołu', () {
    final raw = _check(items: [_ff(1250, 1253)]).toJson();
    raw['items'] = <Object?>[
      ...(raw['items'] as List),
      {'id': 'b', 'label': 'B7', 'kind': 'unknown', 'measuredMm': 42},
      null,
    ];
    final c = SpoolCheck.fromJson(raw)!;
    expect(c.evaluate().overall, SpoolOverall.incomplete);
    expect(c.evaluate().count(SpoolVerdict.none), 2);
    expect(c.items[1].label, 'B7');
    expect(c.items[1].measuredMm, isNull);
    final back = SpoolCheck.fromJson(jsonDecode(jsonEncode(c.toJson())))!;
    expect(back.damagedOnLoad, 0);
    expect(back.evaluate().overall, SpoolOverall.incomplete);
    expect(
        back
            .copyWith(items: [
              back.items.first.copyWith(measuredMm: 1254),
              ...back.items.skip(1)
            ])
            .evaluate()
            .overall,
        SpoolOverall.out);
    final next = back.duplicateFor(
        newId: 'copy', now: DateTime(2026, 12, 15), itemId: (i) => 'n$i');
    expect(next.items.length, 3);
    expect(
        next
            .withItem(next.items.first.copyWith(measuredMm: 1250))
            .evaluate()
            .overall,
        SpoolOverall.incomplete);
  });

  test('JSON: powielone ID i kolizja ID zastępczego nie łączą pomiarów', () {
    final raw = _check(items: [
      _ff(200, 201, id: 'same'),
      _ff(200, 207, id: 'same'),
      _ff(200, 199, id: ' '),
      _ff(200, 202, id: 'item-2'),
    ]).toJson();
    final c = SpoolCheck.fromJson(raw)!;
    expect(c.items.map((i) => i.id).toSet().length, 4);
    expect(c.items.last.id, 'item-2');
    expect(c.damagedOnLoad, 2);
    final edited = c.withItem(c.items.first.copyWith(measuredMm: 200));
    expect(edited.items.map((i) => i.measuredMm), [200, 207, 199, 202]);
    expect(edited.evaluate().overall, SpoolOverall.out);
    expect(SpoolCheck.fromJson(edited.toJson())!.damagedOnLoad, 0);
  });

  test('JSON: nieczytelna lista zachowuje brak pomiaru po dodaniu poprawnego',
      () {
    final raw = _check(dn: null).copyWith(spoolNo: '').toJson()
      ..['items'] = '?';
    final c = SpoolCheck.fromJson(raw)!;
    expect(c.isBlank, isFalse);
    expect(
        c.copyWith(items: [...c.items, _ff(25, 26, tol: 1)]).evaluate().overall,
        SpoolOverall.incomplete);
  });

  test(
      'ES-3 długości: DN150 ±3 mm (ostrzejsza z 1/8″ i 3,0 mm) — 3,0 mm '
      'w tolerancji, 3,001 mm poza', () {
    final ok = _one(_check(items: [_ff(1250, 1253)]));
    expect(ok.tolerance.mm, 3.0);
    expect(ok.tolerance.basis, SpoolToleranceBasis.es3Linear);
    expect(ok.deviationMm, 3.0);
    expect(ok.signedDeviationMm, 3.0);
    expect(ok.verdict, SpoolVerdict.ok);

    final short = _one(_check(items: [_ff(1250, 1247)]));
    expect(short.signedDeviationMm, -3.0);
    expect(short.verdict, SpoolVerdict.ok);

    expect(
        _one(_check(items: [_ff(1250, 1253.001)])).verdict, SpoolVerdict.out);
    expect(_one(_check(items: [_ff(1250, 1253.5)])).verdict, SpoolVerdict.out);
  });

  test(
      'ES-3 pasma: DN300–600 ±4,7625 mm (3/16″ ostrzejsze od 5,0 mm), '
      'DN650–900 ±6 mm (6,0 ostrzejsze od 1/4″), DN pośrednie do niższego '
      'pasma', () {
    expect(es3LinearBandFor(250)!.mm, 3.0);
    expect(es3LinearBandFor(275)!.mm, 3.0);
    expect(es3LinearBandFor(300)!.mm, 4.7625);
    expect(es3LinearBandFor(600)!.mm, 4.7625);
    expect(es3LinearBandFor(625)!.mm, 4.7625);
    expect(es3LinearBandFor(650)!.mm, 6.0);
    expect(es3LinearBandFor(900)!.mm, 6.0);
    expect(es3LinearBandFor(950), isNull);
    // DN pozycji zastępuje DN spoola.
    final r = _one(_check(dn: 150, items: [_ff(2000, 2004.5, dn: 400)]));
    expect(r.tolerance.mm, 4.7625);
    expect(r.tolerance.dn, 400);
    expect(r.verdict, SpoolVerdict.ok);
    expect(_one(_check(dn: 400, items: [_ff(2000, 2004.8)])).verdict,
        SpoolVerdict.out);
  });

  test('ES-3 bez DN albo powyżej DN 900 — brak werdyktu, nie OK', () {
    final noDn = _one(_check(dn: null, items: [_ff(1250, 1250)]));
    expect(noDn.verdict, SpoolVerdict.none);
    expect(noDn.gaps, [SpoolGap.noDn]);
    final big = _one(_check(dn: 1000, items: [_ff(1250, 1250)]));
    expect(big.verdict, SpoolVerdict.none);
    expect(big.gaps, [SpoolGap.dnBeyondEs3]);
    // Tolerancja z rysunku przy pozycji daje werdykt także dla DN 1000.
    final own = _one(_check(dn: 1000, items: [_ff(1250, 1254, tol: 5)]));
    expect(own.verdict, SpoolVerdict.ok);
    expect(own.tolerance.basis, SpoolToleranceBasis.drawing);
  });

  test(
      'cale: odchyłka dokładnie 1/8″ wobec tolerancji z rysunku 1/8″ — na '
      'granicy, w tolerancji; o 1/64″ więcej — poza', () {
    final tol = spoolToleranceToMm(1 / 8, SpoolUnit.inch);
    final drawing = parseSpoolLength('98 1/2', SpoolUnit.inch)!;
    final at = parseSpoolLength('98 5/8', SpoolUnit.inch)!;
    final over = parseSpoolLength('98 41/64', SpoolUnit.inch)!;
    final c = _check(unit: SpoolUnit.inch, items: [
      _ff(drawing, at, id: 'a', tol: tol),
      _ff(drawing, over, id: 'b', tol: tol),
    ]);
    final r = c.evaluate().items;
    expect(r[0].deviationMm, 3.175);
    expect(r[0].verdict, SpoolVerdict.ok);
    expect(r[1].verdict, SpoolVerdict.out);
    // Wobec ES-3 (3,0 mm — ostrzejsze od 1/8″) ta sama odchyłka jest poza.
    final es3 = _one(_check(unit: SpoolUnit.inch, items: [_ff(drawing, at)]));
    expect(es3.tolerance.mm, 3.0);
    expect(es3.verdict, SpoolVerdict.out);
  });

  test('werdykt niezależny od jednostki wyświetlania (mm ↔ cale)', () {
    final items = [
      _ff(1250, 1253, id: 'a'),
      _ff(1250, 1253.5, id: 'b'),
      const SpoolItem(
          id: 'c', kind: SpoolItemKind.faceTilt, measuredMm: 1.1, baseMm: 300),
      const SpoolItem(
          id: 'd', kind: SpoolItemKind.boltRotation, measuredMm: 1.6),
    ];
    final mm = _check(unit: SpoolUnit.mm, items: items).evaluate();
    final inch = _check(unit: SpoolUnit.inch, items: items).evaluate();
    expect([for (final r in inch.items) r.verdict],
        [for (final r in mm.items) r.verdict]);
    expect([for (final r in inch.items) r.deviationMm],
        [for (final r in mm.items) r.deviationMm]);
    expect([for (final r in inch.items) r.tolerance.mm],
        [for (final r in mm.items) r.tolerance.mm]);
    expect(inch.overall, mm.overall);
    expect(mm.overall, SpoolOverall.out);
    // Zmiana jednostki nie zmienia zapisanych wartości.
    final c = _check(items: items);
    final switched = c.copyWith(unit: SpoolUnit.inch);
    expect(jsonEncode(switched.items.map((i) => i.toJson()).toList()),
        jsonEncode(c.items.map((i) => i.toJson()).toList()));
  });

  test(
      'ES-3 skręt otworów: 1/16″ = 1,5875 mm na granicy; kąt na średnicy '
      'podziałowej → przesunięcie po obwodzie', () {
    SpoolItem rot(String id, double? mm) =>
        SpoolItem(id: id, kind: SpoolItemKind.boltRotation, measuredMm: mm);
    final r = _check(items: [rot('a', 1.5875), rot('b', 1.6)]).evaluate();
    expect(r.items[0].tolerance.mm, 1.5875);
    expect(r.items[0].verdict, SpoolVerdict.ok);
    expect(r.items[1].verdict, SpoolVerdict.out);

    // 0,5° na PCD 241,3 mm (DN150 CL150) → π·241,3·0,5/360 = 1,0529 mm.
    expect(boltArcFromAngle(0.5, 241.3), 1.053);
    expect(boltAngleFromArc(1.053, 241.3), closeTo(0.5, 0.001));
    final byAngle = _one(_check(items: [
      const SpoolItem(
          id: 'x',
          kind: SpoolItemKind.boltRotation,
          rotationByAngle: true,
          angleDeg: 0.5,
          baseMm: 241.3),
    ]));
    expect(byAngle.deviationMm, 1.053);
    expect(byAngle.verdict, SpoolVerdict.ok);
    // Kąt bez średnicy podziałowej — brak werdyktu.
    final noPcd = _one(_check(items: [
      const SpoolItem(
          id: 'y',
          kind: SpoolItemKind.boltRotation,
          rotationByAngle: true,
          angleDeg: 0.5),
    ]));
    expect(noPcd.verdict, SpoolVerdict.none);
    expect(noPcd.gaps, contains(SpoolGap.noPcd));
  });

  test(
      'ES-3 nachylenie czoła: 3/64″ na stopę lub 1/32″ — co większe; brak '
      'średnicy → brak werdyktu', () {
    // Ø 150 mm: 3/64″/stopę × 150 = 0,586 mm < 1/32″ → 0,79375 mm.
    expect(es3FaceAlignmentLimitMm(150), 0.79375);
    // Ø 300 mm: 0,00390625 × 300 = 1,171875 mm.
    expect(es3FaceAlignmentLimitMm(300), 1.171875);
    // Ø 12″ = 304,8 mm → dokładnie 3/64″.
    expect(es3FaceAlignmentLimitMm(304.8), spoolToleranceFromInch(3 / 64));
    SpoolItem tilt(String id, double dev, double? d) => SpoolItem(
        id: id, kind: SpoolItemKind.faceTilt, measuredMm: dev, baseMm: d);
    final r = _check(items: [
      tilt('a', 0.79375, 150),
      tilt('b', 0.8, 150),
      tilt('c', 1.171875, 300),
      tilt('d', 0.5, null),
    ]).evaluate();
    expect(r.items[0].verdict, SpoolVerdict.ok);
    expect(r.items[1].verdict, SpoolVerdict.out);
    expect(r.items[2].verdict, SpoolVerdict.ok);
    expect(r.items[3].verdict, SpoolVerdict.none);
    expect(r.items[3].gaps, [SpoolGap.noDiameter]);
  });

  test(
      'kalkulator nachylenia: szczeliny 0,9 i 0,3 mm na Ø 300 → 0,6 mm, '
      '0,115°, 2 mm/m; przeliczenie na inną średnicę w górę', () {
    final t = faceTiltFromGaps(0.9, 0.3, 300)!;
    expect(t.deviationMm, 0.6);
    expect(t.angleDeg, closeTo(0.11459, 0.00001));
    expect(t.mmPerM, closeTo(2.0, 1e-9));
    expect(faceTiltFromGaps(0.9, null, 300), isNull);
    expect(faceTiltFromGaps(0.9, 0.3, 0), isNull);
    // 0,6 mm na Ø 300 → na Ø 350: 0,7 mm.
    expect(spoolScaleDeviation(0.6, 300, 350), 0.7);
    expect(spoolScaleDeviation(0.6, 300, 333), 0.666);
    expect(spoolScaleDeviation(0.6, 300, 334), 0.668);
  });

  test(
      'ES-3 nie podaje przesunięcia bocznego i prostoliniowości — brak '
      'werdyktu bez tolerancji z projektu', () {
    final r = _check(items: [
      const SpoolItem(
          id: 'a', kind: SpoolItemKind.branchOffset, measuredMm: 0.5),
      const SpoolItem(id: 'b', kind: SpoolItemKind.straightness, measuredMm: 2),
      const SpoolItem(
          id: 'c',
          kind: SpoolItemKind.straightness,
          measuredMm: 2,
          baseMm: 6000,
          toleranceMm: 3),
    ]).evaluate();
    expect(r.items[0].verdict, SpoolVerdict.none);
    expect(r.items[0].gaps, [SpoolGap.notInEs3]);
    expect(r.items[1].verdict, SpoolVerdict.none);
    expect(r.items[2].verdict, SpoolVerdict.ok);
    expect(r.items[2].tolerance.basis, SpoolToleranceBasis.drawing);
  });

  test(
      'EN 13480-4 i „z projektu”: bez wpisanej tolerancji brak werdyktu; '
      'z wpisaną — werdykt i podstawa oceny', () {
    for (final set in [SpoolToleranceSet.en13480, SpoolToleranceSet.project]) {
      final none = _one(_check(set: set, items: [_ff(1250, 1250)]));
      expect(none.verdict, SpoolVerdict.none, reason: set.name);
      expect(none.gaps, [SpoolGap.noTolerance], reason: set.name);
      final r = _check(set: set, items: [
        _ff(1250, 1252, id: 'a', tol: 2),
        _ff(1250, 1252.5, id: 'b', tol: 2),
      ]).evaluate();
      expect(r.items[0].verdict, SpoolVerdict.ok, reason: set.name);
      expect(r.items[1].verdict, SpoolVerdict.out, reason: set.name);
      expect(
          r.items[0].tolerance.basis,
          set == SpoolToleranceSet.en13480
              ? SpoolToleranceBasis.en13480
              : SpoolToleranceBasis.project);
    }
  });

  test('brak wymiaru z rysunku albo pomiaru — brak werdyktu, nie OK', () {
    final noDrawing = _one(_check(items: [_ff(null, 1250)]));
    expect(noDrawing.verdict, SpoolVerdict.none);
    expect(noDrawing.gaps, [SpoolGap.noDrawing]);
    final noMeasured = _one(_check(items: [_ff(1250, null)]));
    expect(noMeasured.verdict, SpoolVerdict.none);
    expect(noMeasured.gaps, [SpoolGap.noMeasured]);
    expect(noMeasured.deviationMm, isNull);
    final noDev = _one(_check(items: [
      const SpoolItem(id: 'r', kind: SpoolItemKind.boltRotation),
    ]));
    expect(noDev.verdict, SpoolVerdict.none);
    expect(noDev.gaps, [SpoolGap.noMeasured]);
  });

  test(
      'kumulacja: spool OK tylko, gdy wszystkie pozycje mają werdykt i są '
      'w tolerancji; jedna poza — spool poza', () {
    final allOk = _check(items: [
      _ff(1250, 1252, id: 'a'),
      _ff(800, 799, id: 'b'),
      const SpoolItem(id: 'c', kind: SpoolItemKind.boltRotation, measuredMm: 1),
    ]).evaluate();
    expect(allOk.overall, SpoolOverall.ok);
    expect(allOk.count(SpoolVerdict.ok), 3);

    final oneMissing = _check(items: [
      _ff(1250, 1252, id: 'a'),
      _ff(800, null, id: 'b'),
    ]).evaluate();
    expect(oneMissing.overall, SpoolOverall.incomplete);

    final oneOut = _check(items: [
      _ff(1250, 1252, id: 'a'),
      _ff(800, null, id: 'b'),
      _ff(600, 605, id: 'c'),
    ]).evaluate();
    expect(oneOut.overall, SpoolOverall.out);
    expect(oneOut.count(SpoolVerdict.out), 1);
  });

  test('pusty protokół — brak pozycji, nie OK; pusty nie jest zapisywany', () {
    final c = SpoolCheck.blank(id: 'n', now: DateTime(2026, 10, 18, 9));
    expect(c.evaluate().overall, SpoolOverall.empty);
    expect(c.isBlank, isTrue);
    expect(c.date, '2026-10-18');
    expect(c.toleranceSet, SpoolToleranceSet.pfiEs3);
    expect(c.copyWith(spoolNo: 'S1').isBlank, isFalse);
  });

  test('własna tolerancja poza zakresem (0 albo ponad 50 mm) — brak werdyktu',
      () {
    expect(spoolToleranceValid(0), isFalse);
    expect(spoolToleranceValid(50), isTrue);
    expect(spoolToleranceValid(50.1), isFalse);
    final r = _one(_check(items: [_ff(1250, 1250, tol: 60)]));
    expect(r.verdict, SpoolVerdict.none);
    expect(r.gaps, [SpoolGap.toleranceInvalid]);
  });

  test('JSON: zapis i odczyt bez strat', () {
    final c = _check(set: SpoolToleranceSet.en13480, items: [
      _ff(1250, 1252.5, id: 'a', dn: 200, tol: 2),
      const SpoolItem(
          id: 'b',
          kind: SpoolItemKind.boltRotation,
          rotationByAngle: true,
          angleDeg: 0.25,
          baseMm: 241.3,
          label: 'F2',
          note: 'po obróceniu'),
    ]).copyWith(
        isoNo: 'ISO-1203',
        drawingNo: 'D-77',
        revision: 'C',
        inspector: 'J. Kowalski',
        enGrade: '2',
        notes: 'uwagi');
    final raw = jsonDecode(jsonEncode(spoolChecksToJson([c])));
    final parsed = spoolChecksParse(raw);
    expect(parsed.damaged, isFalse);
    final back = parsed.checks.single;
    expect(jsonEncode(back.toJson()), jsonEncode(c.toJson()));
    expect(back.items[1].rotationByAngle, isTrue);
    expect(back.enGrade, '2');
  });

  test(
      'JSON: nieczytelna tolerancja nie jest zastępowana normą — brak '
      'werdyktu i znacznik uszkodzenia', () {
    final json = _check(items: [_ff(1250, 1251, tol: 2)]).toJson();
    ((json['items'] as List).single as Map)['tolMm'] = 'dwa';
    final parsed = spoolChecksParse([json]);
    expect(parsed.damaged, isTrue);
    final c = parsed.checks.single;
    expect(c.damagedOnLoad, 1);
    final r = _one(c);
    expect(r.item.toleranceDamaged, isTrue);
    expect(r.verdict, SpoolVerdict.none);
    expect(r.gaps, [SpoolGap.toleranceDamaged]);
    // Znacznik przeżywa zapis — dopóki monter nie wpisze tolerancji.
    final again = SpoolCheck.fromJson(jsonDecode(jsonEncode(c.toJson())))!;
    expect(again.items.single.toleranceDamaged, isTrue);
    expect(again.damagedOnLoad, 0);
    final fixed = c.items.single.copyWith(toleranceMm: 2.5);
    expect(fixed.toleranceDamaged, isFalse);
    expect(_one(c.withItem(fixed)).verdict, SpoolVerdict.ok);
  });

  test(
      'JSON: nieznana pozycja zachowana, brak ID protokołu policzony; '
      'nieczytelny zestaw → brak werdyktu', () {
    final good = _check(items: [_ff(1250, 1251)]).toJson();
    final badKind = {
      ...good,
      'id': 'c2',
      'items': [
        {'id': 'x', 'kind': 'kolano'},
        _ff(1250, 1251, id: 'y').toJson(),
      ],
    };
    final badSet = {...good, 'id': 'c3', 'set': 'ISO'};
    final parsed = spoolChecksParse([
      good,
      badKind,
      badSet,
      {'date': 'x'}
    ]);
    expect(parsed.droppedChecks, 1);
    expect(parsed.damagedEntries, 2);
    expect(parsed.checks.map((c) => c.id), ['c1', 'c2', 'c3']);
    expect(parsed.checks[1].items.last.id, 'y');
    expect(parsed.checks[1].items.first.kind, SpoolItemKind.unreadable);
    expect(parsed.checks[1].evaluate().overall, SpoolOverall.incomplete);
    final unreadable = parsed.checks[2];
    expect(unreadable.toleranceSet, isNull);
    expect(_one(unreadable).verdict, SpoolVerdict.none);
    expect(_one(unreadable).gaps, contains(SpoolGap.setUnreadable));
    expect(() => spoolChecksParse({'not': 'a list'}), throwsFormatException);
  });

  test(
      'następny spool z serii: wymiary z rysunku i tolerancje zostają, '
      'pomiary nie; numer +1', () {
    final c = _check(set: SpoolToleranceSet.project, items: [
      _ff(1250, 1252, id: 'a', tol: 2),
      const SpoolItem(
          id: 'b',
          kind: SpoolItemKind.faceTilt,
          measuredMm: 0.4,
          baseMm: 300,
          toleranceMm: 1),
    ]).copyWith(inspector: 'J. Kowalski', notes: 'stare uwagi');
    var n = 0;
    final d = c.duplicateFor(
        newId: 'c9', now: DateTime(2026, 10, 19), itemId: (_) => 'n${n++}');
    expect(d.id, 'c9');
    expect(d.spoolNo, '100-P-1203-S03');
    expect(d.date, '2026-10-19');
    expect(d.inspector, 'J. Kowalski');
    expect(d.toleranceSet, SpoolToleranceSet.project);
    expect(d.notes, isEmpty);
    expect(d.items.map((i) => i.id), ['n0', 'n1']);
    expect(d.items[0].drawingMm, 1250);
    expect(d.items[0].toleranceMm, 2);
    expect(d.items.map((i) => i.measuredMm), everyElement(isNull));
    expect(d.items[1].baseMm, 300);
    expect(d.evaluate().overall, SpoolOverall.incomplete);
  });

  test(
      'następny spool: nieczytelny zestaw zostaje nieczytelny, uszkodzona '
      'tolerancja — uszkodzona (bez podstawienia ES-3 w kopii)', () {
    final json = _check(items: [_ff(1250, 1251, tol: 2)]).toJson();
    json['set'] = 'ISO';
    ((json['items'] as List).single as Map)['tolMm'] = 'dwa';
    final damaged = SpoolCheck.fromJson(json)!;
    expect(damaged.toleranceSet, isNull);
    expect(damaged.items.single.toleranceDamaged, isTrue);
    final d = damaged.duplicateFor(
        newId: 'c2', now: DateTime(2026, 10, 19), itemId: (_) => 'n');
    expect(d.toleranceSet, isNull);
    expect(d.items.single.toleranceDamaged, isTrue);
    final r = d
        .copyWith(items: [
          d.items.single.copyWith(measuredMm: 1251),
        ])
        .evaluate()
        .items
        .single;
    expect(r.verdict, SpoolVerdict.none);
    expect(r.gaps, contains(SpoolGap.setUnreadable));
    // Sam zestaw w porządku, tolerancja uszkodzona — w kopii też bez ES-3.
    final onlyTol = damaged.copyWith(toleranceSet: SpoolToleranceSet.pfiEs3);
    final d2 = onlyTol.duplicateFor(
        newId: 'c3', now: DateTime(2026, 10, 19), itemId: (_) => 'm');
    final r2 = d2
        .copyWith(items: [
          d2.items.single.copyWith(measuredMm: 1251),
        ])
        .evaluate()
        .items
        .single;
    expect(r2.tolerance.basis, isNot(SpoolToleranceBasis.es3Linear));
    expect(r2.gaps, [SpoolGap.toleranceDamaged]);
    expect(r2.verdict, SpoolVerdict.none);
  });

  test(
      'numer następnego spoola: S02-R1 → S03-R1, SP-9 → SP-10, s09 → s10; '
      '„A” i pusty → puste (bez duplikatu)', () {
    expect(spoolNextNo('100-P-1203-S02-R1'), '100-P-1203-S03-R1');
    expect(spoolNextNo('100-P-1203-S02'), '100-P-1203-S03');
    expect(spoolNextNo('SP-9'), 'SP-10');
    expect(spoolNextNo('s09'), 's10');
    expect(spoolNextNo('ISO-1203-sp_099'), 'ISO-1203-sp_100');
    // „S” w środku słowa (ISO) to nie numer spoola — ostatnia grupa cyfr.
    expect(spoolNextNo('ISO-1203'), 'ISO-1204');
    expect(spoolNextNo('L-101-F1'), 'L-101-F2');
    expect(spoolNextNo('A'), '');
    expect(spoolNextNo(''), '');
    expect(spoolNextNo('  '), '');
    expect(spoolNoKey(' S-01 '), spoolNoKey('s-01'));
    final dup = _check(items: [_ff(1250, 1251)]).copyWith(spoolNo: 'A');
    expect(
        dup
            .duplicateFor(
                newId: 'x', now: DateTime(2026, 10, 19), itemId: (_) => 'i')
            .spoolNo,
        isEmpty);
  });

  test(
      'tolerancja niesymetryczna z projektu (+0 / −3): werdykt wg znaku '
      'odchyłki; jedna wartość — brak werdyktu; tylko zestaw „z projektu”', () {
    SpoolItem asym(String id, double measured,
            {double? plus = 0, double? minus = 3}) =>
        SpoolItem(
            id: id,
            kind: SpoolItemKind.faceToFace,
            drawingMm: 1250,
            measuredMm: measured,
            tolPlusMm: plus,
            tolMinusMm: minus);
    final r = _check(set: SpoolToleranceSet.project, items: [
      asym('a', 1247),
      asym('b', 1246.999),
      asym('c', 1250),
      asym('d', 1250.001),
      asym('e', 1251, plus: null),
      asym('f', 1250, plus: 0, minus: 0),
    ]).evaluate().items;
    expect(r[0].verdict, SpoolVerdict.ok);
    expect(r[0].tolerance.isAsymmetric, isTrue);
    expect(r[0].tolerance.basis, SpoolToleranceBasis.project);
    expect(r[1].verdict, SpoolVerdict.out);
    expect(r[2].verdict, SpoolVerdict.ok);
    expect(r[3].verdict, SpoolVerdict.out);
    expect(r[4].verdict, SpoolVerdict.none);
    expect(r[4].gaps, [SpoolGap.toleranceAsymIncomplete]);
    expect(r[5].gaps, [SpoolGap.toleranceInvalid]);
    // Niesymetryczna wygrywa z ± tej samej pozycji.
    final both = _one(_check(set: SpoolToleranceSet.project, items: [
      asym('g', 1251).copyWith(toleranceMm: 5),
    ]));
    expect(both.verdict, SpoolVerdict.out);
    // Przy ES-3 pola + / − nie działają — obowiązuje pasmo ES-3.
    final es3 = _one(_check(items: [asym('h', 1251)]));
    expect(es3.tolerance.basis, SpoolToleranceBasis.es3Linear);
    expect(es3.verdict, SpoolVerdict.ok);
    // JSON: zapis i odczyt; nieczytelna część → uszkodzona tolerancja.
    final c = _check(set: SpoolToleranceSet.project, items: [asym('a', 1247)]);
    final back = SpoolCheck.fromJson(jsonDecode(jsonEncode(c.toJson())))!;
    expect(back.items.single.tolPlusMm, 0);
    expect(back.items.single.tolMinusMm, 3);
    expect(back.damagedOnLoad, 0);
    final bad = c.toJson();
    ((bad['items'] as List).single as Map)['tolMinusMm'] = -1;
    final broken = SpoolCheck.fromJson(bad)!;
    expect(broken.damagedOnLoad, 1);
    expect(broken.items.single.toleranceDamaged, isTrue);
    expect(broken.items.single.tolPlusMm, isNull);
    expect(_one(broken).verdict, SpoolVerdict.none);
  });
}
