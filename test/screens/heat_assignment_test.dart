import 'package:flutter/material.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/domain/iso_notebook/sketch_to_project.dart';
import 'package:cut_list_app/screens/project_components_screen.dart';
import 'package:cut_list_app/database/component_heat_dao.dart';
import 'package:cut_list_app/models/component_heat.dart';
import 'package:cut_list_app/services/heat_traceability.dart';
import 'package:cut_list_app/services/iso_sketch_project_writer.dart';
import '../domain/iso_notebook/sketch_fakes.dart';
import '../support/test_database.dart';

const settings = SketchProjectSettings(
  name: 'ISO 01',
  materialGroup: 'CS',
  dn: 100,
  schedule: '40',
  diameterMm: 114.3,
  wallThicknessMm: 6.02,
  stockLengthMm: 6000,
  sawKerfMm: 1,
);
const a = Offset.zero,
    b = Offset(160, 0),
    c = Offset(240, 128),
    d = Offset(320, 0);
Comp elbow(Offset p) => Comp(p, 'elbow90', dn: 100, cteMm: 152);

Future<String> saveIso(List<Pipe> pipes, List<Comp> fittings) async {
  final plan =
      planProjectFromSketch(pipes: pipes, components: fittings, gapMm: 3);
  expect(plan.skipped, isEmpty);
  return createProjectFromSketch(plan, settings);
}

void main() {
  useTestDatabase();
  testWidgets(
      'review detached heat, cancel, then attach once to all legs of a tee',
      (t) async {
    final id = await t.runAsync(() => saveIso([
          Pipe(a, b, Dim('7310')),
          Pipe(b, d, Dim('2000')),
          Pipe(c, b, Dim('2000'))
        ], [
          elbow(a),
          Comp(b, 'tee', dn: 100, cteMm: 105),
          elbow(c),
          elbow(d)
        ]));
    final heatId = await t.runAsync(() async {
      final rows = await SegmentDao().listForProject(id!);
      final source = rows.last;
      final h = await ComponentHeatDao().add(
          projectId: id,
          segmentId: source.id,
          side: TraceSide.pipe,
          heatNo: 'T-312',
          note: 'EN 10204 3.1');
      await SegmentDao().update({'id': source.id, 'wall_thickness_mm': 7.0});
      return h;
    });
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(1.5)),
                child: child!),
            home: ProjectComponentsScreen(projectId: id!))));
    for (var i = 0;
        i < 80 && find.byKey(ValueKey('assign-$heatId')).evaluate().isEmpty;
        i++) {
      await flushTestDatabase(t);
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 60));
    }
    await t.pumpAndSettle();
    expect(find.byKey(ValueKey('assign-$heatId')), findsOneWidget);
    Future<void> tap(Finder f) async {
      // A split pipe now has one row per physical piece. Scroll the
      // lazy picker to build a tee beyond its first viewport.
      if (f.evaluate().isEmpty) {
        await t.scrollUntilVisible(f, 140, scrollable: find.descendant(
            of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first);
      }
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    final assign = find.byKey(ValueKey('assign-$heatId'));
    final tee = find.textContaining('Tee');
    await tap(assign);
    final inSheet =
        find.descendant(of: find.byType(BottomSheet), matching: tee);
    await tap(inSheet);
    await tap(find.text('Cancel'));
    expect(assign, findsOneWidget);
    await tap(assign);
    await tap(inSheet);
    await tap(find.descendant(
        of: find.byType(FilledButton), matching: find.text('Assign')));
    for (var i = 0; i < 80 && assign.evaluate().isNotEmpty; i++) {
      await flushTestDatabase(t);
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 60));
    }
    await t.pumpAndSettle();
    expect(assign, findsNothing);
    await t.ensureVisible(tee);
    await t.pumpAndSettle();
    await t.runAsync(() async {
      final rows = await SegmentDao().listForProject(id);
      final trace = await loadHeatTrace(id, rows);
      expect(trace.index.unplaced(trace.points), isEmpty);
      expect(trace.report(english: true).single.heats, 'T-312');
      for (final s in rows) {
        final h = trace.bySegment[s.id]!;
        expect([...h.start, ...h.end], ['T-312']);
        expect(h.pipe, isEmpty);
      }
      expect((await ComponentHeatDao().listForProject(id)).single.note,
          'EN 10204 3.1');
    });
    expect(t.takeException(), isNull);
  });
}
