import 'dart:convert';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/domain/quotes/quote_import.dart';
import 'package:cut_list_app/domain/quotes/iso_issue.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_settings.dart';

import '../../support/test_database.dart';

import 'scan_quote_review_test.dart' show repeatedScan, pressQuote, qKey;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

WeldQuote _quote(QuoteSite site) => WeldQuote(
      id: 'q-import',
      number: 'WYC/2026/010',
      title: 'Dokończenie instalacji',
      site: site,
      createdAt: DateTime(2026, 10, 17).millisecondsSinceEpoch,
      updatedAt: DateTime(2026, 10, 17).millisecondsSinceEpoch,
    );

Future<void> _openEditor(WidgetTester tester, WeldQuote quote) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(AppLanguage.pl),
    child: MaterialApp(
      home: QuoteEditPage(
        quote: quote,
        settings: const QuoteSettings(),
        saveDelay: const Duration(milliseconds: 100),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<List<QuoteJoint>> _savedJoints(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await _settle(tester);
  final rows = (await tester.runAsync(() => WeldQuoteDao().listAll()))!;
  return rows.single.joints;
}

Future<void> seedIssues() async {
  final db = await AppDatabase.get();
  await db.delete(WeldQuoteDao.table);
  await db.delete(IsoScanDao.table);
  final raw = repeatedScan();
  for (final revision in ['A', 'B', 'C']) {
    final data = raw.envelope!;
    final result = data['result'];
    result['titleBlock']['revision'] = revision;
    if (revision == 'C') result['titleBlock']['drawingNumber'] = 'ISO-P-3999';
    final welds = result['welds'] as List;
    welds.last['number'] = 'FW2';
    if (revision == 'B') {
      result['titleBlock']['drawingNumber'] = ' iso-p-3001 ';
      result['segments'] = (result['segments'] as List).reversed.toList();
      result['welds'] = welds.reversed.toList();
      welds.last['number'] = 'FW-NEW';
    }
    await IsoScanDao().insert(IsoScanRecord(
        id: 'r$revision',
        name: 'Pipe $revision',
        envelopeJson: jsonEncode(data),
        createdAt: raw.createdAt + revision.codeUnitAt(0)));
  }
}

Future<void> pick(WidgetTester t, String rev) async {
  await pressQuote(t, 'import-joints');
  await pressQuote(t, 'import-source-scan');
  await pressQuote(t, 'import-scan-r$rev');
}

WeldEntry _weld(
  String id, {
  required String project,
  required String package,
  String od = '114.3',
}) =>
    WeldEntry(
      id: id,
      weldNo: id.toUpperCase(),
      projectName: project,
      pipeName: '',
      material: '',
      od: od,
      t: '6.02',
      method: '',
      welder: '',
      date: '',
      notes: '',
      status: WeldStatus.pending,
      testPackage: package,
      jointType: 'BW',
    );

void main() {
  test(
      'different sheets, cut slots and journal packages are compared by actual ISO references',
      () {
    final a = IsoIssue.from('ISO-12 / 3', 'A')!;
    final b = IsoIssue.from(' iso-12/3 ', 'B')!;
    final plan = planQuoteImport([
      const ImportWeld(
          ref: 'W1',
          jointType: 'BW',
          odMm: 114.3,
          wallMm: 6.02,
          cutSlot: '1:end')
    ], defaultPosition: WeldPosition.pa);
    final base = _quote(QuoteSite.shop);
    WeldQuote priced({IsoIssue? issue, bool cut = false}) {
      final items = quoteJointsFromImport(plan,
          selected: {plan.groups.single.key},
          newId: () => 'qa',
          issue: issue,
          scan: cut ? null : (sheet: 'source-A', revision: 'raw'),
          cutSheet: 'source-A',
          cut: cut ? (project: 'pA', revision: 'rA', gap: 2.0) : null);
      return base.copyWith(joints: [
        for (final j in items)
          QuoteJoint.fromJson(
              jsonDecode(jsonEncode(j.copyWith(label: 'edited').toJson())))
      ]);
    }

    final scan = priced(issue: a);
    final cut = priced(issue: a, cut: true);
    expect(compareIsoImports(scan, plan.groups, sheet: 'source-A'), isEmpty);
    expect(
        compareIsoImports(scan, plan.groups,
            sheet: 'source-A', cutProject: 'pA'),
        hasLength(1));
    expect(
        compareIsoImports(cut, plan.groups, sheet: 'source-A'), hasLength(1));
    expect(
        compareIsoImports(cut, plan.groups,
            sheet: 'source-A', cutProject: 'pA', issue: a),
        isEmpty);
    expect(
        compareIsoImports(cut, plan.groups,
                sheet: 'other', cutProject: 'pB', issue: b)
            .keys
            .single
            .before,
        'A');
    expect(
        compareIsoImports(scan, plan.groups,
            sheet: 'other', issue: IsoIssue.from('ISO-123', 'A')),
        isEmpty);
    expect(
        compareIsoImports(scan, plan.groups, sheet: 'other', issue: a)
            .values
            .single,
        {'W1'});
    expect(compareIsoImports(scan, [], sheet: 'other', issue: b), isEmpty);
    expect(compareIsoImports(priced(), plan.groups, sheet: 'other', issue: b),
        isEmpty);
    expect(
        compareIsoImports(priced(), plan.groups,
            sheet: 'other', issue: b, archived: {'source-A': a}),
        hasLength(1));
    final journal = planQuoteImport([
      importWeldFromJournal(_weld('w1', project: 'P1', package: 'T1')
          .copyWith(isoDrawing: b.number, isoRev: b.revision)),
      importWeldFromJournal(
          _weld('w2', project: 'P1', package: 'T2', od: '88.9')
              .copyWith(isoDrawing: 'ISO-99', isoRev: 'C')),
    ], defaultPosition: WeldPosition.pa);
    expect(compareIsoImports(scan, journal.groups).values.single, {'W1'});
    expect(compareIsoImports(scan, journal.groups.where((g) => g.odMm == 88.9)),
        isEmpty);
    final savedJournal = base.copyWith(
        joints: quoteJointsFromImport(journal,
            selected: journal.groups.map((g) => g.key).toSet(),
            newId: () => 'test'));
    final overlap =
        compareIsoImports(savedJournal, plan.groups, sheet: 'new', issue: a);
    expect(overlap.keys.single.before, 'B');
    expect(overlap.values.single, {'W1'});
  });

  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('a reordered ISO revision cannot silently double a saved quote',
      (t) async {
    await t.runAsync(seedIssues);
    await _openEditor(t, _quote(QuoteSite.shop));
    await pick(t, 'A');
    await pressQuote(t, 'import-confirm');
    final first = (await _savedJoints(t)).single;
    expect(first.count, 6);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final saved = (await t.runAsync(() async {
      final db = await AppDatabase.get();
      await db.delete(IsoScanDao.table, where: 'id=?', whereArgs: ['rA']);
      return WeldQuoteDao().listAll();
    }))!
        .single;
    await _openEditor(t, saved);
    await pick(t, 'B');
    expect(find.text('Porównaj zakres ISO'), findsOneWidget);
    await pressQuote(t, 'import-confirm');
    expect(find.text('ISO-P-3001'), findsOneWidget);
    expect(find.text('1, 2, 3, 4, FW1'), findsOneWidget);
    expect(qKey('iso-review-add'), findsOneWidget);
    expect(find.textContaining('Rew. A'), findsOneWidget);
    expect(find.textContaining('Rew. B'), findsOneWidget);
    await pressQuote(t, 'iso-review-cancel');
    expect((await _savedJoints(t)).single.id, first.id);
    await pressQuote(t, 'import-back');
    await pressQuote(t, 'import-scan-rC');
    expect(find.text('Porównaj zakres ISO'), findsNothing);
    await pressQuote(t, 'import-back');
    await pressQuote(t, 'import-scan-rB');
    await pressQuote(t, 'import-confirm');
    await pressQuote(t, 'iso-review-add');
    final joints = await _savedJoints(t);
    expect(joints.map((j) => j.count), [6, 6]);
    expect(
        joints.first.scanOrigin!.sheet, isNot(joints.last.scanOrigin!.sheet));
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('a changed revision needs another preview after the comparison',
      (t) async {
    await t.runAsync(seedIssues);
    await _openEditor(t, _quote(QuoteSite.shop));
    await pick(t, 'A');
    await pressQuote(t, 'import-confirm');
    final first = (await _savedJoints(t)).single;
    await pick(t, 'B');
    await pressQuote(t, 'import-confirm');
    await t.runAsync(() => IsoScanDao().rename('rB', 'Corrected'));
    await pressQuote(t, 'iso-review-add');
    expect(find.textContaining('Skan lub spoiny zmieniły się'), findsOneWidget);
    expect((await _savedJoints(t)).single.id, first.id);
    await t.tap(find.text('Spróbuj ponownie'));
    await _settle(t);
    await t.pumpAndSettle();
    await pressQuote(t, 'import-scan-rB');
    await pressQuote(t, 'import-confirm');
    expect(qKey('iso-review-add'), findsOneWidget);
    await pressQuote(t, 'iso-review-add');
    expect((await _savedJoints(t)).length, 2);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
  });

  testWidgets('changing accounts closes the private ISO comparison', (t) async {
    final old = AccountService.instance;
    final client = MockClient((_) async =>
        http.Response('{"account":{"id":"qa-other"},"token":"fixture"}', 200));
    final guest = AccountService.forTesting(client);
    AccountService.instance = guest;
    addTearDown(() {
      AccountService.instance = old;
      guest.dispose();
      client.close();
    });
    await t.runAsync(guest.load);
    await t.runAsync(seedIssues);
    await _openEditor(t, _quote(QuoteSite.shop));
    await pick(t, 'A');
    await pressQuote(t, 'import-confirm');
    expect((await _savedJoints(t)).length, 1);
    await pick(t, 'B');
    await pressQuote(t, 'import-confirm');
    expect(qKey('iso-review-add'), findsOneWidget);
    await t.runAsync(() => guest.signIn('fixture', 'fixture'));
    await _settle(t);
    await t.pumpAndSettle();
    // The account event starts the snackbar dismissal on the real event
    // loop. Flush its completion before the test disposes ScaffoldMessenger.
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(find.text('Cofnij'), findsNothing);
    expect(qKey('iso-review-add'), findsNothing);
    expect(qKey('import-confirm'), findsNothing);
    expect(find.textContaining('ISO-P-3001'), findsNothing);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
  });
}
