import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/features/pid_model/pid_guide.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/i18n/app_language.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<GuideEntry> guide;
  setUpAll(() async => guide = await GuideEntry.load());

  test(
      'each German legend row and both complete translated names open the same symbol',
      () {
    final legend = guide.where((e) => e.source == 'legend');
    expect(legend, hasLength(44));
    for (final e in legend) {
      for (final name in [e.original, e.title(true), e.title(false)]) {
        expect(guideForMark(name, guide), same(e), reason: name);
        expect(e.matches(name), isTrue, reason: name);
      }
    }
  });

  test('Dutch terms resolve in the local legend without an online translation',
      () {
    for (final (nl, de) in [
      ('Kogelkraan', 'Kugelhahn'),
      ('Terugslagklep', 'Rückschlagventil'),
      ('Zuigercompressor', 'Kolbenverdichter'),
      ('Olieafscheider', 'Ölabscheider'),
      ('Schroefcompressor', 'Schraubenverdichter'),
      ('Expansievat', 'Ausdehnungsgefäß'),
      ('Kijkglas', 'Schauglas'),
      ('Filterdroger', 'Filtertrockner'),
      ('Veiligheidsklep', 'Sicherheitsventil'),
      ('Platenwarmtewisselaar', 'Platten-Wärmeaustauscher'),
    ]) {
      final e = guideForMark(de, guide)!;
      expect(guideForMark('  ${nl.toUpperCase()} ', guide), same(e));
      expect(e.matches(nl.substring(0, nl.length - 1)), isTrue);
      for (final pl in [true, false]) {
        expect(translatePid(nl, pl), e.title(pl));
      }
    }
    expect(guideForMark('Zawor   kulowy', guide)?.image, 'symbol_11.png');
    expect(guideForMark('Platten-\nWärmeaustauscher', guide)?.image,
        'symbol_7.png');
    expect(guideForMark('Ball\nvalve', guide)?.image, 'symbol_11.png');
  });

  test(
      'no exact illustration for uncertain OCR, variants, ambiguous aliases or numbers',
      () {
    for (final s in [
      'P-101',
      'Kogelkraa',
      'Kogelkrann',
      '12 Kugelhahn',
      '27.04.38',
      'Valve',
      'DN 32 valve',
      'Kappenventil, Eck',
      'Angle-pattern cap valve',
      'Zawór kołpakowy przelotowy',
      'Kugelhahn V101'
    ]) {
      expect(guideForMark(s, guide), isNull, reason: s);
    }
    expect(
        guide.where((e) => e.matches('Angle-pattern cap valve')), hasLength(2));
    expect(
        guideForMark('Angle-pattern cap valve with spindle extension', guide)
            ?.image,
        'symbol_21.png');
    expect(
        guideForMark(
            'Kogelkraan', [...guide, guideForMark('Ball valve', guide)!]),
        isNull);
    expect(guideForMark('EVRB 032F3282', guide)?.source, 'danfoss');
    expect(guideForMark('P', guide)?.body(true), contains('pompę'));
  });

  test('project and instrument titles remain searchable in both languages', () {
    for (final entry in guide) {
      expect(entry.matches(entry.title(false)), isTrue, reason: entry.original);
      expect(entry.matches(entry.title(true)), isTrue, reason: entry.original);
    }
    final lookup = legendNameLookup(guide);
    expect(lookup('Kappenventil, Eck mit Spindelverlängerung'),
        contains('Angle-pattern cap valve With spindle extension'));
    expect(lookup('P-101'), isEmpty);
    for (final kind in [PidKind.plug, PidKind.shellPlate]) {
      expect(
          guideForPart(PidInfo(kind: kind, source: PidSource.reviewed), guide)
              ?.image,
          isNotNull);
      expect(guideForPart(PidInfo(kind: kind), guide), isNull);
    }
  });

  for (final pl in [true, false]) {
    testWidgets(
        'a restored note is searchable across languages, links to the symbol and keeps its printed label, pl=$pl',
        (t) async {
      final bytes = img.encodePng(img.Image(width: 300, height: 225));
      final notes = [
        PidNote('Kogelkraan', const Rect.fromLTWH(25, 65, 57, 15)),
        PidNote('Terugslagklep', const Rect.fromLTWH(150, 65, 60, 15)),
        PidNote('Kappenventil, Eck ohne Spindelverlängerung',
            const Rect.fromLTWH(25, 115, 55, 15)),
        PidNote('Kappenventil, Eck mit Spindelverlängerung',
            const Rect.fromLTWH(150, 115, 60, 15)),
      ].map((n) => PidNote.read(n.json())).toList();
      const parts = [
        PipeTrace(
            14,
            150,
            51,
            150,
            TraceInk.red,
            PidInfo(
                kind: PidKind.valve,
                source: PidSource.reviewed,
                valveType: ValveType.ball,
                tag: 'V-12',
                dn: '15'))
      ];
      PidNote? opened;
      await t.pumpWidget(AppLanguageScope(
          controller:
              AppLanguageController(pl ? AppLanguage.pl : AppLanguage.en),
          child: MaterialApp(
              home: Scaffold(
                  body: ListView(children: [
            PidPhotoReader(
              drawing: PidDrawing(300, 225, bytes, parts),
              parts: parts,
              notes: notes,
              onPart: (_) {},
              onUnknown: (_) {},
              onNote: (n) => opened = n,
            )
          ])))));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('pid-photo-search')));
      await t.pumpAndSettle();
      for (final query in [
        'Angle-pattern cap valve',
        'Angle-pattern cap valve with spindle extension',
        'Zawór kołpakowy kątowy z przedłużeniem trzpienia'
      ]) {
        await t.enterText(find.byType(TextField), query);
        await t.pumpAndSettle();
        expect(find.byType(ListTile),
            findsNWidgets(query.endsWith('valve') ? 2 : 1),
            reason: query);
        expect(find.widgetWithText(ListTile, notes.last.text), findsOneWidget);
      }
      for (final query in [
        'Kogelkraan DN15',
        'Kugelhahn',
        'Ball valve',
        'zawor kulowy'
      ]) {
        await t.enterText(find.byType(TextField), query);
        await t.pumpAndSettle();
        expect(find.widgetWithText(ListTile, 'V-12'), findsOneWidget,
            reason: query);
        expect(find.byType(ListTile),
            findsNWidgets(query.endsWith('DN15') ? 1 : 2),
            reason: query);
      }
      await t.tap(find.widgetWithText(ListTile, 'Kogelkraan'));
      await t.pumpAndSettle();
      final entry = guideForMark('Kugelhahn', guide)!;
      expect(find.text(entry.title(pl)), findsOneWidget);
      expect(find.text(entry.body(pl)), findsOneWidget);
      expect(find.image(const AssetImage('assets/pid/guide/symbol_11.png')),
          findsOneWidget);
      final details = find.text(pl ? 'Szczegóły' : 'Details');
      await t.ensureVisible(details);
      await t.pumpAndSettle();
      await t.tap(details);
      expect(opened, same(notes.first));
      final dictionary =
          find.text(pl ? 'Słownik oznaczeń' : 'Symbol dictionary');
      await t.ensureVisible(dictionary);
      await t.pumpAndSettle();
      await t.tap(dictionary);
      await t.pumpAndSettle();
      expect(find.text(entry.body(pl)), findsOneWidget);
      await t.enterText(find.byType(TextField), 'Terugslagklep');
      await t.pumpAndSettle();
      expect(find.text(guideForMark('Rückschlagventil', guide)!.body(pl)),
          findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text(entry.body(pl)), findsOneWidget);
    });
  }
}
