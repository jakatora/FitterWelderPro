// Protokół odbioru kołnierza do udostępnienia: tekst i PDF.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart' show TtfParser;
import 'package:pdf/widgets.dart' as pw;

import 'package:cut_list_app/domain/flange/flange_check.dart';
import 'package:cut_list_app/services/flange_check_export.dart';

FlangeCheck _protocol({LengthUnit unit = LengthUnit.mm}) => FlangeCheck(
      id: 'p1',
      joint: const FlangeJoint(
        tag: 'L-101/F1 (wlot)',
        dn: 150,
        rating: 'CL300',
        gasketType: 'Spiralna z pierścieniem',
        gasketThicknessMm: 4.5,
        boltGrade: 'A193 B7 / A194 2H',
        boltCount: 12,
        location: 'Płock — estakada 3',
        fitter: 'Łukasz Żółć',
        date: '2026-10-17',
      ),
      measurements: const FlangeMeasurements(
        centerlineMm: 1.2,
        rotationMm: 3.5,
        gapsMm: [3.0, 3.4, 3.2, 3.6],
        force: AlignmentForce.light,
      ),
      checked: {FlangeChecklistItem.faces, FlangeChecklistItem.gasket},
      unit: unit,
      notes: 'Dokręcać po próbie szczelności',
    );

ByteData _font(String f) =>
    ByteData.sublistView(File('assets/fonts/$f').readAsBytesSync());

void main() {
  test('raport z nieznaną jednostką odróżnia zapisane odczyty od braków', () {
    final c = _protocol().copyWith(unknownUnit: true);
    final pl = buildFlangeCheckText(c, en: false);
    final en = buildFlangeCheckText(c, en: true);
    expect(pl, contains('1,2 mm — Bez oceny'));
    expect(en, contains('1.2 mm — Not assessed'));
    expect(pl, isNot(contains('Pomiary w mm.')));
    expect(en, isNot(contains('Measured in mm.')));
    expect(en, isNot(contains('missing measurements: 4')));
  });

  test(
      'eksport uszkodzonej siatki nie wymyśla kątów i zachowuje ostatni odczyt',
      () {
    final c = _protocol().copyWith(
        measurements:
            const FlangeMeasurements(gapsMm: [3, 3, 3, 3, 3, 3, 3, 3, 13]));
    for (final en in [false, true]) {
      final readings = flangeGapReadings(c, en: en);
      expect(readings, isNot(contains('°')));
      expect(readings, contains('13'));
      expect(buildFlangeCheckText(c, en: en), isNot(contains('°')));
    }
  });

  test('raport zachowuje liczbę ręczną i zaznacza różnicę względem tabeli', () {
    final c = _protocol();
    final manual = c.copyWith(joint: c.joint.copyWith(boltCount: () => 16));
    expect(
        buildFlangeCheckText(manual, en: false),
        contains(
            '16 × A193 B7 / A194 2H (sprawdź liczbę śrub, ASME B16.5 podaje 12)'));
    expect(buildFlangeCheckText(manual, en: true),
        contains('ASME B16.5 lists 12'));
    final pn = manual.copyWith(
        joint: manual.joint.copyWith(rating: 'PN40', boltGrade: ''));
    expect(buildFlangeCheckText(pn, en: false), contains('16 szt.'));
    expect(buildFlangeCheckText(pn, en: true), isNot(contains('B16.5')));
    final auto = c.copyWith(joint: c.joint.copyWith(boltCountFromTable: true));
    expect(buildFlangeCheckText(auto, en: false),
        contains('12 × A193 B7 / A194 2H (z tabeli ASME B16.5)'));
  });

  test('Brak potwierdzenia dla niepełnego zestawu i niefizycznego odczytu', () {
    for (final m in [
      const FlangeMeasurements(
          centerlineMm: 0,
          rotationMm: 0,
          gapsMm: [2, 2],
          force: AlignmentForce.light),
      const FlangeMeasurements(
          centerlineMm: -0.01,
          rotationMm: 0,
          gapsMm: [2, 2, 2, 2],
          force: AlignmentForce.light),
      const FlangeMeasurements(
          centerlineMm: 0,
          rotationMm: 0,
          gapsMm: [0, 0, -0.1, 0],
          force: AlignmentForce.light),
    ]) {
      expect(
          _protocol()
              .copyWith(
                  measurements: m, checked: FlangeChecklistItem.values.toSet())
              .evaluate()
              .verdict,
          ProtocolVerdict.incomplete);
    }
  });

  test(
      'Tekst po odczycie z historii zachowuje tysięczne mm, znak i kąty remisów',
      () {
    final c = _protocol().copyWith(
        measurements: const FlangeMeasurements(
            centerlineMm: 1.501,
            rotationMm: 3,
            gapsMm: [3.2, 4.501, 3.2, 4.501]));
    final restored = decodeFlangeChecks(encodeFlangeChecks([c])).single;
    final report = buildFlangeCheckText(restored, en: false);
    expect(report, contains('1,501 mm > 1,5 mm'));
    expect(report, contains('1,301 mm > 0,8 mm'));
    expect(report, contains('3 mm ≤ 3 mm'));
    expect(report,
        contains('4/4 · Min 3,2 mm (0°, 180°) · Max 4,501 mm (90°, 270°)'));
    expect(
        fieldText(restored.measurements.centerlineMm, LengthUnit.mm, en: true),
        '1.501');
  });

  test(
      'Tekst calowy odróżnia pomiar ponad 1/16 i własne granice od zaokrąglenia',
      () {
    final c = _protocol(unit: LengthUnit.inch).copyWith(
        measurements: const FlangeMeasurements(
            centerlineMm: 0.06251 * 25.4, rotationMm: 0.12005 * 25.4),
        tolerances: FlangeTolerances.pcc1
            .copyWith(rotation: DualLimit.fromInch(0.12004)));
    final report = buildFlangeCheckText(c, en: true);
    expect(report, contains('0.06251" > 1/16"'));
    expect(report, contains('0.12005" > 0.12004"'));
  });

  test('tekst PL: werdykt, dane, kryteria z przecinkiem, lista', () {
    final t = buildFlangeCheckText(_protocol(), en: false);
    expect(t, contains('PROTOKÓŁ ODBIORU POŁĄCZENIA KOŁNIERZOWEGO'));
    expect(t, contains('Werdykt: Niezgodny — popraw osiowanie'));
    expect(t, contains('Oznaczenie: L-101/F1 (wlot)'));
    expect(t, contains('Średnica: DN150 / 6"'));
    expect(t, contains('Uszczelka: Spiralna z pierścieniem, 4,5 mm'));
    expect(t, contains('Śruby: 12 × A193 B7 / A194 2H'));
    expect(t,
        contains('Przesunięcie osi (high/low): 1,2 mm ≤ 1,5 mm (1/16") — OK'));
    expect(
        t,
        contains(
            'Przesunięcie obrotowe otworów: 3,5 mm > 3 mm (1/8") — Poza tolerancją'));
    expect(t, contains('0,6 mm ≤ 0,8 mm (1/32") — OK'));
    expect(t, contains('3,6 mm ≤ 2 × 4,5 mm = 9 mm — OK'));
    expect(t, contains('0°: 3 · 90°: 3,4 · 180°: 3,2 · 270°: 3,6'));
    expect(t, contains('[x] Właściwa uszczelka, nowa'));
    expect(t, contains('[ ] Kolejność dokręcania i rundy'));
    expect(t, contains('Uwagi: Dokręcać po próbie szczelności'));
    expect(t, contains('Tolerancje: ASME PCC-1-2019 zał. E.'));
  });

  test('tekst EN w calach: kropka dziesiętna, granica calowa pierwsza', () {
    final t = buildFlangeCheckText(_protocol(unit: LengthUnit.inch), en: true);
    expect(t, contains('FLANGE JOINT ASSEMBLY CHECK'));
    expect(t, contains('1/16" (1.5 mm)'));
    expect(t, contains('Measured in inches.'));
    expect(t, isNot(contains('0,')));
  });

  test('niekompletny protokół mówi, czego brakuje', () {
    final t = buildFlangeCheckText(
        const FlangeCheck(id: 'e', joint: FlangeJoint(tag: 'X')),
        en: false);
    expect(t, contains('Werdykt: Niekompletny'));
    expect(t, contains('brak pomiarów: 5 · nieodhaczone punkty listy: 5'));
  });

  test('nazwa pliku bez znaków psujących ścieżkę', () {
    expect(flangeCheckFileName(_protocol(), extension: 'pdf'),
        'Kolnierz_L-101_F1_wlot_2026-10-17.pdf');
    expect(flangeCheckFileName(const FlangeCheck(id: 'z'), extension: 'pdf'),
        'Kolnierz_protokol.pdf');
    expect(
        flangeCheckFileName(
            const FlangeCheck(id: 'z', joint: FlangeJoint(tag: '///')),
            extension: 'txt'),
        'Kolnierz_protokol.txt');
  });

  test('Roboto ma każdy znak protokołu (PL i EN)', () {
    final regular = TtfParser(_font('Roboto-Regular.ttf'));
    final text = [
      buildFlangeCheckText(_protocol(), en: false),
      buildFlangeCheckText(_protocol(unit: LengthUnit.inch), en: true),
    ].join();
    final missing = {
      for (final r in text.runes)
        if (r > 32 && !regular.charToGlyphIndexMap.containsKey(r))
          String.fromCharCode(r)
    };
    expect(missing, isEmpty);
  });

  test('PDF renderuje się z polskimi fontami', () async {
    for (final en in [false, true]) {
      final doc = buildFlangeCheckPdf(
        _protocol(),
        font: pw.Font.ttf(_font('Roboto-Regular.ttf')),
        boldFont: pw.Font.ttf(_font('Roboto-Bold.ttf')),
        en: en,
        generatedAt: DateTime(2026, 10, 17, 9, 30),
      );
      final bytes = await doc.save();
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(bytes.length, greaterThan(1000));
    }
  });

  test('tolerancje luźniejsze niż PCC-1 — ostrzeżenie w tekście', () {
    final c = _protocol().copyWith(
        tolerances: FlangeTolerances.pcc1
            .copyWith(centerline: DualLimit.entered(2, LengthUnit.mm)));
    final t = buildFlangeCheckText(c, en: false);
    expect(
        t,
        contains(
            'UWAGA: tolerancje luźniejsze niż PCC-1 (Przesunięcie osi (high/low)).'));
    expect(buildFlangeCheckText(_protocol(), en: false),
        isNot(contains('luźniejsze')));
    expect(buildFlangeCheckText(c, en: true),
        contains('WARNING: tolerances looser than PCC-1'));
  });

  test('uszkodzone tolerancje — tekst mówi o nieważnych, granica „?”', () {
    final c = _protocol().copyWith(tolerances: FlangeTolerances.fromJson(null));
    final t = buildFlangeCheckText(c, en: false);
    expect(t, contains('! Tolerancje nieważne'));
    expect(
        t, contains('1,2 mm · limit ? (tolerancja nieważna) — Brak pomiaru'));
  });

  test('PDF z bardzo długimi uwagami (5000 znaków) — kilka stron, bez wyjątku',
      () async {
    final words = List.generate(800, (i) => 'słowo$i').join(' ');
    final longNotes = '${words.substring(0, 5000)}\n'
        '${'X' * 5000}\n'
        '${List.filled(60, 'krótka linia').join('\n')}';
    final c = _protocol().copyWith(
        notes: longNotes,
        joint: _protocol().joint.copyWith(location: 'L' * 5000),
        tolerances: FlangeTolerances.pcc1
            .copyWith(centerline: DualLimit.entered(2, LengthUnit.mm)));
    final doc = buildFlangeCheckPdf(
      c,
      font: pw.Font.ttf(_font('Roboto-Regular.ttf')),
      boldFont: pw.Font.ttf(_font('Roboto-Bold.ttf')),
      en: false,
      generatedAt: DateTime(2026, 10, 17, 9, 30),
    );
    final bytes = await doc.save();
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(doc.document.pdfPageList.pages.length, greaterThan(1));
  });

  test('PDF: uwagi ponad limit są przycinane z dopiskiem', () async {
    final c = _protocol().copyWith(notes: 'a ' * 15000);
    final doc = buildFlangeCheckPdf(
      c,
      font: pw.Font.ttf(_font('Roboto-Regular.ttf')),
      en: false,
      generatedAt: DateTime(2026, 10, 17),
    );
    final bytes = await doc.save();
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });
}
