import 'dart:io';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/domain/quotes/quote_import.dart';
import '../../support/weld_fixtures.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/services/scan_quote_import.dart';
import 'scan_quote_review_test.dart' show seedQuoteScan, fixSheetMarks;
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/weld_geometry.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/features/quotes/quote_cut_status.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/features/quotes/quote_summary_tab.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/cut_quote_import.dart';
import 'package:cut_list_app/services/quote_settings.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../support/test_database.dart';
import '../../support/test_account.dart';

WeldQuote linked(String hash) => WeldQuote(
        id: 'q-test',
        number: 'WYC/27',
        title: 'Kolektor',
        createdAt: 1,
        updatedAt: 1,
        joints: [
          QuoteJoint(
              id: 'j',
              kind: JointKind.pipeButt,
              odMm: 114.3,
              wallMm: 6.02,
              gapMm: 3,
              count: 3,
              label: 'ISO Q-27',
              cutOrigin: CutOrigin('p', hash, ['1:start', '1:join1', '1:end']))
        ]);

Future<void> settle(WidgetTester t) async {
  // Native SQLite transactions advance on the real event loop, with
  // widget pumps between statement completions.
  for (var i = 0; i < 16; i++) {
    await t
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 12)));
    await t.pump(const Duration(milliseconds: 50));
  }
  await t.pumpAndSettle();
}

Finder k(String name) => find.byKey(ValueKey(name));

Future<String> createCut() async {
  final db = await AppDatabase.get();
  await db.delete('segments');
  await db.delete('projects');
  await insertTestProject('p');
  await db.insert('segments', {
    'id': 's',
    'project_id': 'p',
    'seq_no': 1,
    'diameter_mm': 114.3,
    'wall_thickness_mm': 6.02,
    'start_kind': 'axial',
    'end_kind': 'axial',
    'start_value_mm': 152,
    'end_value_mm': 152,
    'iso_mm': 7310,
    'iso_expr': '7310',
    'cut_mm': 7000,
    'created_at': 1,
    'updated_at': 1,
  });
  await db.update('projects', {'gap_mm': 3, 'material_group': 'CS'});
  return cutQuoteRevision((await loadCutProjectsForImport()).single);
}

Future<void> changeCut() async {
  await (await AppDatabase.get()).update('segments', {'cut_mm': 13000});
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final sends = <MethodCall>[];
  final copies = <String>[];
  final changes = <QuoteStatus>[];
  late Directory sandbox;
  const share = MethodChannel('dev.fluttercommunity.plus/share');
  const path = MethodChannel('plugins.flutter.io/path_provider');
  setUp(() async {
    sends.clear();
    copies.clear();
    changes.clear();
    sandbox = await Directory.systemTemp.createTemp('qa_quote_cut_');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(share, (c) async {
      sends.add(c);
      return 'fixture';
    });
    m.setMockMethodCallHandler(path, (_) async => sandbox.path);
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') {
        copies.add((c.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() async {
      for (final ch in [share, path, SystemChannels.platform]) {
        m.setMockMethodCallHandler(ch, null);
      }
      await sandbox.delete(recursive: true);
    });
  });
  Future<void> open(WidgetTester t, WeldQuote quote,
      {bool editor = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(900, 5400);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: editor
                ? QuoteEditPage(
                    quote: quote,
                    initialTab: 3,
                    settings: const QuoteSettings())
                : Scaffold(
                    body: QuoteSummaryTab(
                        quote: quote,
                        result: computeQuote(quote),
                        settings: const QuoteSettings(),
                        onChanged: (q) => changes.add(q.status),
                        beforeExport: () async {})))));
    await settle(t);
  }

  testWidgets('journal prices survive progress, recheck edits during PDF export', (t) async {
    final dao = WeldJournalDao();
    final entry = weld('private-id', project: '', iso: 'ISO-A', weldNo: 'W1')
        .copyWith(od: '114.3', t: '6.02', jointType: 'BW');
    final quote = (await t.runAsync(() async {
      await (await AppDatabase.get()).delete('weld_journal');
      await dao.insert(entry);
      final plan = planQuoteImport([importWeldFromJournal(entry)],
          defaultPosition: WeldPosition.pa);
      final joints = quoteJointsFromImport(plan,
          selected: {plan.groups.single.key}, newId: () => 'w');
      await dao.update(entry.copyWith(date: '2026-12-16', notes: 'ok'));
      return linked('').copyWith(joints: joints);
    }))!;
    await open(t, quote);
    expect(k('quote-cut-outdated'), findsNothing);
    await t.runAsync(() => dao.update(entry.copyWith(material: 'P235GH')));
    await t.tap(k('pdf-client'));
    await settle(t);
    expect(sends, isEmpty);
    expect(find.textContaining('ISO-A / W1'), findsWidgets);
    await t.runAsync(() => dao.update(entry.copyWith(t: '9.53')));
    await t.tap(k('cut-export-continue'));
    await settle(t);
    expect(sends, isEmpty);
    expect(changes, isEmpty);
    expect(find.textContaining('podczas potwierdzania'), findsOneWidget);
    await t.runAsync(() => dao.softDelete(entry.id));
    await t.tap(k('pdf-client'));
    await settle(t);
    expect(k('cut-export-warning'), findsOneWidget);
    await t.tap(k('cut-export-back'));
    await settle(t);
    expect(sends, isEmpty);
    expect(changes, isEmpty);
    await t.runAsync(() => dao.insert(entry.copyWith(id: 'replacement')));
    await t.tap(k('pdf-client'));
    await settle(t);
    expect(k('cut-export-warning'), findsOneWidget);
    await t.tap(k('cut-export-continue'));
    for (var i = 0; i < 10 && sends.isEmpty; i++) {
      await settle(t);
    }
    final pdf = File(((sends.single.arguments as Map)['paths'] as List).single as String);
    expect(pdf.path, startsWith(sandbox.path));
    expect(pdf.readAsBytesSync().take(4), [37, 80, 68, 70]);
    expect(changes, [QuoteStatus.sent]);
  });

  testWidgets('ISO checks the saved number decision again before export', (t) async {
    final quote = (await t.runAsync(() async {
      await seedQuoteScan();
      await fixSheetMarks();
      final draft = (await IsoScanDao().quoteSources()).single.numbers;
      final base = linked('');
      return base.copyWith(joints: [
        base.joints.single.copyWith(
            cutOrigin: () => null,
            scanOrigin: () => ScanOrigin(draft.sheet,
                scanPricingRevision(draft, reviewed: true), ['FW1', 'FW-018', '3'])),
      ]);
    }))!;
    await open(t, quote);
    expect(k('quote-cut-outdated'), findsNothing);
    await t.runAsync(() => fixSheetMarks(second: null));
    await t.tap(k('share-text'));
    await settle(t);
    expect(sends, isEmpty);
    expect(k('cut-export-warning'), findsOneWidget);
    expect(find.textContaining('Zmieniono dane ISO'), findsWidgets);
    await t.tap(k('cut-export-back'));
    await settle(t);
    expect(sends, isEmpty);
    expect(changes, isEmpty);
    await t.tap(k('share-text'));
    await settle(t);
    await t.runAsync(() => fixSheetMarks(second: 'FW-019'));
    await t.tap(k('cut-export-continue'));
    await settle(t);
    expect(sends, isEmpty);
    expect(changes, isEmpty);
    expect(find.textContaining('Dane źródłowe zmieniły się'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'Wynik otwarty bez zakładki Spoiny ponownie sprawdza CUT po wznowieniu',
      (t) async {
    final hash = (await t.runAsync(createCut))!;
    await open(t, linked(hash), editor: true);
    expect(k('quote-cut-outdated'), findsNothing);
    expect(find.byType(QuoteSummaryTab), findsOneWidget);
    expect(find.byType(QuoteCutStatus), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.runAsync(changeCut);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t);
    expect(k('quote-cut-outdated'), findsOneWidget);
    expect(find.textContaining('ISO Q-27'), findsWidgets);
  });
  testWidgets(
      'sprawdza źródło tuż przed udostępnieniem i pozwala użyć historycznej kwoty',
      (t) async {
    final hash = (await t.runAsync(createCut))!;
    final quote = linked(hash);
    await open(t, quote);
    await t.runAsync(changeCut);
    await t.tap(k('share-text'));
    await settle(t);
    expect(sends, isEmpty);
    expect(k('cut-export-warning'), findsOneWidget);
    await t.tap(k('cut-export-continue'));
    await settle(t);
    expect(sends, hasLength(1));
    expect((sends.single.arguments as Map)['text'], contains('316,54'));
    expect(changes, [QuoteStatus.sent]);
  });
  testWidgets(
      'brak źródła, anulowanie pięciu dróg wyjścia nie przekazuje danych',
      (t) async {
    await t.runAsync(() async {
      await createCut();
      final db = await AppDatabase.get();
      await db.delete('segments');
      await db.delete('projects');
    });
    await open(t, linked('old'));
    for (final key in [
      'copy-shopping',
      'share-shopping',
      'pdf-client',
      'pdf-internal',
      'share-text'
    ]) {
      await t.tap(k(key));
      await settle(t);
      expect(k('cut-export-warning'), findsOneWidget, reason: key);
      await t.tap(k('cut-export-back'));
      await settle(t);
      expect(copies, isEmpty);
      expect(sends, isEmpty);
      expect(changes, isEmpty);
    }
    expect(sandbox.listSync(), isEmpty);
  });
  testWidgets(
      'przy zgodnej rewizji kopiuje zakupy bez cen, nie zmienia statusu',
      (t) async {
    final hash = (await t.runAsync(createCut))!;
    await open(t, linked(hash));
    await t.tap(k('copy-shopping'));
    await settle(t);
    expect(copies.single, contains('0,145 m³'));
    expect(copies.single, contains('0,16 m³'));
    expect(copies.single, isNot(contains('zł')));
    expect(sends, isEmpty);
    expect(changes, isEmpty);
  });
  testWidgets('ponowna zmiana w trakcie decyzji wymaga aktualnego sprawdzenia',
      (t) async {
    await t.runAsync(createCut);
    await open(t, linked('old'));
    await t.tap(k('copy-shopping'));
    await settle(t);
    expect(k('cut-export-warning'), findsOneWidget);
    await t.runAsync(changeCut);
    await t.tap(k('cut-export-continue'));
    await settle(t);
    expect(copies, isEmpty);
    expect(find.textContaining('podczas potwierdzania'), findsOneWidget);
  });

  testWidgets(
      'PDF kosztorysu i oferty używa zatwierdzonego zakresu i właściwego statusu',
      (t) async {
    await t.runAsync(createCut);
    await open(t, linked('old'));
    for (final key in ['pdf-internal', 'pdf-client']) {
      await t.tap(k(key));
      await settle(t);
      expect(k('cut-export-warning'), findsOneWidget);
      await t.tap(k('cut-export-continue'));
      await settle(t);
      final total = key == 'pdf-client' ? 2 : 1;
      for (var i = 0; i < 10 && sends.length < total; i++) {
        await settle(t);
      }
      expect(sends, hasLength(total));
      final file = File(
          ((sends.last.arguments as Map)['paths'] as List).single as String);
      expect(file.path, startsWith(sandbox.path));
      expect(file.readAsBytesSync().take(4), [37, 80, 68, 70]);
      expect(changes, key == 'pdf-client' ? [QuoteStatus.sent] : isEmpty);
    }
  });

  testWidgets('wylogowanie zamyka potwierdzenie i nie udostępnia danych',
      (t) async {
    await t.runAsync(seedSignedInAccount);
    addTearDown(seedGuestAccount);
    await open(t, linked('old'), editor: true);
    await t.tap(k('share-text'));
    await settle(t);
    expect(k('cut-export-warning'), findsOneWidget);
    await t.runAsync(AccountService.instance.signOut);
    await settle(t);
    expect(k('cut-export-warning'), findsNothing);
    expect(find.textContaining('ISO Q-27'), findsNothing);
    expect(sends, isEmpty);
    expect(copies, isEmpty);
  });
}
