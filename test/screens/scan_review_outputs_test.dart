// Ekran przeglądu skanu — wyniki „wszystko" (etap 4): zakładki cięć, spoin,
// materiałów i spooli; zapis częściowy (blokada tylko swojego cięcia, z
// potwierdzeniem, co NIE zostanie zapisane); „Utwórz wpisy w dzienniku
// spoin" przez WeldJournalDao, powiązane z projektem, status Oczekuje.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';

import '../support/test_database.dart';

Widget _wrap(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: child),
    );

AiScanResult _scan({AiConfidence s2 = AiConfidence.high, String? drawing}) =>
    AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
        drawingNumber: drawing,
        lineNumber: 'DN100-CWS-1234',
        material: 'A312 TP304L',
        schedule: '10S',
      ),
      segments: [
        AiSegment(
          id: 's1',
          dimensionMm: 1500,
          rawDimension: '1500',
          toId: 'c1',
          confidence: AiConfidence.high,
        ),
        AiSegment(
          id: 's2',
          dimensionMm: 900,
          rawDimension: '900',
          fromId: 'c1',
          confidence: s2,
        ),
      ],
      components: [
        AiComponent(
          id: 'c1',
          type: 'elbow90',
          label: 'ELBOW 90 LR',
          confidence: AiConfidence.high,
        ),
      ],
      billOfMaterials: [
        AiBomItem(item: '1', description: 'PIPE', quantity: 2.3, unit: 'M',
            size: 'DN100'),
        AiBomItem(item: '2', description: 'ELBOW 90 LR', quantity: 1,
            size: 'DN100'),
      ],
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(WidgetTester tester, Widget screen) async {
  tester.view.physicalSize = const Size(1100, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_wrap(screen));
  await _settle(tester);
}

Finder _button(String text) => find
    .ancestor(
      of: find.text(text),
      matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
    )
    .first;

bool _enabled(WidgetTester tester, String text) =>
    tester.widget<ButtonStyleButton>(_button(text)).onPressed != null;

/// Taps [finder] with the database's real event loop available.
Future<void> _tapAsync(WidgetTester tester, Finder finder) async {
  await tester.runAsync(() async {
    await tester.tap(finder);
    await tester.pump();
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await _settle(tester);
}

Future<void> _drainCutList(WidgetTester tester) async {
  for (var i = 0; i < 40 && find.text('CUT LIST').evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(seconds: 3));
  }
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('zakładki: cięcia, spoiny, materiały, spoole', (tester) async {
    await _pump(tester, ScanReviewScreen(scan: _scan()));
    expect(find.text('Cięcia (2)'), findsOneWidget);
    expect(find.text('Spoiny (2)'), findsOneWidget);
    expect(find.text('Materiały'), findsOneWidget);
    expect(find.text('Spoole'), findsOneWidget);

    await tester.tap(find.text('Spoiny (2)'));
    await _settle(tester);
    expect(find.text('W-001'), findsOneWidget);
    expect(find.text('W-002'), findsOneWidget);
    expect(find.textContaining('OD 114.3 × 3.05'), findsWidgets);
    expect(_enabled(tester, 'Zapisz ze spoinami'), isTrue);

    await tester.tap(find.text('Materiały'));
    await _settle(tester);
    expect(find.textContaining('Kolano 90°'), findsOneWidget);
    expect(find.textContaining('Rura'), findsOneWidget);

    await tester.tap(find.text('Spoole'));
    await _settle(tester);
    expect(find.textContaining('nie dzieli trasy na spoole'), findsOneWidget);
  });

  testWidgets('return from welds to the omitted cut, correct and save both',
      (t) async {
    final name = 'ISO-partial-check-${DateTime.now().microsecondsSinceEpoch}';
    await _pump(t, ScanReviewScreen(scan: _scan(s2: AiConfidence.low), suggestedName: name));
    await t.tap(find.text('Spoiny (2)'));
    await _settle(t);
    await t.tap(_button('Zapisz bez spoin'));
    await _settle(t);
    await t.binding.handlePopRoute();
    await _settle(t);
    expect(find.text('W-001'), findsOneWidget);
    await t.tap(_button('Zapisz bez spoin'));
    await _settle(t);
    await t.tap(find.byKey(const Key('scan-check-excluded')));
    await _settle(t);
    expect(find.text('Poza listą cięć (1)'), findsOneWidget);
    expect(find.text('ISO 1500'), findsNothing);
    expect(find.text('Suma CUT: 1348.0 mm'), findsOneWidget);
    expect(find.text('Szkic · CUT 748.0 mm'), findsOneWidget);
    await t.tap(find.text('Spoole'));
    await t.pumpAndSettle();
    expect(find.text('Suma CUT (1 z 2) · 1348.0 mm'), findsOneWidget);
    expect(find.textContaining('NIE CIĄĆ · do sprawdzenia'), findsOneWidget);
    expect(find.textContaining('748.0 mm'), findsNothing);
    await t.tap(find.text('Cięcia (2)'));
    await t.pumpAndSettle();
    await t.tap(find.text('ISO 900'));
    await _settle(t);
    await t.enterText(find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField)), '1000');
    await t.pump();
    await t.tap(_button('Zapisz'));
    await _settle(t);
    expect(find.text('Poza listą cięć (1)'), findsNothing);
    expect(find.text('ISO 1500'), findsOneWidget);
    expect(find.text('Suma CUT: 2196.0 mm'), findsOneWidget);
    await t.tap(find.text('Spoole'));
    await t.pumpAndSettle();
    expect(find.text('Suma CUT (2 z 2) · 2196.0 mm'), findsOneWidget);
    expect(find.textContaining('NIE CIĄĆ'), findsNothing);
    await _tapAsync(t, _button('Zapisz bez spoin'));
    final cuts = await t.runAsync(() async {
      final project = (await ProjectDao().listAll()).singleWhere((p) => p.name == name);
      return SegmentDao().listForProject(project.id);
    });
    expect(cuts!.map((s) => s.cutMm), [1348, 848]);
    await _drainCutList(t);
  });

  testWidgets('missing wall on a single cut points to the exact field', (t) async {
    final scan = AiScanResult(
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(lineNumber: 'QA-LINE-100', pipeClass: 'CL150'),
      segments: [
        AiSegment(id: 's1', dn: 100, dimensionMm: 1200, fromId: 'E1',
            toId: 'E2', confidence: AiConfidence.high),
      ],
      components: [
        for (final id in ['E1', 'E2'])
          AiComponent(id: id, type: 'elbow90', label: '90° LR',
              confidence: AiConfidence.high),
      ],
    );
    await _pump(t, ScanReviewScreen(scan: scan));
    expect(find.textContaining('Odcinek 1: Odcinek 1'), findsNothing);
    expect(find.textContaining('Odcinek 1: podaj grubość ścianki'), findsWidgets);
    expect(find.textContaining('reszta zapisze się'), findsNothing);
    expect(_enabled(t, 'Zapisz projekt'), isFalse);
  });

  testWidgets('a blocked cut stays outside both spool totals', (t) async {
    final sample = _scan();
    final scan = AiScanResult(
      sizeNotation: 'DN', titleBlock: sample.titleBlock,
      components: sample.components,
      spools: [AiSpool(id: 'A'), AiSpool(id: 'B')],
      segments: [
        AiSegment(id: 's1', dimensionMm: 1500, toId: 'c1',
            confidence: AiConfidence.high, spoolId: 'A'),
        AiSegment(id: 's2', dimensionMm: 900, fromId: 'c1',
            confidence: AiConfidence.low, spoolId: 'B'),
      ],
    );
    await _pump(t, ScanReviewScreen(scan: scan));
    await t.tap(find.text('Spoole'));
    await t.pumpAndSettle();
    expect(find.text('Suma CUT (1 z 1) · 1348.0 mm'), findsOneWidget);
    expect(find.text('Suma CUT (0 z 1) · 0.0 mm'), findsOneWidget);
    expect(find.textContaining('NIE CIĄĆ · do sprawdzenia'), findsOneWidget);
    expect(find.textContaining('748.0 mm'), findsNothing);
  });

  testWidgets('niepewne cięcie nie blokuje reszty: zapis 1 z 2 po potwierdzeniu',
      (tester) async {
    final name = 'SKAN-PART-${DateTime.now().microsecondsSinceEpoch}';
    await _pump(tester,
        ScanReviewScreen(scan: _scan(s2: AiConfidence.low), suggestedName: name));
    expect(find.textContaining('Te cięcia czekają na decyzję (1)'),
        findsOneWidget);
    expect(find.text('Zapiszę 1 z 2 cięć'), findsOneWidget);
    expect(_enabled(tester, 'Zapisz projekt'), isTrue);

    await tester.tap(_button('Zapisz projekt'));
    await _settle(tester);
    expect(find.text('Niepełna lista cięć'), findsOneWidget);
    expect(find.textContaining('Pominę #'), findsOneWidget);

    await _tapAsync(tester, _button('Zapisz tylko 1 z 2'));

    final saved = await tester.runAsync(() async {
      for (var i = 0; i < 60; i++) {
        final mine = (await ProjectDao().listAll())
            .where((p) => p.name == name)
            .toList();
        if (mine.isNotEmpty) {
          final segs = await SegmentDao().listForProject(mine.first.id);
          if (segs.isNotEmpty) return (id: mine.first.id, segments: segs);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return null;
    });
    expect(saved, isNotNull, reason: 'projekt nie został zapisany');
    expect(saved!.segments, hasLength(1));
    expect(saved.segments.single.seqNo, 1);
    expect(saved.segments.single.isoMm, 1500,
        reason: 'zapisane jest pewne cięcie, niepewne czeka');
    await _drainCutList(tester);
  });

  testWidgets('ISO journal · duplicate import explicitly saves only the cuts',
      (t) async {
    const drawing = 'ISO-existing';
    final dao = WeldJournalDao();
    await t.runAsync(() async {
      for (final number in ['W-001', 'W-002']) {
        await dao.insert(WeldEntry(
            id: 'existing-$number',
            weldNo: number,
            projectName: 'other',
            pipeName: '',
            material: '',
            od: '',
            t: '',
            method: '',
            welder: '',
            date: '',
            notes: '',
            isoDrawing: drawing,
            status: WeldStatus.pending));
      }
    });
    await _pump(
        t,
        ScanReviewScreen(
            scan: _scan(drawing: drawing), suggestedName: 'existing'));
    await t.tap(find.text('Spoiny (2)'));
    await _settle(t);
    await _tapAsync(t, _button('Zapisz ze spoinami'));
    expect(find.text('Bez nowych wpisów w dzienniku'), findsOneWidget);
    expect(find.text('Już w dzienniku · W-001, W-002'), findsOneWidget);
    await _tapAsync(t, _button('Zapisz tylko projekt'));
    await _drainCutList(t);
    final project = await t.runAsync(() async => (await ProjectDao().listAll())
        .singleWhere((p) => p.name == 'existing'));
    final parts =
        await t.runAsync(() => SegmentDao().listForProject(project!.id));
    expect(parts!.map((s) => s.cutMm), [1348, 748]);
    final entries = await t.runAsync(() async =>
        (await dao.listAll()).where((e) => e.isoDrawing == drawing).toList());
    expect(entries!.map((e) => e.id), ['existing-W-001', 'existing-W-002']);
    expect(entries.every((e) => e.projectId == null), isTrue);
  });

  for (final failure in ['audit', 'duplicate', 'removed']) {
    testWidgets('ISO journal transaction · $failure', (t) async {
      final name = 'QA-$failure';
      final drawing = 'ISO-$name';
      final db = (await t.runAsync(AppDatabase.get))!;
      final dao = WeldJournalDao();
      final other = WeldEntry(
          id: 'other-$failure',
          weldNo: ' w-002 ',
          projectName: 'other',
          pipeName: '',
          material: '',
          od: '',
          t: '',
          method: '',
          welder: '',
          date: '',
          notes: '',
          isoDrawing: ' ${drawing.toLowerCase()} ',
          status: WeldStatus.pending);
      if (failure == 'removed') await t.runAsync(() => dao.insert(other));
      await _pump(t,
          ScanReviewScreen(scan: _scan(drawing: drawing), suggestedName: name));
      await t.tap(find.text('Spoiny (2)'));
      await _settle(t);
      final submit = _button('Zapisz ze spoinami');
      final save = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Zapisz'));
      await _tapAsync(t, submit);
      expect(find.text('Zapisać projekt?'), findsOneWidget);
      await t.runAsync(() async {
        if (failure == 'audit') {
          await db.execute(
              "CREATE TEMP TRIGGER fail_iso_history BEFORE INSERT ON weld_journal_history WHEN NEW.new_value = 'W-002' BEGIN SELECT RAISE(ABORT, 'test second history failed'); END");
        } else if (failure == 'duplicate') {
          await dao.insert(other);
        } else {
          await db.update('weld_journal', {'deleted_at': 1},
              where: 'id=?', whereArgs: [other.id]);
        }
      });
      try {
        await _tapAsync(t, save);
        await flushTestDatabase(t);
        await _settle(t);
        final made = await t.runAsync(
            () => db.query('projects', where: 'name=?', whereArgs: [name]));
        expect(made, isEmpty,
            reason: 'Project, cuts, welds and audit rows must commit together');
        final rows = await t.runAsync(() => db
            .query('weld_journal', where: 'project_name=?', whereArgs: [name]));
        expect(rows, isEmpty);
        final orphans = await t.runAsync(() async => [
              ...await db.rawQuery(
                  'SELECT s.id FROM segments s LEFT JOIN projects p ON p.id=s.project_id WHERE p.id IS NULL'),
              ...await db.rawQuery(
                  'SELECT h.id FROM weld_journal_history h LEFT JOIN weld_journal w ON w.id=h.weld_id WHERE w.id IS NULL'),
            ]);
        expect(orphans, isEmpty);
        expect(
            find.textContaining(failure == 'audit'
                ? 'Nie zapisano projektu'
                : 'Dziennik zmienił się'),
            findsOneWidget);
        expect(_enabled(t, 'Zapisz ze spoinami'), isTrue);
      } finally {
        if (failure == 'audit') {
          await t.runAsync(
              () => db.execute('DROP TRIGGER IF EXISTS fail_iso_history'));
        }
      }
      await _tapAsync(t, submit);
      final count = failure == 'duplicate' ? 1 : 2;
      expect(find.textContaining('Dziennik spoin: $count '), findsOneWidget);
      if (failure == 'duplicate') {
        expect(find.textContaining('Już w dzienniku · W-002'), findsOneWidget);
      }
      await _tapAsync(t, save);
      await _drainCutList(t);
      final project = await t.runAsync(() async =>
          (await ProjectDao().listAll()).singleWhere((p) => p.name == name));
      final parts =
          await t.runAsync(() => SegmentDao().listForProject(project!.id));
      expect(parts!.map((s) => s.cutMm), [1348, 748]);
      final entries = await t.runAsync(() async => (await dao.listAll())
          .where((e) => e.projectId == project!.id)
          .toList());
      expect(entries, hasLength(count));
      for (final entry in entries!) {
        final log = await t.runAsync(() => dao.history(entry.id));
        expect(log!.single.action, 'CREATE');
        expect(log.single.newValue, entry.weldNo);
      }
      if (failure == 'duplicate') {
        final existing = await t.runAsync(() => dao.getById(other.id));
        expect(existing!.projectId, isNull);
      }
    });
  }

  testWidgets('„Zapisz ze spoinami": projekt + wpisy Oczekuje',
      (tester) async {
    final name = 'SKAN-WELD-${DateTime.now().microsecondsSinceEpoch}';
    final drawing = 'ISO-$name';
    await _pump(
        tester, ScanReviewScreen(scan: _scan(drawing: drawing), suggestedName: name));
    await tester.tap(find.text('Spoiny (2)'));
    await _settle(tester);

    await _tapAsync(tester, _button('Zapisz ze spoinami'));
    expect(find.text('Zapisać projekt?'), findsOneWidget);
    expect(find.textContaining('Dziennik spoin: 2 (Oczekuje)'),
        findsOneWidget);

    await _tapAsync(
        tester,
        find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, 'Zapisz')));

    final entries = await tester.runAsync(() async {
      for (var i = 0; i < 60; i++) {
        final mine = (await WeldJournalDao().listAll())
            .where((e) => e.isoDrawing == drawing)
            .toList();
        if (mine.length == 2) return mine;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return null;
    });
    expect(entries, isNotNull, reason: 'wpisy dziennika nie powstały');
    final project = await tester.runAsync(() async =>
        (await ProjectDao().listAll()).singleWhere((p) => p.name == name));
    for (final e in entries!) {
      expect(e.status, WeldStatus.pending);
      expect(e.projectId, project!.id);
      expect(e.projectName, name);
      expect(e.od, '114.3');
    }
    expect(entries.map((e) => e.weldNo).toSet(), {'W-001', 'W-002'});
    await _drainCutList(tester);
  });

  testWidgets(
      'v22: skan → zapis → linia / ISO / rewizja / klasa w projekcie, '
      'oznaczenia i spoole w segmentach', (tester) async {
    final name = 'SKAN-ID-${DateTime.now().microsecondsSinceEpoch}';
    final scan = AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
        drawingNumber: 'ISO-$name',
        revision: 'B',
        lineNumber: 'DN100-CWS-1234',
        pipeClass: 'A1B',
        material: 'A312 TP304L',
        schedule: '10S',
      ),
      segments: [
        AiSegment(
          id: 's1',
          dimensionMm: 1500,
          rawDimension: '1500',
          toId: 'c1',
          spoolId: 'SP2',
          confidence: AiConfidence.high,
        ),
        AiSegment(
          id: 's2',
          dimensionMm: 900,
          rawDimension: '900',
          fromId: 'c1',
          spoolId: 'SP2',
          confidence: AiConfidence.high,
        ),
      ],
      components: [
        AiComponent(
          id: 'c1',
          type: 'elbow90',
          label: 'ELBOW 90 LR',
          confidence: AiConfidence.high,
        ),
      ],
      spools: [AiSpool(id: 'SP2', label: 'SP02')],
    );
    await _pump(tester, ScanReviewScreen(scan: scan, suggestedName: name));

    // Folded to one line, prefilled from the title block.
    expect(
        find.text('Linia: DN100-CWS-1234 · ISO: ISO-$name rew. B · '
            'Klasa: A1B'),
        findsOneWidget);
    // The fitter adds the client, which no title block carries.
    await tester.tap(find.text('Identyfikacja z rysunku'));
    await _settle(tester);
    await tester.enterText(
        find.byWidgetPredicate((w) =>
            w is TextField && w.decoration?.labelText == 'Klient'),
        'Orlen');
    await _settle(tester);

    await _tapAsync(tester, _button('Zapisz projekt'));

    final saved = await tester.runAsync(() async {
      for (var i = 0; i < 60; i++) {
        final mine = (await ProjectDao().listAll())
            .where((p) => p.name == name)
            .toList();
        if (mine.isNotEmpty) {
          final segs = await SegmentDao().listForProject(mine.first.id);
          if (segs.length == 2) return (project: mine.first, segments: segs);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return null;
    });
    expect(saved, isNotNull, reason: 'projekt nie został zapisany');
    final p = saved!.project;
    expect(p.lineNo, 'DN100-CWS-1234');
    expect(p.isoNo, 'ISO-$name');
    expect(p.isoRev, 'B');
    expect(p.spec, 'A1B');
    expect(p.client, 'Orlen');
    expect(saved.segments.map((s) => s.label), ['SP02/1', 'SP02/2']);
    expect(saved.segments.map((s) => s.spoolId), ['SP02', 'SP02']);
    await _drainCutList(tester);
  });
}
