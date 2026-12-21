import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/screens/cut_list_summary_screen.dart';
import 'package:cut_list_app/screens/pipe_cut_optimizer_screen.dart';

import '../support/test_database.dart';

Map<String, Object?> _seg(String projectId, int seq, double cutMm,
        {double d = 114.3, double w = 6.02}) =>
    {
      'id': '$projectId-s$seq',
      'project_id': projectId,
      'seq_no': seq,
      'diameter_mm': d,
      'wall_thickness_mm': w,
      'start_kind': 'logical',
      'start_library_id': null,
      'start_value_mm': 0.0,
      'end_kind': 'logical',
      'end_library_id': null,
      'end_value_mm': 0.0,
      'iso_ref': 'FACE',
      'iso_expr': cutMm.toStringAsFixed(0),
      'iso_mm': cutMm,
      'cut_mm': cutMm,
      'created_at': 0,
      'updated_at': 0,
    };

Project _project(String id, {double stock = 6000, double kerf = 3}) => Project(
      id: id,
      name: 'Rozkrój QA',
      materialGroup: 'SS',
      diameterMm: 114.3,
      wallThicknessMm: 6.02,
      currentDiameterMm: 114.3,
      stockLengthMm: stock,
      sawKerfMm: kerf,
      gapMm: 0,
      createdAt: 0,
      updatedAt: 0,
    );

Widget _wrap(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: child),
    );

Future<void> _settle(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 60 && !done(); i++) {
    await flushTestDatabase(tester);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  useTestDatabase();

  testWidgets('lista cięć otwiera optymalizator rozkroju', (tester) async {
    const pid = 'opt-from-cutlist';
    await tester.runAsync(() async {
      await ProjectDao().insert(_project(pid));
      await SegmentDao().insert(_seg(pid, 1, 3293));
      await SegmentDao().insert(_seg(pid, 2, 2500));
      await SegmentDao().insert(_seg(pid, 3, 1200));
    });
    await tester.pumpWidget(_wrap(const CutListSummaryScreen(projectId: pid)));
    await _settle(
        tester, () => find.byKey(const ValueKey('cut-list-pipe-optimizer')).evaluate().isNotEmpty);
    expect(find.text('Optymalizator rozkroju'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cut-list-pipe-optimizer')));
    await _settle(tester,
        () => find.byKey(const ValueKey('pipe-cut-summary')).evaluate().isNotEmpty);
    expect(find.text('Optymalizator rozkroju'), findsWidgets);
    expect(find.byKey(const ValueKey('pipe-cut-summary')), findsOneWidget);
    expect(find.textContaining('2 szt.'), findsOneWidget);
  });

  testWidgets('odcinek dłuższy niż sztanga pokazuje błąd po polsku',
      (tester) async {
    const pid = 'opt-oversize';
    await tester.runAsync(() async {
      await ProjectDao().insert(_project(pid));
      await SegmentDao().insert(_seg(pid, 1, 7000));
    });
    await tester.pumpWidget(_wrap(const PipeCutOptimizerScreen(projectId: pid)));
    await _settle(
        tester, () => find.byKey(const ValueKey('pipe-cut-error')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('pipe-cut-error')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pipe-cut-error')),
        matching: find.textContaining('dłuższe niż sztanga'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pipe-cut-error')),
        matching: find.textContaining('S01'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('przełączenie na 12 m przelicza liczbę sztang', (tester) async {
    const pid = 'opt-12m';
    await tester.runAsync(() async {
      await ProjectDao().insert(_project(pid));
      await SegmentDao().insert(_seg(pid, 1, 4000));
      await SegmentDao().insert(_seg(pid, 2, 4000));
      await SegmentDao().insert(_seg(pid, 3, 3500));
    });
    await tester.pumpWidget(_wrap(const PipeCutOptimizerScreen(projectId: pid)));
    await _settle(tester,
        () => find.byKey(const ValueKey('pipe-cut-summary')).evaluate().isNotEmpty);
    expect(find.textContaining('3 szt.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pipe-cut-stock-12m')));
    await tester.pump();
    expect(find.textContaining('1 szt.'), findsOneWidget);
  });
}
