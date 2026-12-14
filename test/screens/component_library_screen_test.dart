// Ekran biblioteki komponentów: poprawianie, usuwanie z ochroną, filtr.
//
// Było: lista tylko do odczytu (kopiowanie), dialog dodawania kończył się
// „Nie udało się zapisać (możliwy duplikat)” przy poprawionej redukcji, a
// pomoc obiecywała edycję dotknięciem, usuwanie przesunięciem i filtr —
// żadnej z tych rzeczy nie było.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/library_component.dart';
import 'package:cut_list_app/screens/component_library_screen.dart';
import 'package:cut_list_app/widgets/help_button.dart';
import 'package:cut_list_app/services/account_service.dart';

import '../support/test_database.dart';

Widget _wrap(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.en),
      child: MaterialApp(home: child),
    );

LibraryComponent _reducer({double length = 0}) => LibraryComponent(
      id: 'red',
      materialGroup: 'SS',
      type: 'REDUCER',
      diameterMm: 114.3,
      wallThicknessMm: 3.05,
      axisMm: null,
      lengthMm: length,
      measurementMode: 'FACE',
      diameterOutMm: 60.3,
      createdAt: 1,
      updatedAt: 1,
    );

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 120 && !done(); i++) {
    await flushTestDatabase(tester);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

void main() {
  useTestDatabase();

  setUp(() async {
    final db = await AppDatabase.get();
    await db.delete('component_library');
    await db.delete('segments');
  });

  test('pomoc opisuje to, co jest: kosz zamiast przesunięcia', () {
    final pl = kHelpComponentLibrary.stepsPl.map((s) => s.text).join('\n');
    expect(pl, isNot(contains('Przesuń w lewo')));
    expect(pl, contains('kosza'));
    expect(pl, contains('wyszukiwania'));
  });

  test('filtr: typ i średnica z przecinkiem', () {
    final red = _reducer();
    expect(libraryEntryMatches(red, 'reducer 114,3'), isTrue);
    expect(libraryEntryMatches(red, 'redukcja nierdzewna 114,3'), isTrue);
    expect(libraryEntryMatches(red.copyWith(type: 'FLANGE'), 'kolnierz SS'),
        isTrue);
    expect(libraryEntryMatches(red.copyWith(type: 'VALVE'), 'zawor'), isTrue);
    expect(libraryEntryMatches(red, '114,7'), isFalse);
    expect(libraryEntryMatches(red, 'elb'), isFalse);
    expect(libraryEntryMatches(red, ''), isTrue);
  });

  testWidgets('formularz biblioteki należy do sesji, w której go otwarto',
      (tester) async {
    await tester.pumpWidget(_wrap(const ComponentLibraryScreen()));
    await _pumpUntil(
        tester, () => find.text('Library is empty').evaluate().isNotEmpty);
    await tester.tap(find.byTooltip('Add component'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('lib-diameter')), '60,3');
    await tester.runAsync(AccountService.instance.invalidateSession);
    await _pumpUntil(
        tester,
        () =>
            find.text('Close').evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty);
    expect(
        find.text('The account changed. Reopen the record.'), findsOneWidget);
    expect(find.byType(ComponentEditDialog), findsNothing);
    await tester.tap(find.text('Close'));
    await _pumpUntil(
        tester, () => find.text('Library is empty').evaluate().isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('usunięcie wpisu podczas edycji nie daje potwierdzenia zapisu',
      (tester) async {
    await tester
        .runAsync(() => ComponentLibraryDao().insert(_reducer(length: 102)));
    await tester.pumpWidget(_wrap(const ComponentLibraryScreen()));
    final row = find.byKey(const ValueKey('library-red'));
    await _pumpUntil(tester, () => row.evaluate().isNotEmpty);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.runAsync(() => ComponentLibraryDao().deleteIfUnused('red'));
    await tester.tap(find.text('Save'));
    final error = find.text('This entry no longer exists. Reopen the library.');
    await _pumpUntil(tester, () => error.evaluate().isNotEmpty);
    expect(error, findsOneWidget);
  });

  testWidgets(
      'wyszukiwanie zwraca nazwę i wymiary, pusty filtr można wyczyścić',
      (tester) async {
    await tester
        .runAsync(() => ComponentLibraryDao().insert(_reducer(length: 102)));
    await tester.pumpWidget(_wrap(const ComponentLibraryScreen()));
    final row = find.byKey(const ValueKey('library-red'));
    await _pumpUntil(tester, () => row.evaluate().isNotEmpty);
    final field = find.byKey(const ValueKey('library-search'));
    await tester.enterText(field, 'redukcja 114,3');
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: row, matching: find.textContaining('Reducer Ø114.3')),
        findsOneWidget);
    await tester.enterText(field, 'flange');
    await tester.pumpAndSettle();
    expect(find.text('No matching components'), findsOneWidget);
    await tester.tap(find.text('Clear filter'));
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
  });

  testWidgets('dotknięcie wpisu → poprawka H redukcji zapisuje się',
      (tester) async {
    await tester.runAsync(() => ComponentLibraryDao().insert(_reducer()));
    await tester.pumpWidget(_wrap(const ComponentLibraryScreen()));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('library-red')).evaluate().isNotEmpty);

    await tester.tap(find.byKey(const ValueKey('library-red')));
    await tester.pumpAndSettle();
    expect(find.text('Edit component'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('lib-length')), '102');
    await tester.tap(find.text('Save'));
    await _pumpUntil(
        tester, () => find.byType(ComponentEditDialog).evaluate().isEmpty);

    final back =
        await tester.runAsync(() => ComponentLibraryDao().getById('red'));
    expect(back!.lengthMm, 102);
  });

  testWidgets('dodanie tej samej redukcji: zamiast błędu — popraw istniejący',
      (tester) async {
    await tester.runAsync(() => ComponentLibraryDao().insert(_reducer()));
    await tester.pumpWidget(_wrap(const ComponentLibraryScreen()));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('library-red')).evaluate().isNotEmpty);

    await tester.tap(find.byTooltip('Add component'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Elbow 90°'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reducer').last);
    await tester.pumpAndSettle();
    // Wpisane odwrotnie (mały koniec pierwszy) — to ta sama kształtka.
    await tester.enterText(find.byKey(const ValueKey('lib-diameter')), '60,3');
    await tester.enterText(
        find.byKey(const ValueKey('lib-diameter-out')), '114,3');
    await tester.enterText(find.byKey(const ValueKey('lib-wall')), '3,05');
    await tester.enterText(find.byKey(const ValueKey('lib-length')), '102');
    await tester.tap(find.text('Save'));
    await _pumpUntil(
        tester,
        () =>
            find.byKey(const ValueKey('lib-overwrite')).evaluate().isNotEmpty);

    await tester.ensureVisible(find.byKey(const ValueKey('lib-overwrite')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('lib-overwrite')));
    await _pumpUntil(
        tester, () => find.byType(ComponentEditDialog).evaluate().isEmpty);

    final all = await tester.runAsync(() => ComponentLibraryDao().listAll());
    expect(all, hasLength(1), reason: 'nie powstał drugi wpis');
    expect(all!.single.id, 'red');
    expect(all.single.lengthMm, 102);
    expect(all.single.diameterMm, 114.3, reason: 'duży koniec pierwszy');
    expect(all.single.diameterOutMm, 60.3);
  });

  testWidgets('wpisu użytego w segmencie nie da się usunąć', (tester) async {
    await tester.runAsync(() async {
      await ComponentLibraryDao().insert(_reducer(length: 102));
      await insertTestProject('p-lib');
      final db = await AppDatabase.get();
      await db.insert('segments', {
        'id': 'seg-red',
        'project_id': 'p-lib',
        'seq_no': 4,
        'diameter_mm': 114.3,
        'wall_thickness_mm': 3.05,
        'start_kind': 'logical',
        'start_library_id': null,
        'start_value_mm': 0.0,
        'end_kind': 'nonAxial',
        'end_library_id': 'red',
        'end_value_mm': 102.0,
        'iso_ref': 'OPEN|FACE_FAR',
        'iso_expr': '1000',
        'iso_mm': 1000.0,
        'cut_mm': 898.0,
        'created_at': 1,
        'updated_at': 1,
      });
    });
    await tester.pumpWidget(_wrap(const ComponentLibraryScreen()));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('library-red')).evaluate().isNotEmpty);

    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await _pumpUntil(
        tester, () => find.text('The entry is in use').evaluate().isNotEmpty);
    expect(find.textContaining('S04'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-red')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('lib-length')), '103');
    await tester.tap(find.text('Save'));
    await _pumpUntil(
        tester, () => find.text('Saved to library').evaluate().isNotEmpty);
    expect(find.textContaining('S04'), findsOneWidget);
    final cut = await tester.runAsync(() async {
      final db = await AppDatabase.get();
      return (await db
              .query('segments', where: 'id = ?', whereArgs: ['seg-red']))
          .single['cut_mm'];
    });
    expect(cut, 898);
    await tester.runAsync(AccountService.instance.invalidateSession);
    await _pumpUntil(
        tester,
        () =>
            find.text('Saved to library').evaluate().isEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty);
    expect(find.textContaining('S04'), findsNothing);

    final still =
        await tester.runAsync(() => ComponentLibraryDao().getById('red'));
    expect(still, isNotNull);
  });

  test('filtr dokładnych wymiarów i materiału bez zaokrąglania', () {
    final red = _reducer(length: 102.45);
    for (final query in [
      'SS Ø114,3×3,05',
      '114.3x3.05',
      'SS Ø114,3 / Ø60,3 × 3,05',
      '114.3 mm × 3.05 mm',
      '60,3/114,3',
      'H=102,45 mm',
      'ścianka 3,050',
      'wall 3.05',
      'Ø60,3',
      'redukcja 114'
    ]) {
      expect(libraryEntryMatches(red, query), isTrue, reason: query);
    }
    for (final query in [
      'CS',
      'Ø3,05',
      'H=114,3',
      '114,3×60,3',
      '114,3/102,45',
      '114,3/114,3',
      '114,3×3',
      'wall 60,3',
      'H=102.5',
      '14,3'
    ]) {
      expect(libraryEntryMatches(red, query), isFalse, reason: query);
    }
    expect(libraryEntryMatches(red.copyWith(wallThicknessMm: 13.05), '3.05'),
        isFalse);
    expect(
        libraryEntryMatches(
            red.copyWith(type: 'ELB90', axisMm: 152.4), 'kolano 90° A=152,4'),
        isTrue);
  });

  Future<void> openLibrary(WidgetTester tester,
      {LibraryComponent? component}) async {
    await tester.runAsync(
        () => ComponentLibraryDao().insert(component ?? _reducer(length: 102)));
    await tester.pumpWidget(_wrap(const ComponentLibraryScreen()));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('library-red')).evaluate().isNotEmpty);
  }

  testWidgets('zmiana konta zamyka potwierdzenie usunięcia', (tester) async {
    await openLibrary(tester);
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete entry?'), findsOneWidget);
    await tester.runAsync(AccountService.instance.invalidateSession);
    await _pumpUntil(
        tester,
        () =>
            find.text('Delete entry?').evaluate().isEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty);
    expect(find.text('Delete entry?'), findsNothing);
    expect(await tester.runAsync(() => ComponentLibraryDao().getById('red')),
        isNotNull);
  });

  testWidgets('odmowa usunięcia przez bazę pozostawia wpis i wyjaśnienie',
      (tester) async {
    await openLibrary(tester);
    final db = (await tester.runAsync(AppDatabase.get))!;
    await tester.runAsync(() => db.execute(
        "CREATE TEMP TRIGGER fail_delete BEFORE DELETE ON component_library BEGIN SELECT RAISE(ABORT,'test'); END"));
    addTearDown(() => db.execute('DROP TRIGGER IF EXISTS fail_delete'));
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    final failure = find.text('Could not delete the entry. Try again.');
    await _pumpUntil(tester, () => failure.evaluate().isNotEmpty);
    expect(failure, findsOneWidget);
    expect(await tester.runAsync(() => ComponentLibraryDao().getById('red')),
        isNotNull);
  });

  testWidgets('ścianka nie może zamykać mniejszego końca redukcji',
      (tester) async {
    await openLibrary(tester);
    await tester.tap(find.byKey(const ValueKey('library-red')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('lib-wall')), '30,15');
    await tester.tap(find.text('Save'));
    await flushTestDatabase(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('smaller diameter'), findsOneWidget);
    expect(
        (await tester.runAsync(() => ComponentLibraryDao().getById('red')))!
            .wallThicknessMm,
        3.05);
    await tester.enterText(find.byKey(const ValueKey('lib-wall')), '3,05');
    await tester.enterText(find.byKey(const ValueKey('lib-length')), '0');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('length H'), findsOneWidget);
  });

  testWidgets('edycja długości nie zmienia odniesienia zaworu', (tester) async {
    await openLibrary(tester,
        component: _reducer(length: 102)
            .copyWith(type: 'VALVE', measurementMode: 'END'));
    await tester.tap(find.byKey(const ValueKey('library-red')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('lib-length')), '125,4');
    await tester.tap(find.text('Save'));
    await _pumpUntil(
        tester, () => find.byType(ComponentEditDialog).evaluate().isEmpty);
    final saved =
        (await tester.runAsync(() => ComponentLibraryDao().getById('red')))!;
    expect(saved.lengthMm, 125.4);
    expect(saved.measurementMode, 'END');
  });

  testWidgets('edycja przy filtrze pokazuje poprawiony wpis i pozwala skasować',
      (tester) async {
    await openLibrary(tester);
    final field = find.byKey(const ValueKey('library-search'));
    final row = find.byKey(const ValueKey('library-red'));
    await tester.enterText(field, 'H=102');
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('lib-length')), '104,55');
    await tester.tap(find.text('Save'));
    await _pumpUntil(
        tester,
        () =>
            find.textContaining('104.55').evaluate().isNotEmpty &&
            find.byType(ComponentEditDialog).evaluate().isEmpty);
    expect(row, findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.enterText(field, '114.3x3.05');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.textContaining('104.55').last, findsOneWidget);
    await tester.tap(find.text('Delete').last);
    await _pumpUntil(
        tester, () => find.text('Library is empty').evaluate().isNotEmpty);
    expect(find.text('Library is empty'), findsOneWidget);
    expect(
        await tester.runAsync(() => ComponentLibraryDao().listAll()), isEmpty);
  });
}
