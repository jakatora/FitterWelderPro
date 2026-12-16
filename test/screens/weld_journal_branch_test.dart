import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/domain/progress/weld_progress.dart';
import 'package:cut_list_app/domain/quotes/quote_import.dart';
import 'package:cut_list_app/domain/weld_journal/weld_dimensions.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/domain/weld_journal/weld_defaults.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/widgets/weld_journal/weld_editor_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import '../support/weld_fixtures.dart';

WeldEntry branchSample(String id) =>
    weld(id, weldNo: 'BR-21', project: 'R-12', iso: 'ISO-41', line: 'B-20')
        .copyWith(od: '60.3', t: '3.91', jointType: 'BR', headerOd: '114.3');

Future<void> settleEditor(WidgetTester t) async {
  for (int i = 0; i < 6; i++) {
    await flushTestDatabase(t);
    await t.pump(const Duration(milliseconds: 80));
  }
  for (int i = 0;
      i < 50 &&
          find
              .textContaining(RegExp('Zapisywanie|Saving'))
              .evaluate()
              .isNotEmpty;
      i++) {
    await t
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await t.pump(const Duration(milliseconds: 80));
  }
  await t.pumpAndSettle();
}

Future<void> tapEditor(WidgetTester t, Finder f) async {
  await Scrollable.ensureVisible(t.element(f), alignment: .5);
  await t.pumpAndSettle();
  await t.runAsync(() => t.tap(f));
  await settleEditor(t);
}

Widget launchEditor(WeldEntry entry, {bool quick = false}) => Scaffold(
    body: Builder(
        builder: (ctx) => FilledButton(
            onPressed: () => showWeldEditor(ctx,
                initial: entry,
                isNew: false,
                journal: [entry],
                journalProjects: [entry.projectName],
                stamp: 'JK-12',
                diameterOnly: quick),
            child: const Text('OPEN'))));

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final main = find.byKey(const Key('weld-header-od'));
  final od = find.byKey(const Key('weld-diameter-input'));
  final wall = find.byKey(const Key('weld-branch-wall'));
  final save = find.text('Zapisz');
  Future<void> start(WidgetTester t, WeldEntry entry,
      {bool quick = false}) async {
    await t.runAsync(() => WeldJournalDao().insert(entry));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: launchEditor(entry, quick: quick))));
    await tapEditor(t, find.text('OPEN'));
  }

  Future<WeldEntry> read(WidgetTester t, String id) async =>
      (await t.runAsync(() => WeldJournalDao().getById(id)))!;
  test(
      'BR allows equal pipes, distinguishes missing and invalid header in a quote',
      () {
    BranchIssue? issue(String od, String header, String wall,
            {bool quick = false}) =>
        checkBranchDimensions(
            od: od, headerOd: header, wall: wall, requireBranch: quick);
    expect(issue('60,3', 'Ø60.3 mm', '3,91'), isNull);
    expect(issue('60,3', '', '3,91'), isNull);
    expect(issue('', '114.3', ''), isNull);
    expect(issue('', '114.3', '', quick: true), BranchIssue.branch);
    expect(issue('60,3', 'DN100', '3,91'), BranchIssue.header);
    expect(issue('60,3', '114,3', 'NaN'), BranchIssue.wall);
    expect(issue('60,3', '114,3', '30,15'), BranchIssue.thickWall);
    final entry = branchSample('legacy');
    expect(importWeldFromJournal(entry.copyWith(headerOd: 'DN100')).skip,
        ImportSkipReason.badSize);
    expect(importWeldFromJournal(entry.copyWith(headerOd: '')).skip, isNull);
  });

  testWidgets(
      'a legacy branch can be completed in landscape above the keyboard',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(640, 340);
    addTearDown(t.view.reset);
    final source = branchSample('legacy').copyWith(headerOd: '');
    await start(t, source);
    await t.ensureVisible(main);
    await t.enterText(main, '168,3');
    t.view.viewInsets = const FakeViewPadding(bottom: 185);
    await t.pumpAndSettle();
    expect(main.hitTestable(), findsOneWidget);
    expect(t.testTextInput.isVisible, isTrue);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    await tapEditor(t, save);
    expect((await read(t, source.id)).headerOd, '168,3');
  });

  testWidgets('both BR fields stay locked after inspection', (t) async {
    final source = branchSample('locked').copyWith(inspector: 'QC');
    await start(t, source, quick: true);
    expect(t.widget<TextField>(od).enabled, isFalse);
    expect(t.widget<TextField>(main).enabled, isFalse);
    await tapEditor(t, save);
    expect((await read(t, source.id)).headerOd, '114.3');
    expect(find.byType(WeldEditorSheet), findsOneWidget);
  });

  for (final quick in [false, true]) {
    testWidgets(
        'BR editor separates branch and header, validates, saves and records history quick=$quick',
        (t) async {
      final source =
          branchSample('test-$quick').copyWith(od: quick ? '' : '60.3');
      await start(t, source, quick: quick);
      expect(main, findsOneWidget);
      expect(t.widget<TextField>(main).controller!.text, '114.3');
      await t.enterText(od, '168,3');
      await tapEditor(t, save);
      expect(find.textContaining('mniejsza od'), findsOneWidget);
      expect((await read(t, source.id)).od, source.od);
      await t.enterText(od, '60,3');
      await t.enterText(main, '0');
      await tapEditor(t, save);
      expect(find.textContaining('większą od zera'), findsOneWidget);
      await t.enterText(main, '168,3');
      if (!quick) {
        await t.enterText(wall, '30,15');
        await tapEditor(t, save);
        expect(find.textContaining('połowy'), findsOneWidget);
        await t.enterText(wall, '3,91');
      }
      await tapEditor(t, save);
      expect(find.byType(WeldEditorSheet), findsNothing);
      final entry = await read(t, source.id);
      expect((entry.od, entry.headerOd), ('60,3', '168,3'));
      expect(entry.t, quick ? '3.91' : '3,91');
      expect(weldDiameterInches(entry)!.inches, 2);
      final joint = importWeldFromJournal(entry);
      expect((joint.odMm, joint.wallMm, joint.headerOdMm), (60.3, 3.91, 168.3));
      final changes =
          (await t.runAsync(() => WeldJournalDao().history(entry.id)))!;
      final change = changes.singleWhere((c) => c.field == 'header_od');
      expect((change.oldValue, change.newValue), ('114.3', '168,3'));
      expect(
          nextWeldFrom(entry,
                  id: 'x', weldNo: 'BR-22', date: '2026-12-16', stamp: 'JK-12')
              .headerOd,
          '168,3');
    });
  }
  testWidgets('a change to BW removes the header', (t) async {
    final source = branchSample('change');
    await start(t, source);
    await tapEditor(t, find.text('BW doczołowe'));
    expect(main, findsNothing);
    await tapEditor(t, save);
    final stored = await read(t, source.id);
    expect(stored.jointType, 'BW');
    expect(stored.headerOd, isEmpty);
  });
  testWidgets('a stale card cannot overwrite a newer header', (t) async {
    final source = branchSample('stale');
    await start(t, source);
    await t.enterText(main, '168,3');
    await t.runAsync(
        () => WeldJournalDao().update(source.copyWith(headerOd: '219.1')));
    await tapEditor(t, save);
    expect((await read(t, source.id)).headerOd, '219.1');
    expect(
        find.textContaining('Wpis w dzienniku uległ zmianie'), findsOneWidget);
    await tapEditor(t, find.text('Wróć do karty'));
    expect(t.widget<TextField>(main).controller!.text, '168,3');
    await tapEditor(t, save);
    await tapEditor(t, find.text('Porzuć i odśwież'));
    expect(find.byType(WeldEditorSheet), findsNothing);
    expect((await read(t, source.id)).headerOd, '219.1');
  });
}
