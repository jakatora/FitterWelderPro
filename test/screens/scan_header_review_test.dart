import 'dart:async';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'scan_photo_comparison_test.dart' show keyOf, hit;
import '../support/test_database.dart';

AiScanResult headerSample(
    {String? second = '10"',
    double? secondMm = 254,
    String first = '800',
    double? firstMm = 800,
    bool three = false,
    bool reversed = false,
    bool collision = false,
    bool open = false}) {
  final ends = open ? [null, null] : ['E1', 'E2'];
  return AiScanResult(
      schemaVersion: 2,
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
          lineNumber: 'DN100-P-105', material: 'A312 TP304L', schedule: '10S'),
      segments: [
        AiSegment(
            id: 'A',
            fromId: 'O1',
            toId: ends.first,
            rawDimension: first,
            dimensionMm: firstMm,
            confidence: AiConfidence.high),
        AiSegment(
            id: 'B',
            fromId: three ? 'O2' : ends.last,
            toId: 'O1',
            rawDimension: second,
            dimensionMm: secondMm,
            confidence: AiConfidence.high),
        if (three)
          AiSegment(
              id: 'C',
              fromId: 'O2',
              toId: ends.last,
              rawDimension: '450',
              dimensionMm: 450,
              confidence: AiConfidence.high),
        if (collision)
          AiSegment(
              id: 'A+B',
              rawDimension: '765',
              dimensionMm: 765,
              confidence: AiConfidence.high),
      ],
      components: [
        for (final n in (three ? (reversed ? [2, 1] : [1, 2]) : [1]))
          AiComponent(
              id: 'O$n',
              type: 'weldolet',
              runIds: n == 1 ? ['A', 'B'] : ['B', 'C'],
              confidence: AiConfidence.high),
        if (!open)
          for (final id in ['E1', 'E2'])
            AiComponent(
                id: id,
                type: 'elbow90',
                label: 'ELBOW 90 LR',
                confidence: AiConfidence.high),
      ]);
}

void main() {
  useTestDatabase();
  testWidgets('a queued save cannot switch from guest to another account',
      (t) async {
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
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: headerSample(three: true),
                suggestedName: 'PENDING-ISO'))));
    await t.pumpAndSettle();
    late Completer<void> pending;
    late Future<void> unlock;
    await t.runAsync(() async {
      pending = Completer<void>();
      final locked = Completer<void>();
      final db = await AppDatabase.get();
      unlock = db.transaction((_) async {
        locked.complete();
        await pending.future.timeout(const Duration(seconds: 8));
      });
      await locked.future.timeout(const Duration(seconds: 5));
    });
    try {
      await t.runAsync(() async {
        await t.tap(find.text('Zapisz projekt'));
      });
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await t.runAsync(() async {
        await guest.signIn('fixture', 'fixture');
      });
      await t.pump();
      expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
    } finally {
      await t.runAsync(() async {
        pending.complete();
        await unlock.timeout(const Duration(seconds: 5));
      });
    }
    for (var i = 0; i < 5; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Lista cięć'), findsNothing);
    expect(find.textContaining('PENDING-ISO'), findsNothing);
    final rows = await t.runAsync(() async => (await AppDatabase.get())
        .query('projects', where: 'name = ?', whereArgs: ['PENDING-ISO']));
    expect(rows, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'check a middle span and change both open outer ends, save one cut',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2200);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ScanReviewScreen(
                scan: headerSample(three: true, open: true, secondMm: 250),
                suggestedName: 'OLET-QA'))));
    await t.pumpAndSettle();
    final edit = keyOf('scan-iso-A+B+C');
    await hit(t, edit);
    expect(find.text('Sprawdź wymiar'), findsOneWidget);
    expect(find.text('Rysunek 10" · odczyt 250 mm'), findsOneWidget);
    await hit(t, keyOf('scan-span-B'));
    await hit(t, find.text('Anuluj'));
    await hit(t, edit);
    expect(find.text('Sprawdź wymiar'), findsOneWidget);
    await hit(t, keyOf('scan-span-B'));
    expect(find.text('ISO 254 mm'), findsOneWidget);
    await hit(t, keyOf('scan-save-dimension'));
    expect(find.text('CUT 1504.0 mm'), findsOneWidget);
    for (final side in ['start', 'end']) {
      await hit(t, keyOf('scan-end-A+B+C-$side'));
      await hit(t, find.text('Kolano 90°').last);
      expect(find.text(side == 'start' ? 'CUT 1352.0 mm' : 'CUT 1200.0 mm'),
          findsOneWidget);
    }
    await hit(t, edit);
    expect(find.text('Potwierdzono'), findsOneWidget);
    await hit(t, find.text('Anuluj'));
    await t.runAsync(() async {
      await t.tap(find.text('Zapisz projekt'));
    });
    for (int i = 0; i < 30; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 100));
      if (find.text('Lista cięć').evaluate().isNotEmpty) break;
    }
    final saved = await t.runAsync(() async {
      final project = (await ProjectDao().listAll())
          .singleWhere((p) => p.name == 'OLET-QA');
      return (await SegmentDao().listForProject(project.id)).single;
    });
    expect(saved!.isoExpr, '800+254+450');
    expect(saved.isoMm, 1504);
    expect(saved.startValueMm, 152);
    expect(saved.endValueMm, 152);
    expect(saved.cutMm, 1200);
    for (int i = 0; i < 5; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 100));
    }
  });
  test('convert each ISO dimension before adding and deduct only outer welds',
      () {
    for (final mm in <double?>[254, null]) {
      final plan = planFromScan(headerSample(secondMm: mm), gapMm: 1.5);
      final header = plan.segments.single;
      expect(header.isoMm, 1054);
      expect(header.isoExpr, '800+254');
      expect(header.cutMm, 747, reason: '800 + 10 × 25.4 − 2 × (152 + 1.5)');
      expect(plan.gaps, isEmpty);
    }
  });
  test('two wrong readings cannot cancel one another on a shared pipe', () {
    final plan = planFromScan(headerSample(firstMm: 850, secondMm: 204));
    expect(plan.canSave, isFalse);
    expect(
        plan
            .gapsFor('A+B')
            .where((g) => g.code == ScanIssueCode.dimensionTextMismatch),
        hasLength(2));
  });
  test('one invalid part blocks the whole header', () {
    for (final mm in [0.0, -100.0, double.nan]) {
      final plan = planFromScan(headerSample(secondMm: mm, second: null));
      expect(plan.canSave, isFalse);
      expect(plan.segments.single.cutMm, isNull);
    }
  });
  test('multiple takeoffs preserve the order of the original dimensions', () {
    for (final reversed in [true, false]) {
      final plan = planFromScan(headerSample(three: true, reversed: reversed),
          gapMm: 1.5);
      final header = plan.segments.single;
      expect(header.sourceParts, ['A', 'B', 'C']);
      expect(header.start.componentId, 'E1');
      expect(header.end.componentId, 'E2');
      expect(header.isoMm, 1504);
      expect(header.cutMm, 1197);
      expect(plan.gaps, isEmpty);
    }
  });
  test('conflicting header sizes require a deliberate selection', () {
    final base = headerSample(three: true);
    final scan = base.copyWith(segments: [
      base.segments[0].copyWith(dn: 100),
      base.segments[1].copyWith(dn: 80),
      base.segments[2],
    ]);
    final before = planFromScan(scan);
    expect(before.gapsFor('A+B+C').single.code, ScanIssueCode.diameterConflict);
    final after = planFromScan(scan,
        fitter: const ScanFitterInput(segmentDn: {'A+B+C': 100}));
    expect(after.gaps, isEmpty);
    expect(after.segments.single.dn, 100);
  });
  test('read feet, mixed fractions and metric spans independently', () {
    final plan = planFromScan(
        headerSample(
            second: "1'-2 1/2\"",
            secondMm: null,
            first: '1 250 mm',
            firstMm: null),
        gapMm: 2);
    expect(plan.segments.single.isoMm, closeTo(1618.3, .00001));
    expect(plan.segments.single.cutMm, closeTo(1310.3, .00001));
    expect(plan.gaps, isEmpty);
  });
  test('an existing A+B is separate from merged A and B', () {
    final plan = planFromScan(headerSample(collision: true));
    expect(plan.segments.map((s) => s.sourceId).toSet(), hasLength(2));
    expect(plan.segments.singleWhere((s) => s.sourceId == 'A+B').sourceParts,
        ['A+B']);
  });
}
