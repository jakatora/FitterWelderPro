// Real-screen previews, excluded from the default suite.
// flutter test test_screenshots/pipe_cut_optimizer_shots_test.dart --update-goldens
// Optionally set --dart-define=PIPE_CUT_PREVIEW_DIR=<output directory>.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/screens/cut_list_summary_screen.dart';
import 'package:cut_list_app/screens/pipe_cut_optimizer_screen.dart';
import 'package:cut_list_app/theme/app_theme.dart';

import '../test/support/test_database.dart';

Map<String, Object?> _seg(String projectId, int seq, double cutMm) => {
      'id': '$projectId-s$seq',
      'project_id': projectId,
      'seq_no': seq,
      'diameter_mm': 114.3,
      'wall_thickness_mm': 6.02,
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

Project _project(String id) => Project(
      id: id,
      name: 'Linia CW-42',
      materialGroup: 'SS',
      diameterMm: 114.3,
      wallThicknessMm: 6.02,
      currentDiameterMm: 114.3,
      stockLengthMm: 6000,
      sawKerfMm: 3,
      gapMm: 0,
      createdAt: 0,
      updatedAt: 0,
    );

ThemeData _previewTheme() {
  final theme = buildAppTheme();
  return theme.copyWith(
    appBarTheme: theme.appBarTheme.copyWith(
      titleTextStyle:
          theme.appBarTheme.titleTextStyle?.copyWith(fontFamily: 'Roboto'),
    ),
  );
}

Widget _app(Widget home) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _previewTheme(),
        home: home,
      ),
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

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final manifest =
        json.decode(await rootBundle.loadString('FontManifest.json'))
            as List<dynamic>;
    for (final entry in manifest.cast<Map<String, dynamic>>()) {
      final loader = FontLoader(entry['family'] as String);
      for (final font
          in (entry['fonts'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        loader.addFont(rootBundle.load(font['asset'] as String));
      }
      await loader.load();
    }
    for (final family in ['Roboto', '']) {
      await (FontLoader(family)
            ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf')))
          .load();
    }
  });

  final dest = Directory(const String.fromEnvironment('PIPE_CUT_PREVIEW_DIR',
          defaultValue: '/opt/cursor/artifacts'))
      .absolute
      .uri;

  testWidgets('cut list optimizer button', (tester) async {
    tester.view.physicalSize = const Size(1125, 2436);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    const pid = 'shot-cutlist';
    await tester.runAsync(() async {
      await ProjectDao().insert(_project(pid));
      await SegmentDao().insert(_seg(pid, 1, 3293));
      await SegmentDao().insert(_seg(pid, 2, 2500));
      await SegmentDao().insert(_seg(pid, 3, 1200));
    });
    await tester.pumpWidget(_app(const CutListSummaryScreen(projectId: pid)));
    await _settle(
        tester,
        () => find
            .byKey(const ValueKey('cut-list-pipe-optimizer'))
            .evaluate()
            .isNotEmpty);
    await tester.ensureVisible(
        find.byKey(const ValueKey('cut-list-pipe-optimizer')));
    await tester.pump();
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile(dest.resolve('pipe_cut_cutlist_button.png')));
  });

  testWidgets('optimizer plan 6 m', (tester) async {
    tester.view.physicalSize = const Size(1125, 2436);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    const pid = 'shot-plan';
    await tester.runAsync(() async {
      await ProjectDao().insert(_project(pid));
      await SegmentDao().insert(_seg(pid, 1, 3293));
      await SegmentDao().insert(_seg(pid, 2, 2500));
      await SegmentDao().insert(_seg(pid, 3, 1200));
    });
    await tester.pumpWidget(_app(const PipeCutOptimizerScreen(projectId: pid)));
    await _settle(
        tester,
        () => find
            .byKey(const ValueKey('pipe-cut-summary'))
            .evaluate()
            .isNotEmpty);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile(dest.resolve('pipe_cut_plan_6m.png')));
  });

  testWidgets('optimizer oversize error', (tester) async {
    tester.view.physicalSize = const Size(1125, 2436);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    const pid = 'shot-oversize';
    await tester.runAsync(() async {
      await ProjectDao().insert(_project(pid));
      await SegmentDao().insert(_seg(pid, 1, 7000));
    });
    await tester.pumpWidget(_app(const PipeCutOptimizerScreen(projectId: pid)));
    await _settle(tester,
        () => find.byKey(const ValueKey('pipe-cut-error')).evaluate().isNotEmpty);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile(dest.resolve('pipe_cut_oversize_error.png')));
  });
}
