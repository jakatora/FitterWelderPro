// Rejestr przyrządów na ekranie: dodanie, status, „skalibrowane dziś”.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/instrument_dao.dart';
import 'package:cut_list_app/domain/instruments/instrument.dart';
import 'package:cut_list_app/features/instruments/instrument_edit_page.dart';
import 'package:cut_list_app/features/instruments/instrument_register_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';

import '../../support/test_database.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  useTestDatabase();

  for (final lang in AppLanguage.values) {
    testWidgets(
        'naprawa daty ze świadectwa i podgląd tylko dla poprawnego interwału $lang',
        (tester) async {
      tester.view.physicalSize = const Size(720, 2300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Instrument? saved;
      await tester.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(lang),
          child: MaterialApp(
              home: InstrumentEditPage(
            clock: () => DateTime(2026, 12, 15),
            instrument: const Instrument(
                id: 'm',
                lastCalibration: '2026-10-31',
                dueOverride: '2026-02-31',
                createdAt: 0,
                updatedAt: 0),
            onSave: (i) async {
              saved = i;
              return i;
            },
          ))));
      await tester.pumpAndSettle();
      Finder field(String id) => find.byKey(ValueKey('instrument-$id'));
      expect(field('issue'), findsOneWidget);
      expect(field('preview'), findsNothing);
      await tester.tap(field('save'));
      await tester.pumpAndSettle();
      expect(saved, isNull);
      await tester.tap(field('reset-due'));
      await tester.pumpAndSettle();
      expect(find.textContaining('2027-10-31'), findsOneWidget);
      for (final text in ['', '0', '241', '999999999']) {
        await tester.enterText(field('interval'), text);
        await tester.pump();
        expect(field('preview'), findsNothing);
        expect(field('issue'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.enterText(field('interval'), '4');
      await tester.pump();
      expect(find.textContaining('2027-02-28'), findsOneWidget);
      await tester.tap(field('save'));
      await tester.pumpAndSettle();
      expect(saved!.dueOverride, isEmpty);
      expect(saved!.dueDate, DateTime(2027, 2, 28));
    });
  }
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('przyrząd po terminie na górze; „skalibrowane dziś” go zieleni',
      (tester) async {
    await tester.runAsync(() async {
      final db = await AppDatabase.get();
      await db.delete('instruments');
      final dao = InstrumentDao();
      await dao.save(const Instrument(
          id: 'ok',
          kind: InstrumentKind.thermometer,
          name: 'Termometr stykowy',
          lastCalibration: '2026-09-01',
          createdAt: 0,
          updatedAt: 0));
      await dao.save(const Instrument(
          id: 'late',
          kind: InstrumentKind.pressureGauge,
          name: 'Manometr 0–40 bar',
          lastCalibration: '2025-01-10',
          createdAt: 0,
          updatedAt: 0));
    });
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
          home: InstrumentRegisterPage(clock: () => DateTime(2026, 10, 17))),
    ));
    await _settle(tester);
    await tester.pumpAndSettle();

    expect(find.text('1 po terminie'), findsOneWidget);
    final lateY =
        tester.getTopLeft(find.byKey(const ValueKey('instrument-late'))).dy;
    final okY =
        tester.getTopLeft(find.byKey(const ValueKey('instrument-ok'))).dy;
    expect(lateY, lessThan(okY));
    expect(find.textContaining('po terminie 280 dni'), findsOneWidget);

    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('instrument-late')),
        matching: find.byTooltip('Więcej')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skalibrowane dziś'));
    await tester.pumpAndSettle();
    await _settle(tester);
    await tester.pumpAndSettle();

    final rows = (await tester.runAsync(() => InstrumentDao().listAll()))!;
    final late = rows.firstWhere((r) => r.id == 'late');
    expect(late.lastCalibration, '2026-10-17');
    expect(find.text('0 po terminie'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'numer z tabliczki, świadectwo i miejsce współpracują z pilnymi terminami',
      (tester) async {
    await tester.runAsync(() async {
      final db = await AppDatabase.get();
      await db.delete('instruments');
      final dao = InstrumentDao();
      for (final (id, number, due) in [
        ('one', 'M-00/42', '2026-10-10'),
        ('two', 'M-00/43', '2027-10-10')
      ]) {
        await dao.save(Instrument(
            id: id,
            name: 'Manometr',
            serialNo: number,
            location: 'Hala Łódź',
            certificateNo: 'LAB/${id.toUpperCase()}/26',
            dueOverride: due,
            createdAt: 0,
            updatedAt: 0));
      }
    });
    tester.view.physicalSize = const Size(450, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home:
                InstrumentRegisterPage(clock: () => DateTime(2026, 10, 17)))));
    await _settle(tester);
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('instrument-search'));
    final first = find.byKey(const ValueKey('instrument-one'));
    final second = find.byKey(const ValueKey('instrument-two'));
    for (final q in ['lodz m0042', 'labone26']) {
      await tester.enterText(search, q);
      await tester.pumpAndSettle();
      expect(first, findsOneWidget);
      expect(second, findsNothing);
    }
    await tester.tap(find.byTooltip('Eksport'));
    await tester.pumpAndSettle();
    expect(find.text('Widoczne (1) · CSV'), findsOneWidget);
    expect(find.text('Cały rejestr · PDF'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.enterText(search, 'm0043');
    await tester.pumpAndSettle();
    expect(second, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('instrument-only-due')));
    await tester.pumpAndSettle();
    expect(find.text('Brak pasujących przyrządów'), findsOneWidget);
    await tester.tap(find.text('Pokaż wszystkie przyrządy'));
    await tester.pumpAndSettle();
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
  });

  testWidgets('formularz: nowy przyrząd z rodzajem i datą zwraca rekord',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Instrument? saved;
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  saved = await Navigator.of(context).push<Instrument>(
                      MaterialPageRoute(
                          builder: (_) => const InstrumentEditPage()));
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instrument-kind-TORQUE')));
    await tester.pump();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Nazwa / model'), 'Klucz 40–200 Nm');
    await tester.tap(find.byKey(const ValueKey('instrument-save')));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(saved!.kind, InstrumentKind.torqueWrench);
    expect(saved!.name, 'Klucz 40–200 Nm');
    expect(saved!.intervalMonths, 12);
  });
}
