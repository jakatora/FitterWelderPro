// Ekran skanera izometryku (przegląd G3, P1): po odczycie AI ekran NIE
// pokazuje wymiaru ISO jako „CUT” ani „Suma CUT” — długości cięcia liczy
// wyłącznie przegląd skanu (jeden silnik). Odczyt jest zapisany w telefonie
// (iso_scans, v24) i otwiera się ponownie bez płatnego skanu.

import 'dart:convert';
import 'dart:async';
import 'package:cut_list_app/config/feature_flags.dart';
import 'dart:io';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:cut_list_app/services/scan_consent.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_scanner_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';

import '../support/test_database.dart';

/// Kolano–kolano 1200 (przypadek 01 złotego zestawu, bez spoin).
Map<String, dynamic> _envelope() => <String, dynamic>{
      'result': <String, dynamic>{
        'drawingStandard': 'ISO',
        'sizeNotation': 'DN',
        'titleBlock': <String, dynamic>{
          'lineNumber': 'DN100-P-1001-A1A',
          'pipeClass': 'CL150',
          'material': 'A312 TP316L',
          'schedule': 'Sch 40',
        },
        'segments': [
          {
            'id': 's1',
            'fromId': null,
            'toId': 'E1',
            'dimensionMm': 1500,
            'rawDimension': '1500',
            'confidence': 'high'
          },
          {
            'id': 's2',
            'fromId': 'E1',
            'toId': 'E2',
            'dimensionMm': 1200,
            'rawDimension': '1200',
            'confidence': 'high'
          },
          {
            'id': 's3',
            'fromId': 'E2',
            'toId': null,
            'dimensionMm': 700,
            'rawDimension': '700',
            'confidence': 'high'
          },
        ],
        'components': [
          {
            'id': 'E1',
            'type': 'elbow90',
            'label': '90° LR',
            'confidence': 'high'
          },
          {
            'id': 'E2',
            'type': 'elbow90',
            'label': '90° LR',
            'confidence': 'high'
          },
        ],
      },
      'tookMs': 30000,
      'model': 'claude-sonnet-5',
    };

class _DelayedScanPrefs extends InMemorySharedPreferencesStore {
  _DelayedScanPrefs() : super.empty();
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<Map<String, Object>> getAll() async {
    if (!entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return super.getAll();
  }
}

void main() {
  test('komunikat skanera odmienia osobno odcinki i elementy', () {
    for (final (segments, parts, expected) in const [
      (1, 2, '1 odcinek i 2 elementy'),
      (0, 1, '0 odcinków i 1 element'),
      (2, 4, '2 odcinki i 4 elementy'),
      (12, 14, '12 odcinków i 14 elementów'),
      (21, 22, '21 odcinków i 22 elementy'),
      (24, 25, '24 odcinki i 25 elementów'),
      (101, 112, '101 odcinków i 112 elementów'),
    ]) {
      expect(scanRecognitionMessage(AppLanguage.pl, segments, parts),
          'AI rozpoznała $expected.');
    }
    expect(scanRecognitionMessage(AppLanguage.pl, 1, 1, tookMs: 7700),
        'AI rozpoznała 1 odcinek i 1 element (7,7 s).');
    expect(scanRecognitionMessage(AppLanguage.en, 1, 2, tookMs: 7700),
        'AI found 1 segment and 2 components (7.7 s).');
    expect(scanRecognitionMessage(AppLanguage.en, 0, 1),
        'AI found 0 segments and 1 component.');
  });
  useTestDatabase();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final db = await AppDatabase.get();
    await db.delete(IsoScanDao.table);
  });

  Widget app(Widget home) => AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: home),
      );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await flushTestDatabase(tester);
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  for (final lang in AppLanguage.values) {
    for (final size in [
      const Size(432, 960),
      const Size(360, 640),
      const Size(640, 360)
    ]) {
      for (final keyboard in [0.0, if (size.height > size.width) 280.0]) {
        testWidgets(
            'empty photo picker stays reachable: $lang/$size/keyboard=$keyboard',
            (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          addTearDown(tester.view.reset);
          await tester.pumpWidget(AppLanguageScope(
            controller: AppLanguageController(lang),
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.5)),
                child: child!,
              ),
              home: const IsoScannerScreen(),
            ),
          ));
          await settle(tester);
          final visibleBottom = size.height - keyboard;
          final name = find.byType(TextField).first;
          await tester.ensureVisible(name);
          await tester.pump();
          expect(
              tester.getRect(name).top, greaterThanOrEqualTo(kToolbarHeight));
          expect(tester.getRect(name).bottom, lessThanOrEqualTo(visibleBottom));
          final pick = find.text(
              lang == AppLanguage.en ? 'Choose photo' : 'Wybierz zdjęcie');
          await tester.ensureVisible(pick);
          await tester.pump();
          expect(
              tester.getRect(pick).top, greaterThanOrEqualTo(kToolbarHeight));
          expect(tester.getRect(pick).bottom, lessThanOrEqualTo(visibleBottom));
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final exhausted in [false, true]) {
    testWidgets('dwuklik nie dubluje skanu i zwalnia blokadę: limit=$exhausted',
        (tester) async {
      tester.view.physicalSize = const Size(1100, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ScanConsent.resetForTest();
      late Directory dir;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('fwp-double-scan-');
        final photo = File('${dir.path}/drawing.png');
        await File('test/fixtures/pid_monochrome.png').copy(photo.path);
        await IsoScanDao().insert(IsoScanRecord(
            id: 'double',
            name: 'Dwuklik',
            imagePath: photo.path,
            envelopeJson: jsonEncode(_envelope()),
            createdAt: 1));
      });
      addTearDown(() async {
        await File('${dir.path}/drawing.png').delete();
        await dir.delete();
      });
      await tester.pumpWidget(app(const IsoScannerScreen()));
      await settle(tester);
      await tester.ensureVisible(find.text('Dwuklik'));
      await tester.tap(find.text('Dwuklik'));
      await settle(tester);
      // Opening the archive now waits for the real file and its decoder.
      bool ready() =>
          tester
              .widget<IconButton>(find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == 'Analizuj AI'))
              .onPressed !=
          null;
      for (var n = 0; n < 100 && !ready(); n++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(ready(), isTrue);
      SharedPreferences.setMockInitialValues({});
      final disk = _DelayedScanPrefs();
      if (exhausted) {
        final now = DateTime.now();
        final day =
            '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
        await disk.setValue('String', 'flutter.iso_scan_day_v1', day);
        await disk.setValue(
            'Int', 'flutter.iso_scan_count_v1', kAiScanDailyLimitPerDevice);
      }
      SharedPreferencesStorePlatform.instance = disk;
      final scan = find.byTooltip('Analizuj AI');
      await tester.tap(scan);
      await tester.tap(scan);
      for (var n = 0; n < 100 && !disk.entered.isCompleted; n++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      disk.release.complete();
      expect(disk.entered.isCompleted, isTrue);
      await settle(tester);
      expect(
          find.byType(AlertDialog), exhausted ? findsNothing : findsOneWidget);
      if (!exhausted) {
        await tester.tap(find.text('Anuluj').last);
        await settle(tester);
      }
      expect(
          tester
              .widget<IconButton>(find.byWidgetPredicate((widget) =>
                  widget is IconButton && widget.tooltip == 'Analizuj AI'))
              .onPressed,
          isNotNull);
    });
  }

  testWidgets(
      'po odczycie: wymiary jako ISO, nigdzie „CUT 1200” ani „Suma CUT”; '
      'przegląd liczy 1200 − 2×152 = 896', (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final scan = AiScanResult.fromEnvelope(_envelope());
    await tester.pumpWidget(app(IsoScannerScreen(initialScan: scan)));
    await settle(tester);

    expect(find.text('1200'), findsOneWidget, reason: 'wymiar odczytany');
    expect(find.textContaining('NIE są długości cięcia'), findsOneWidget);
    expect(find.textContaining('CUT 1200'), findsNothing);
    expect(find.textContaining('Suma CUT'), findsNothing);
    expect(find.textContaining('1200.0 mm'), findsNothing);

    final button = find.byKey(const ValueKey('scan-open-review'));
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    await tester.tap(button);
    await settle(tester);

    expect(find.text('Sprawdź skan'), findsOneWidget);
    expect(find.textContaining('CUT 896.0 mm'), findsOneWidget);
    expect(find.textContaining('CUT 1200'), findsNothing);
  });

  for (final lang in AppLanguage.values) {
    for (final size in [const Size(360, 640), const Size(640, 360)]) {
      testWidgets('stored scan has a readable review action: $lang/$size',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(() => IsoScanDao().insert(IsoScanRecord(
              id: 'responsive-scan',
              name: 'Saved drawing',
              envelopeJson: jsonEncode(_envelope()),
              createdAt: 1,
            )));
        await tester.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(lang),
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(
                    padding: const EdgeInsets.only(bottom: 24),
                    textScaler: const TextScaler.linear(1.5),
                  ),
              child: child!,
            ),
            home: const IsoScannerScreen(),
          ),
        ));
        await settle(tester);
        final saved = find.text('Saved drawing');
        final panel = find.byType(ListView).last;
        await tester.ensureVisible(panel);
        await tester.scrollUntilVisible(saved, 180,
            scrollable: find
                .descendant(of: panel, matching: find.byType(Scrollable))
                .first);
        await tester.pump();
        await tester.ensureVisible(saved);
        await tester.pump();
        expect(saved.hitTestable(), findsOneWidget);
        await tester.tap(saved);
        await settle(tester);
        final button = find.byKey(const ValueKey('scan-open-review'));
        if (size.height > size.width) {
          expect(button.hitTestable(), findsOneWidget);
          expect(tester.getBottomLeft(button).dy,
              lessThanOrEqualTo(size.height - 24));
        }
        final loadedPanel = find.byType(ListView).last;
        await tester.ensureVisible(loadedPanel);
        await tester.scrollUntilVisible(button, -180,
            scrollable: find
                .descendant(of: loadedPanel, matching: find.byType(Scrollable))
                .first);
        await tester.pump();
        expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
        expect(button.hitTestable(), findsOneWidget);
        final text = find.descendant(of: button, matching: find.byType(Text));
        final paragraph = tester.renderObject<RenderParagraph>(text);
        expect(
            paragraph.size.height + .1,
            greaterThanOrEqualTo(
                paragraph.getMaxIntrinsicHeight(paragraph.size.width)),
            reason:
                'The full review action label must fit at the selected text size');
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('archiwum odtwarza poprawione numery bez ponownego skanowania',
      (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final envelope = _envelope();
    (envelope['result'] as Map)['welds'] = [
      for (final id in ['s1', 's2'])
        {
          'id': 'w-$id',
          'number': 'FW-017',
          'betweenIds': [id, 'E1'],
          'jointType': 'BW',
          'location': 'field',
          'confidence': 'high',
        },
    ];
    final row = IsoScanRecord(
        id: 'scan-archive',
        name: 'ISO-ARCH-17',
        envelopeJson: jsonEncode(envelope),
        createdAt: 123);
    await tester.runAsync(() => IsoScanDao().insert(row));
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await settle(tester);
    }

    Future<void> open() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);
      await tester.pumpWidget(app(const IsoScannerScreen()));
      await settle(tester);
      await tap(find.text('ISO-ARCH-17'));
      await tap(find.byKey(const Key('scan-open-review')));
      await tap(find.text('Spoiny (2)'));
    }

    await open();
    await tap(find.byKey(const Key('scan-weld-numbers-FW-017')));
    await tester.enterText(find.byKey(const Key('scan-number-1')), 'FW-018');
    await tap(find.byKey(const Key('scan-apply-numbers')));
    await settle(tester);
    await open();
    expect(find.textContaining('FW-017 / FW-018'), findsOneWidget);
    expect(find.text('FW-018'), findsOneWidget);
    await tester.runAsync(() async {
      final original = (await IsoScanDao().listRecent()).single;
      expect(original.projectRef, row.projectRef);
      expect(original.envelopeJson, row.envelopeJson);
    });
  });

  testWidgets('zapisany odczyt otwiera się ponownie bez skanu', (tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() => IsoScanDao().insert(IsoScanRecord(
          id: 'scan-1',
          name: 'DN100-P-1001-A1A',
          envelopeJson: jsonEncode(_envelope()),
          createdAt: DateTime(2026, 9, 26, 10, 30).millisecondsSinceEpoch,
        )));

    await tester.pumpWidget(app(const IsoScannerScreen()));
    await settle(tester);

    expect(find.text('ZAPISANE SKANY'), findsOneWidget);
    await tester.tap(find.text('DN100-P-1001-A1A'));
    await settle(tester);

    expect(find.text('1200'), findsOneWidget);
    final button = find.byKey(const ValueKey('scan-open-review'));
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    // Nothing was spent: the counter still shows the full day.
    expect(find.textContaining('Pozostało dziś'), findsOneWidget);
  });
  for (final hygienic in [false, true]) {
    testWidgets('archiwum pozwala sprawdzić braki lokalnie, BPE=$hygienic',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = _envelope();
      final result = env['result'] as Map;
      result['isHygienic'] = hygienic;
      result['needsUserInput'] = [
        {'type': 'takeout', 'ask': 'Kolano DN100 90° LR', 'componentId': 'E1'},
        {'type': 'takeout', 'ask': 'Kolano DN100 45° SR', 'componentId': 'E2'},
        {'type': 'material', 'ask': 'Materiał DN100?', 'componentId': 'R2'},
      ];
      result['uncertainty'] = ['Nieczytelny numer linii'];
      await tester.runAsync(() => IsoScanDao().insert(IsoScanRecord(
          id: 'local',
          name: 'ISO 01',
          envelopeJson: jsonEncode(env),
          createdAt: 12345)));
      await tester.pumpWidget(app(const IsoScannerScreen()));
      await settle(tester);
      await tester.ensureVisible(find.text('ISO 01'));
      await tester.tap(find.text('ISO 01'));
      await settle(tester);
      final details = find.byKey(const ValueKey('scan-open-details'));
      await tester.ensureVisible(details);
      await tester.tap(details);
      await settle(tester);
      expect(find.text('E1 · Kolano DN100 90° LR'), findsOneWidget);
      expect(find.text('Oś do czoła · 152 mm'),
          hygienic ? findsNothing : findsOneWidget);
      expect(find.textContaining('64 mm'), findsNothing);
      expect(find.text('Sprawdź wymiar w dokumentacji elementu.'),
          findsNWidgets(hygienic ? 0 : 1));
      expect(find.text('Nieczytelny numer linii'), findsOneWidget);
      await tester.tap(find.byTooltip('Zamknij').last);
      await settle(tester);
      expect(details, findsOneWidget);
      expect(find.textContaining('Pozostało dziś'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('pełne archiwum rozróżnia rewizje, arkusze i uszkodzone wpisy',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dao = IsoScanDao();
      for (var i = 0; i < 30; i++) {
        final envelope = _envelope();
        envelope['result']['titleBlock'].addAll({
          'drawingNumber': 'ISO-42',
          'revision': i == 0
              ? 2
              : i == 3
                  ? 20
                  : 3,
          'sheet': (i % 3) + 1,
        });
        await dao.insert(IsoScanRecord(
          id: 'scan-$i',
          name: 'Łódź CH-12',
          createdAt: i,
          envelopeJson:
              i == 1 ? '{"result":{"segments":"?"}}' : jsonEncode(envelope),
        ));
      }
    });
    final start = Builder(
        builder: (ctx) => TextButton(
            onPressed: () => Navigator.push(
                ctx,
                MaterialPageRoute<void>(
                    builder: (_) => const IsoScannerScreen())),
            child: const Text('Otwórz skaner')));
    await tester.pumpWidget(app(Scaffold(body: start)));
    await tester.tap(find.text('Otwórz skaner'));
    await settle(tester);
    final history = find.byTooltip('Zapisane skany');
    await tester.tap(history);
    await settle(tester);
    final search = find.byType(TextField);
    await tester.enterText(search, 'lodz ISO42 rew 2 arkusz 1');
    await tester.pump();
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.textContaining('Rew. 2 · Arkusz 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('scan-0')));
    await settle(tester);
    expect(find.text('Rewizja: 2', findRichText: true), findsOneWidget);
    expect(find.text('Arkusz: 1', findRichText: true), findsOneWidget);
    await tester.tap(history);
    await settle(tester);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('scan-1')), 400,
        scrollable: find.byType(Scrollable).first);
    await Scrollable.ensureVisible(
        tester.element(find.byKey(const ValueKey('scan-1'))),
        alignment: .5);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('scan-1')).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('scan-1')));
    await settle(tester);
    expect(find.text('Tego odczytu nie da się otworzyć.'), findsOneWidget);
    expect(find.text('Rewizja: 2', findRichText: true), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Otwórz skaner'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'zmiana nazwy blokuje zastąpienie i cofnięcie, dopóki użytkownik decyduje',
      (tester) async {
    tester.view.physicalSize = const Size(1050, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => IsoScanDao().insert(IsoScanRecord(
          id: 'rys',
          name: 'Linia CH',
          envelopeJson: jsonEncode(_envelope()),
          createdAt: 1,
        )));
    await tester.pumpWidget(app(const IsoScannerScreen()));
    await settle(tester);
    final name = find.byType(TextField);
    await tester.enterText(name, 'Moja nazwa');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Wyjść ze skanera?'), findsOneWidget);
    await tester.tap(find.text('Wróć'));
    await settle(tester);
    final recent = find.text('Linia CH');
    await tester.ensureVisible(recent);
    await tester.tap(recent);
    await settle(tester);
    expect(find.text('Zastąpić bieżący odczyt?'), findsOneWidget);
    await tester.tap(find.text('Wróć'));
    await settle(tester);
    expect(tester.widget<TextField>(name).controller!.text, 'Moja nazwa');
    await tester.tap(recent);
    await settle(tester);
    await tester.tap(find.text('Porzuć'));
    await settle(tester);
    expect(tester.widget<TextField>(name).controller!.text, 'Linia CH');
    await tester.enterText(name, 'Linia CH — zmiana');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.textContaining('Zmieniona nazwa'), findsOneWidget);
    await tester.tap(find.text('Wróć'));
    await settle(tester);
    final save = find.text('Zapisz nazwę w archiwum');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await settle(tester);
    expect(save, findsNothing);
    final record = await tester.runAsync(() => IsoScanDao().latest());
    expect(record!.name, 'Linia CH — zmiana');
    expect(record.envelope, _envelope());
    await tester.tap(find.byTooltip('Zapisane skany'));
    await settle(tester);
    expect(find.text('Linia CH — zmiana'), findsOneWidget);
  });
}
