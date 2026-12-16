import 'dart:convert';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/fitter_screen.dart';
import 'package:cut_list_app/screens/cut_list_summary_screen.dart';
import 'package:cut_list_app/screens/segment_builder_screen.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_database.dart';
import 'scan_weld_diameter_test.dart' show reducerSample;

Future<void> seedRoutes() async {
  final db = await AppDatabase.get();
  await db.delete('segments');
  await db.delete('projects');
  final scan = reducerSample();
  final plan = planFromScan(scan);
  final fittings = scanFittingsFor(scan, plan.segments);
  for (final id in ['A', 'B', 'C']) {
    await insertTestProject(id);
    final od = id == 'A' ? 114.3 : 60.325;
    final wall = id == 'A' ? 6.02 : 3.91;
    await db.update(
        'projects',
        {
          'name': 'ISO-42-$id',
          'gap_mm': 0,
          'diameter_mm': od,
          'current_diameter_mm': od,
          'wall_thickness_mm': wall,
        },
        where: 'id=?',
        whereArgs: [id]);
    for (final s in plan.segments.take(id == 'A'
        ? 3
        : id == 'B'
            ? 1
            : 0)) {
      final row = segmentRowFor(s,
          id: '$id-${s.seqNo}',
          projectId: id,
          diameterMm: od,
          wallThicknessMm: wall,
          fittings: id == 'A' ? fittings[s.sourceId] ?? const [] : const [],
          nowMs: 10)!;
      if (id == 'B') {
        row.addAll(
            {'diameter_mm': od, 'wall_thickness_mm': wall, 'label': 'AB-55'});
      }
      await db.insert('segments', row);
    }
  }
  await CutMarkDao()
      .mark(projectId: 'A', segmentId: 'A-2', part: 1, cutMm: 586);
}

Future<void> routeReady(WidgetTester t) async {
  for (int n = 0; n < 28; n++) {
    await t
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump(const Duration(milliseconds: 50));
    if (n >= 8 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
  }
  expect(find.byType(CircularProgressIndicator), findsNothing);
  await t.pumpAndSettle();
}

Widget routeView(ValueNotifier<String> id, {bool summary = false}) =>
    ValueListenableBuilder<String>(
        valueListenable: id,
        builder: (_, p, child) => summary
            ? CutListSummaryScreen(projectId: p)
            : FitterScreen(projectId: p));

Future<void> blockRouteWrite() async {
  final db = await AppDatabase.get();
  await db.execute(
      "CREATE TRIGGER stop_route_sync BEFORE UPDATE OF current_diameter_mm ON projects WHEN NEW.current_diameter_mm=88.9 BEGIN SELECT RAISE(ABORT,'offline fixture'); END");
}

Future<void> unblockRouteWrite() async {
  final db = await AppDatabase.get();
  await db.execute('DROP TRIGGER IF EXISTS stop_route_sync');
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Future<ValueNotifier<String>> start(WidgetTester t,
      {bool summary = false, bool wait = true}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(900, 2000);
    addTearDown(t.view.reset);
    await t.runAsync(seedRoutes);
    final id = ValueNotifier('A');
    addTearDown(id.dispose);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: routeView(id, summary: summary))));
    if (wait) await routeReady(t);
    return id;
  }

  testWidgets(
      'A to B to empty and back resumes the last scanned pipe including wall',
      (t) async {
    final id = await start(t);
    expect(find.textContaining('Ø88.9 × t 5.49'), findsOneWidget);
    expect(find.textContaining('CUT: 286.0 mm'), findsOneWidget);
    expect(find.text('Ucięto 1/1'), findsOneWidget);
    id.value = 'B';
    await t.pump();
    expect(find.text('ISO-42-A'), findsNothing);
    await routeReady(t);
    expect(find.text('ISO-42-B'), findsOneWidget);
    expect(find.textContaining('Ø60.325 × t 3.91'), findsOneWidget);
    expect(find.textContaining('AB-55'), findsOneWidget);
    expect(find.text('Ucięto 1/1'), findsNothing);
    id.value = 'C';
    await t.pump();
    await routeReady(t);
    expect(find.byType(Dismissible), findsNothing);
    id.value = 'A';
    await t.pump();
    await routeReady(t);
    await t.tap(find.text('Dodaj segment'));
    await routeReady(t);
    final next =
        t.widget<SegmentBuilderScreen>(find.byType(SegmentBuilderScreen));
    expect(next.currentDiameter, 88.9);
    expect(next.wallThickness, 5.49);
    for (final label in ['Koniec otwarty', 'Rura', 'Koniec otwarty']) {
      final control = find
          .ancestor(of: find.text(label), matching: find.byType(InkWell))
          .first;
      await t.ensureVisible(control);
      await t.tap(control);
      await t.pumpAndSettle();
    }
    await t.enterText(find.byType(TextField), '1250');
    await t.pump();
    await t.ensureVisible(find.text('Zapisz segment'));
    await t.tap(find.text('Zapisz segment'));
    await routeReady(t);
    expect(find.byType(SegmentBuilderScreen), findsNothing);
    for (final nextId in ['B', 'A']) {
      id.value = nextId;
      await t.pump();
      await routeReady(t);
    }
    expect(find.textContaining('CUT: 1250.0 mm'), findsOneWidget);
    expect(find.text('Ucięto 1/1'), findsOneWidget);
    await t.runAsync(() async {
      final last = (await SegmentDao().listForProject('A')).last;
      expect((last.diameterMm, last.wallThicknessMm), (88.9, 5.49));
      expect(await SegmentDao().listForProject('B'), hasLength(1));
      expect((await ProjectDao().getById('A'))!.currentDiameterMm, 88.9);
      expect((await ProjectDao().getById('B'))!.currentDiameterMm, 60.325);
      expect((await SegmentDao().listForProject('A')).map((s) => s.cutMm),
          [1000, 700 - 114, 400 - 114, 1250]);
    });
  });
  test(
      'an old read cannot replace a different last pipe even at the same timestamp',
      () async {
    await seedRoutes();
    final projects = ProjectDao();
    final p = (await projects.getById('A'))!;
    final last = (await SegmentDao().listForProject('A')).last;
    final db = await AppDatabase.get();
    await db.update('segments', {'wall_thickness_mm': 6.2},
        where: 'id=?', whereArgs: [last.id]);
    Future<void> reconcile() =>
        projects.syncRouteDiameter(p, last, 88.9, current: () => true);
    await expectLater(reconcile(), throwsA(isA<SawPlanChanged>()));
    await db.delete('segments', where: 'id=?', whereArgs: [last.id]);
    await expectLater(reconcile(), throwsA(isA<SawPlanChanged>()));
    expect((await projects.getById('A'))!.currentDiameterMm, 114.3);
  });

  testWidgets(
      'a failed diameter sync shows retry and no actions for the failed plan',
      (t) async {
    await t.runAsync(blockRouteWrite);
    addTearDown(unblockRouteWrite);
    final id = await start(t);
    expect(find.text('Wczytaj ponownie'), findsOneWidget);
    expect(find.text('Dodaj segment'), findsNothing);
    await t.runAsync(unblockRouteWrite);
    await t.tap(find.text('Wczytaj ponownie'));
    await routeReady(t);
    expect(find.textContaining('Ø88.9 × t 5.49'), findsOneWidget);
    await t.runAsync(() async {
      final p = (await ProjectDao().getById(id.value))!;
      expect(p.currentDiameterMm, 88.9);
      expect(p.updatedAt, 1);
    });
  });
  for (final summary in [true, false]) {
    testWidgets(
        'session change during the read blocks project actions and resuming another project, summary=$summary',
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
      final id = await start(t, summary: summary, wait: false);
      await t.runAsync(() => guest.signIn('fixture@example.invalid', 'test'));
      id.value = 'B';
      await t.pump();
      await routeReady(t);
      expect(find.textContaining('ISO-42'), findsNothing);
      expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
      await t.runAsync(guest.signOut);
      await t.pumpAndSettle();
      expect(find.textContaining('ISO-42'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
      'rapid reroute while SQLite is reading never mixes A header with B pipes',
      (t) async {
    final id = await start(t, wait: false);
    id.value = 'B';
    await t.pump();
    await routeReady(t);
    expect(find.text('ISO-42-B'), findsOneWidget);
    expect(find.textContaining('Ø60.325 × t 3.91'), findsOneWidget);
    await t.runAsync(() async {
      expect((await ProjectDao().getById('A'))!.currentDiameterMm, 114.3);
      expect((await ProjectDao().getById('B'))!.currentDiameterMm, 60.325);
    });
  });
  testWidgets('summary drops actions for A immediately and copies only B',
      (t) async {
    final id = await start(t, summary: true);
    expect(find.textContaining('ISO-42-A'), findsOneWidget);
    id.value = 'B';
    await t.pump();
    expect(find.byTooltip('Udostępnij / kopiuj'), findsNothing);
    await routeReady(t);
    expect(find.textContaining('ISO-42-B'), findsOneWidget);
    String? csv;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        csv = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.tap(find.byTooltip('Udostępnij / kopiuj'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kopiuj CSV'));
    await routeReady(t);
    expect(csv, contains('AB-55'));
    expect(csv, isNot(contains('88.9')));
    expect(csv, contains('60.325'));
    expect(csv, contains('3.91'));
  });
}
