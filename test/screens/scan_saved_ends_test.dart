import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/screens/fitter_screen.dart';
import 'package:cut_list_app/models/iso_fitting.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'scan_segment_edit_test.dart' show scannedEndRow;

import '../support/test_database.dart';

Widget _wrap(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.en),
      child: MaterialApp(home: child),
    );

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 150 && !done(); i++) {
    await flushTestDatabase(tester);
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> seedEnds(WidgetTester tester, bool reverse, String id) async {
  await tester.runAsync(() async {
    await ProjectDao().insert(Project(
        id: id,
        name: 'ISO-443',
        materialGroup: 'SS',
        diameterMm: 114.3,
        wallThicknessMm: 3,
        currentDiameterMm: 114.3,
        stockLengthMm: 6000,
        sawKerfMm: 1,
        gapMm: 3,
        createdAt: 1,
        updatedAt: 1));
    await SegmentDao().insert(
        {...scannedEndRow(reverse), 'id': '$id-pipe', 'project_id': id});
  });
}

Future<void> waitForSaved(WidgetTester tester, Finder f) async {
  await _pumpUntil(tester, () => f.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  expect(f, findsOneWidget);
}

void main() {
  useTestDatabase();
  testWidgets(
      'a profile change closes both the piece mark dialog and its saved segment',
      (t) async {
    final old = AccountService.instance;
    final client = MockClient((_) async => http.Response(
        jsonEncode({
          'account': {'id': 'other-owner'},
          'token': 'fixture'
        }),
        200));
    final guest = AccountService.forTesting(client);
    AccountService.instance = guest;
    await t.runAsync(guest.load);
    addTearDown(() {
      AccountService.instance = old;
      guest.dispose();
      client.close();
    });
    t.view.physicalSize = const Size(1024, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await seedEnds(t, true, 'private');
    await t.pumpWidget(_wrap(const FitterScreen(projectId: 'private')));
    final card = find.textContaining('Start · Gate valve');
    await waitForSaved(t, card);
    await t.tap(card);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('segment-label')));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'PRIVATE-443');
    await t.pumpAndSettle();
    expect(find.text('PRIVATE-443'), findsOneWidget);
    await t.runAsync(() => guest.signIn('fixture@example.invalid', 'test'));
    await t.pumpAndSettle();
    expect(find.text('PRIVATE-443'), findsNothing);
    expect(find.text('Edit segment 1'), findsNothing);
    expect(find.text('Gate valve'), findsNothing);
    expect(find.text('ISO-443'), findsNothing);
    await t.runAsync(guest.signOut);
    await t.pumpAndSettle();
    await t.runAsync(() async {
      final original = (await SegmentDao().listForProject('private')).single;
      expect(original.label, isNull);
      expect(original.cutMm, 1613);
    });
  });
  for (final reverse in [true, false]) {
    testWidgets(
        'ISO ends after editing and reopening the saved CUT, reversed=$reverse',
        (t) async {
      t.view.physicalSize = const Size(1024, 1800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final id = 'iso-proj-$reverse';
      await seedEnds(t, reverse, id);
      await t.pumpWidget(_wrap(FitterScreen(projectId: id)));
      final card = find.textContaining(reverse
          ? 'Start · Gate valve\nEnd · Elbow 90°'
          : 'Start · Elbow 90°\nEnd · Gate valve');
      await waitForSaved(t, card);
      await t.tap(card);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '2200+0.5');
      await t.pumpAndSettle();
      await t.tap(find.text('Save changes'));
      await waitForSaved(t, find.textContaining('CUT: 1813.5 mm'));
      expect(card, findsOneWidget);
      await t.tap(card);
      await t.pumpAndSettle();
      expect(find.text('CUT = 1813.5 mm'), findsOneWidget);
      await t.tap(find.byTooltip('Remove item').first);
      await t.pumpAndSettle();
      await t.tap(find.text('Open end').last);
      await t.pumpAndSettle();
      final expected = reverse ? 2045.5 : 1968.5;
      expect(find.text('CUT = $expected mm'), findsOneWidget);
      await t.tap(find.text('Save changes'));
      await waitForSaved(t, find.textContaining('CUT: $expected mm'));
      await t.runAsync(() async {
        final saved = (await SegmentDao().listForProject(id)).single;
        expect(saved.isoFittings.single.side, IsoSide.end);
        expect(
            saved.isoFittings.single.tool, reverse ? 'elbow90' : 'gateValve');
        expect(saved.isoRef, reverse ? 'OPEN|AXIS' : 'OPEN|FACE_FAR');
        expect(saved.cutMm, expected);
        expect(saved.isoExpr, '2200+0.5');
        final csv = buildCutListCsv(
            projectName: 'ISO-443',
            materialGroup: 'SS',
            stockLengthMm: 6000,
            sawKerfMm: 1,
            segments: [saved],
            english: true);
        expect(csv, contains('$expected'));
      });
    });
  }
}
