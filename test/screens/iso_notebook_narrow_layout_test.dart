import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cut_list_app/services/account_service.dart';
// Zeszyt ISO na prawdziwych szerokościach telefonów: 360×640 przy skali
// tekstu 1,3 i 412×860. Pasek podsumowania i pasek akcji nie mogą się
// przepełniać, przycisk Wstecz musi być trafialny, a każda akcja paska
// dostępna (na wąskim ekranie przez „Więcej”).

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import '../support/workshop_fonts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_notebook_screen.dart';

import '../support/iso_sketch_fixture.dart';

const _openButton = 'Otwórz zeszyt';

Widget _launcher(double textScale, {AppLanguage language = AppLanguage.pl}) => AppLanguageScope(
      controller: AppLanguageController(language),
      child: MaterialApp(
        theme: buildAppTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                      builder: (_) => const IsoNotebookScreen()),
                ),
                child: const Text(_openButton),
              ),
            ),
          ),
        ),
      ),
    );

/// Every app-bar action of the notebook, by its tooltip / menu label.
const _actions = [
  'Szkice',
  'Pomoc',
  'Prefiksy notatek',
  'Wprowadź wymiary',
  'Kopiuj zestawienie',
  'Cofnij',
  'Wyłącz blokadę osi (slope)',
  'Pełny ekran',
  'Eksportuj PDF',
  'Pokaż instrukcję',
  'Wyczyść',
  'Widok',
];

/// A long name, a dimensioned run with a five-digit CUT total, and a
/// voice-drawn tail — the busiest summary bar a fitter will see.
Future<IsoNotebookController> _openBusySketch(WidgetTester tester) async {
  // The fixture's pipe ends on an elbow 45° — a drawing command may not
  // start on an elbow, so that one is left out here.
  final sketch = representativeIsoSketch();
  sketch['items'] = [
    for (final i in sketch['items'] as List)
      if ((i as Map)['tool'] != 'elbow45') i,
  ];
  await IsoDrawingDao().upsert(IsoDrawingRecord(
    id: 'busy',
    name: '6"-CWS-1234 — linia zażółcona',
    json: jsonEncode(sketch),
    createdAt: 1000,
    updatedAt: 1000,
  ));
  await tester.tap(find.text(_openButton));
  await tester.pumpAndSettle();
  final c = IsoNotebookController.active!;
  await c.ready;
  final r = await c.draw(const [
    IsoPipe(lengthMm: 12000),
    IsoTurn(toDir: IsoDir.forward),
    IsoPipe(lengthMm: 12000),
    IsoTurn(toDir: IsoDir.right),
    IsoPipe(lengthMm: 12000),
  ], stepDelay: Duration.zero);
  expect(r.problem, isNull);
  await tester.pump(const Duration(milliseconds: 600));
  return c;
}

void main() {
  setUpAll(() async {
    // Resolve the guest identity outside the widget fake-async clock.
    FlutterSecureStorage.setMockInitialValues({});
    await AccountService.instance.load();
    await loadWorkshopFonts();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    await AppDatabase.configureForTesting(inMemoryDatabasePath);
  });
  tearDownAll(AppDatabase.clearTestingConfiguration);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'iso_notebook_hint_hidden': true});
    final db = await AppDatabase.get();
    await db.delete(IsoDrawingDao.table);
  });

  testWidgets('po zamknięciu klawiatury wyszukiwarki ISO dopasowuje szkic tylko raz', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 640);
    addTearDown(t.view.reset);
    await IsoDrawingDao().upsert(IsoDrawingRecord(
      id: 'launch', name: 'R3', json: jsonEncode(representativeIsoSketch()),
      createdAt: 1000, updatedAt: 1000,
    ));
    t.view.viewInsets = const FakeViewPadding(bottom: 230);
    await t.pumpWidget(_launcher(1.5));
    await t.tap(find.text(_openButton));
    await t.pumpAndSettle();
    final c = IsoNotebookController.active!;
    await c.ready;
    final small = c.debugVisibleWorld!;
    t.view.viewInsets = const FakeViewPadding(bottom: 90);
    await t.pump();
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    final framed = c.debugVisibleWorld!;
    expect(framed.width, lessThan(small.width * .85));
    await t.tap(find.byTooltip('Więcej'));
    await t.pumpAndSettle();
    await t.tap(find.text('Widok'));
    await t.pumpAndSettle();
    await t.tap(find.text('Pomniejsz'));
    await t.pumpAndSettle();
    final manual = c.debugVisibleWorld!;
    expect(manual.width, greaterThan(framed.width));
    t.view.viewInsets = const FakeViewPadding(bottom: 230);
    await t.pumpAndSettle();
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(c.debugVisibleWorld, manual);
  });

  testWidgets('ISO dopasowuje się, gdy zewnętrzny pasek zmniejsza płótno bez zmiany insetów', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 760);
    addTearDown(t.view.reset);
    final items = representativeIsoSketch()['items'] as List;
    final start = [64.0, isoRow4];
    final end = [128.0, 2 * isoRow4];
    await IsoDrawingDao().upsert(IsoDrawingRecord(
      id: 'tab-height', name: 'R1',
      json: jsonEncode({'format': 1, 'name': 'R1', 'items': [
        {...items.first as Map, 'a': start, 'b': end,
          'calc': {'iso': '1500', 'ref': 'faceToFace', 'deducts': []}},
      ]}),
      createdAt: 1000, updatedAt: 1000,
    ));
    await t.pumpWidget(_launcher(1.5));
    await t.tap(find.text(_openButton));
    await t.pumpAndSettle();
    final c = IsoNotebookController.active!;
    await c.ready;
    t.view.physicalSize = const Size(360, 532);
    await t.pumpAndSettle();
    final world = c.debugVisibleWorld!;
    expect(world.top, lessThan(start.last));
    expect(world.bottom, greaterThan(end.last));
    expect(world.center.dy, closeTo((start.last + end.last) / 2, 0.1));
  });

  testWidgets('Trzeci odcinek pozostawia miejsce na CUT i ISO przy dolnej krawędzi', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 640);
    addTearDown(t.view.reset);
    final items = representativeIsoSketch()['items'] as List;
    final start = [64.0, 3 * isoRow4];
    final joint = [192.0, 3 * isoRow4];
    final tip = [256.0, 2 * isoRow4];
    final route = [
      for (final (a, b, iso) in [(start, joint, '1500'), (joint, tip, '800')])
        {
          ...items[0] as Map,
          'a': a, 'b': b,
          'calc': {'iso': iso, 'ref': 'centreToCentre', 'deducts': []},
        },
      {
        ...items[3] as Map,
        'pos': joint, 'label': '', 'dir': 3, 'dir2': 1,
        'cteMm': 100, 'dn': null,
      },
    ];
    await IsoDrawingDao().upsert(IsoDrawingRecord(
      id: 'framing', name: 'R3',
      json: jsonEncode({'format': 1, 'name': 'R3', 'items': route}),
      createdAt: 1000, updatedAt: 1000,
    ));
    await t.pumpWidget(_launcher(1.5));
    await t.tap(find.text(_openButton));
    await t.pumpAndSettle();
    final controller = IsoNotebookController.active!;
    await controller.ready;
    final report = await controller.draw(
      const [IsoPipe(dir: IsoDir.up)], stepDelay: Duration.zero,
    );
    expect(report.problem, isNull);
    await t.pumpAndSettle();
    expect(controller.summary!.pipeCount, 3);
    // 16 units to the dimension line + 2 lines of text and breathing room.
    expect(controller.debugVisibleWorld!.bottom - start.last, greaterThanOrEqualTo(48));
    expect(t.takeException(), isNull);
  });

  testWidgets('Pomiar ISO z klawiaturą pokazuje brak odniesienia i niewyliczony CUT', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 640);
    addTearDown(t.view.reset);
    await t.pumpWidget(_launcher(1.5));
    await t.tap(find.text(_openButton));
    await t.pumpAndSettle();
    final shortcut = find.byKey(const ValueKey('iso-keyboard-summary'));
    final reference = find.byKey(const ValueKey('iso-measure-CTC'));
    final ok = find.widgetWithText(ElevatedButton, 'OK');
    Future<void> start(String dir, String value) async {
      await t.tap(find.text('Dodaj odcinek'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey('iso-direction-$dir')));
      await t.pumpAndSettle();
      t.view.viewInsets = const FakeViewPadding(bottom: 270);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, value);
      await t.pumpAndSettle();
      expect(shortcut.hitTestable(), findsOneWidget);
      expect(ok.hitTestable(), findsOneWidget);
      expect(t.getBottomLeft(ok).dy, lessThanOrEqualTo(370));
    }
    await start('right', '1500');
    expect(t.widget<ElevatedButton>(ok).onPressed, isNull);
    expect(find.text('Wybierz punkty'), findsOneWidget);
    await t.tap(shortcut);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(reference.hitTestable(), findsOneWidget);
    await t.tap(reference);
    await t.pumpAndSettle();
    await t.tap(ok);
    await t.pumpAndSettle();
    await start('up', '800');
    expect(find.text('Brak CUT'), findsOneWidget);
    await t.tap(shortcut);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(find.textContaining('uzupełnij jej specyfikację').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('monter dodaje dwa odcinki z kolanem i sprawdza listę cięć', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_launcher(1));
    await tester.tap(find.text(_openButton));
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey('iso-first-pipe'));
    await tester.tap(first);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(IsoNotebookController.active!.summary!.pipeCount, 0);
    Future<void> add(Finder trigger, String dir, String dim) async {
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('iso-direction-$dir')));
      await tester.pumpAndSettle();
      final reference = find.byKey(const ValueKey('iso-measure-CTC'));
      if (reference.evaluate().isNotEmpty) {
        await tester.ensureVisible(reference);
        await tester.tap(reference);
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byType(TextField).first, dim);
      await tester.tap(find.widgetWithText(ElevatedButton, 'OK'));
      await tester.pumpAndSettle();
    }
    await add(first, 'right', '1200');
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.text('R1 · Do cięcia 1200 mm'), findsOneWidget);
    await tester.tap(find.text('Zamknij'));
    await tester.pumpAndSettle();
    await add(find.text('Dodaj odcinek'), 'up', '800');
    expect(IsoNotebookController.active!.summary!.pipeCount, 2);
    expect(find.text('Suma CUT: do uzupełnienia'), findsOneWidget);
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.text('Do uzupełnienia przed cięciem'), findsOneWidget);
    expect(find.textContaining('R1, R2 ·'), findsOneWidget);
    await tester.tap(find.text('Uzupełnij wymiary'));
    await tester.pumpAndSettle();
    final takeout = find.byWidgetPredicate((w) =>
        w is TextField && w.controller!.text.isEmpty);
    await tester.ensureVisible(takeout);
    await tester.enterText(takeout, '76');
    await tester.tap(find.text('Oblicz cut list'));
    await tester.pumpAndSettle();
    expect(find.text('R1 · Do cięcia 1124 mm'), findsOneWidget);
    expect(find.text('R2 · Do cięcia 724 mm'), findsOneWidget);
    expect(find.text('Do uzupełnienia przed cięciem'), findsNothing);
    expect(find.text('Wymiar ISO 1200 mm'), findsOneWidget);
    await tester.tap(find.text('Utwórz projekt CUT'));
    await tester.pumpAndSettle();
    expect(find.text('Utwórz projekt CUT ze szkicu'), findsOneWidget);
    await tester.tap(find.text('Anuluj'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    final id = IsoNotebookController.active!.sketchId!;
    final saved = await IsoDrawingDao().getById(id);
    final items = jsonDecode(saved!.json)['items'] as List;
    final elbow = items.singleWhere((i) => i['tool'] == 'elbow90');
    expect(elbow['cteMm'], 76);
    expect(elbow['dn'], isNull, reason: 'Wpisanie odsadzenia nie ustala średnicy');
    expect(tester.takeException(), isNull);
  });

  testWidgets('pomiar można odłożyć, a czoło–czoło zapisać bez zmiany odniesienia',
      (tester) async {
    await tester.pumpWidget(_launcher(1));
    await tester.tap(find.text(_openButton));
    await tester.pumpAndSettle();
    Future<void> start() async {
      await tester.tap(find.text('Dodaj odcinek'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('iso-direction-right')));
      await tester.pumpAndSettle();
    }
    await start();
    await tester.tap(find.text('Wymiar później'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lista cięć'));
    await tester.pumpAndSettle();
    expect(find.textContaining('R1 · brak wymiaru'), findsOneWidget);
    expect(find.text('Utwórz projekt CUT'), findsNothing);
    await tester.tap(find.text('Zamknij'));
    await tester.pumpAndSettle();
    final undo = find.byTooltip('Cofnij');
    if (undo.evaluate().isEmpty) {
      await tester.tap(find.byTooltip('Więcej'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cofnij'));
    } else {
      await tester.tap(undo);
    }
    await tester.pumpAndSettle();
    expect(IsoNotebookController.active!.summary!.pipeCount, 0);
    await start();
    await tester.enterText(find.byType(TextField).first, '825');
    await tester.pumpAndSettle();
    final ok = find.widgetWithText(ElevatedButton, 'OK');
    expect(tester.widget<ElevatedButton>(ok).onPressed, isNull);
    expect(find.text('Wybierz poniżej oś–oś lub czoło–czoło.'), findsOneWidget);
    // Only the input ISO is known at this point.
    expect(find.text('825.0 mm'), findsOneWidget);
    final faces = find.byKey(const ValueKey('iso-measure-FTF'));
    await tester.ensureVisible(faces);
    await tester.tap(faces);
    await tester.pumpAndSettle();
    for (final invalid in ['825+', '0', '2-7']) {
      await tester.enterText(find.byType(TextField).first, invalid);
      await tester.pumpAndSettle();
      expect(tester.widget<ElevatedButton>(ok).onPressed, isNull);
      expect(find.text('Wpisz długość większą od zera lub dokończ działanie.'), findsOneWidget);
    }
    await tester.enterText(find.byType(TextField).first, '800+25');
    await tester.pumpAndSettle();
    await tester.tap(ok);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    final saved = await IsoDrawingDao().getById(IsoNotebookController.active!.sketchId!);
    final items = jsonDecode(saved!.json)['items'] as List;
    expect(items.single['calc']['ref'], 'faceToFace');
  });

  for (final language in AppLanguage.values) {
    for (final (width, scale) in [(390.0, 1.0), (320.0, 1.5)]) {
      testWidgets('pełny edytowalny tytuł: $language, $width dp, skala $scale',
          (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_launcher(scale, language: language));
        await tester.tap(find.text(_openButton));
        await tester.pumpAndSettle();
        final title = find.text(language == AppLanguage.pl ? 'Zeszyt ISO' : 'ISO Notebook');
        final text = tester.renderObject<RenderParagraph>(title);
        expect(text.didExceedMaxLines, isFalse);
        final glyphs = text.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.text.toPlainText().length),
        );
        final toolbar = tester.getRect(find.byType(AppBar));
        for (final box in glyphs) {
          final bottom = text.localToGlobal(box.toRect().bottomCenter).dy;
          expect(bottom, lessThanOrEqualTo(toolbar.bottom),
              reason: 'text bounds ${tester.getRect(title)}, toolbar $toolbar');
        }
        await tester.tap(title);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final (size, scale) in const [
    (Size(360, 640), 1.3),
    (Size(360, 640), 1.0),
    (Size(412, 860), 1.0),
    (Size(412, 860), 1.3),
  ]) {
    final label = '${size.width.toInt()}×${size.height.toInt()}, '
        'tekst $scale';

    testWidgets(
        '$label: bez przepełnienia, Wstecz trafialny, każda akcja dostępna',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final fatal = WidgetController.hitTestWarningShouldBeFatal;
      WidgetController.hitTestWarningShouldBeFatal = true;
      addTearDown(() => WidgetController.hitTestWarningShouldBeFatal = fatal);

      await tester.pumpWidget(_launcher(scale));
      await tester.pumpAndSettle();
      await _openBusySketch(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.textContaining('Suma CUT:'), findsOneWidget);
      expect(find.textContaining('Odcinki:'), findsOneWidget);

      // Every tool's hint (the longest strings in the bar) still fits.
      for (final tool in ['Kolano 90°', 'Trójnik', 'Tekst', 'Podział']) {
        final t = find.text(tool);
        if (t.evaluate().isEmpty) continue;
        await tester.ensureVisible(t.first);
        await tester.tap(t.first);
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'hint of $tool');
      }

      // Each action: a visible button with that tooltip, or an entry in
      // the overflow menu.
      final screen = Offset.zero & size;
      final more = find.byTooltip('Więcej');
      final inMenu = <String>[];
      for (final a in _actions) {
        final f = find.byTooltip(a);
        if (f.evaluate().isNotEmpty) {
          final r = tester.getRect(f.first);
          expect(screen.contains(r.center), isTrue, reason: '$a on screen');
          final back = tester.getRect(find.byType(BackButton));
          expect(r.overlaps(back), isFalse, reason: '$a covers Back');
        } else {
          inMenu.add(a);
        }
      }
      if (inMenu.isNotEmpty) {
        expect(more, findsOneWidget, reason: 'overflow: $inMenu');
        await tester.tap(more);
        await tester.pumpAndSettle();
        for (final a in inMenu) {
          expect(find.text(a), findsWidgets, reason: '$a in „Więcej”');
        }
        await tester.tapAt(const Offset(4, 300)); // close the menu
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text(_openButton), findsOneWidget,
          reason: 'Back has to reach the button, not an action over it');
    });
  }

  testWidgets(
      '412×860: akcje z „Więcej” działają jak przyciski '
      '(Widok → Pomniejsz, Szkice → menu, Wyczyść)', (tester) async {
    tester.view.physicalSize = const Size(412, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_launcher(1.0));
    await tester.pumpAndSettle();
    final c = await _openBusySketch(tester);

    // „Widok” moved into „Więcej” opens the very same view menu.
    final before = c.debugVisibleWorld!;
    await tester.tap(find.byTooltip('Więcej'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Widok'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pomniejsz'));
    await tester.pumpAndSettle();
    expect(c.debugVisibleWorld!.width, greaterThan(before.width));

    // A sub-menu the bar still shows works from its own button.
    final sketches = find.byTooltip('Szkice');
    if (sketches.evaluate().isNotEmpty) {
      await tester.tap(sketches);
      await tester.pumpAndSettle();
      expect(find.text('Zapisane szkice…'), findsOneWidget);
      await tester.tapAt(const Offset(4, 400));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byTooltip('Więcej'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wyczyść'));
    await tester.pumpAndSettle();
    expect(find.text('Wyczyścić rysunek?'), findsOneWidget,
        reason: 'the same confirmation as the app-bar button');
    await tester.tap(find.text('Anuluj'));
    await tester.pumpAndSettle();
    expect(c.hasContent, isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text(_openButton), findsOneWidget);
  });
}
