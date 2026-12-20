import 'package:cut_list_app/domain/iso3d/orbit_camera.dart';
import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso3d_preview_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const scene = PipeScene(
    title: 'DN100',
    frame: PipeSceneFrame.geographic,
    warnings: [],
    fittings: [],
    runs: [
      PipeSceneRun(
        id: 's1',
        label: 'R1',
        start: PipeSceneVec(0, 0, 0),
        end: PipeSceneVec(1200, 0, 0),
        lengthMm: 1200,
        cutMm: 890,
        directionLabel: 'E',
        odMm: 114.3,
        dn: 100,
      ),
    ],
  );

  testWidgets('podgląd 3D ma reset, zoom i etykietę CUT', (tester) async {
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: Iso3dPreviewScreen(scene: scene)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Podgląd 3D rurociągu'), findsOneWidget);
    expect(find.byKey(const Key('iso3d-reset')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-canvas')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-labels')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-view-iso')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-view-plan')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-view-front')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-view-side')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-theme')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-summary')), findsOneWidget);
    expect(find.textContaining('ISO 1200'), findsWidgets);
    expect(find.textContaining('CUT 890'), findsWidgets);
    await tester.tap(find.byKey(const Key('iso3d-labels')));
    await tester.pump();
    expect(find.text('Etykiety wył.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('iso3d-zoom-in')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('iso3d-reset')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('iso3d-view-plan')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('iso3d-view-front')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('iso3d-view-side')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('iso3d-view-iso')));
    await tester.pump();
    expect(find.byKey(const Key('iso3d-spool-filter')), findsNothing);
    expect(find.text('Jasne tło'), findsOneWidget);
    await tester.tap(find.byKey(const Key('iso3d-theme')));
    await tester.pump();
    expect(find.text('Ciemne tło'), findsOneWidget);
    await tester.drag(
        find.byKey(const Key('iso3d-canvas')), const Offset(40, 10));
    await tester.pump();
  });

  testWidgets('kliknięcie odcinka pokazuje kartę, tło odznacza wybór',
      (tester) async {
    const withValve = PipeScene(
      title: 'DN100',
      frame: PipeSceneFrame.geographic,
      warnings: [],
      fittings: [
        PipeSceneFitting(
          id: 'gv',
          kind: PipeSceneFittingKind.gateValve,
          at: PipeSceneVec(1200, 0, 0),
          label: 'GV-1',
          dn: 100,
          incoming: PipeSceneVec.east,
        ),
      ],
      runs: [
        PipeSceneRun(
          id: 's1',
          label: 'R1',
          start: PipeSceneVec(0, 0, 0),
          end: PipeSceneVec(1200, 0, 0),
          lengthMm: 1200,
          cutMm: 890,
          directionLabel: 'E',
          odMm: 114.3,
          dn: 100,
        ),
      ],
    );
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: Iso3dPreviewScreen(scene: withValve)),
    ));
    await tester.pumpAndSettle();

    Future<void> tapScene(PipeSceneVec point) async {
      final canvas = tester.getRect(find.byKey(const Key('iso3d-canvas')));
      final projected = OrbitCamera.fit(withValve).project(point, canvas.size)!;
      await tester.tapAt(canvas.topLeft + projected.screen);
      await tester.pump();
    }

    await tapScene(withValve.runs.single.mid);
    expect(find.byKey(const Key('iso3d-selection')), findsOneWidget);
    expect(find.textContaining('R1'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const Key('iso3d-selection')),
        matching: find.textContaining('ISO 1200'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('iso3d-selection')),
        matching: find.textContaining('CUT 890.0'),
      ),
      findsOneWidget,
    );

    await tapScene(withValve.fittings.single.at);
    expect(find.textContaining('Zasuwa'), findsOneWidget);
    expect(find.textContaining('GV-1'), findsOneWidget);

    final canvas = tester.getRect(find.byKey(const Key('iso3d-canvas')));
    await tester.tapAt(canvas.topLeft + const Offset(12, 12));
    await tester.pump();
    expect(find.byKey(const Key('iso3d-selection')), findsNothing);
    expect(find.byKey(const Key('iso3d-labels')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-reset')), findsOneWidget);
  });

  testWidgets('filtr spoola SP-01 podświetla wybór i zmienia podsumowanie',
      (tester) async {
    const split = PipeScene(
      title: 'Spool',
      frame: PipeSceneFrame.geographic,
      warnings: [],
      shopWeldCount: 2,
      fieldWeldCount: 1,
      spoolShopWeldCount: {'SP-01': 2, 'SP-02': 0},
      spoolFieldWeldCount: {'SP-01': 0, 'SP-02': 1},
      fittings: [
        PipeSceneFitting(
          id: 'brk',
          kind: PipeSceneFittingKind.spoolBreak,
          at: PipeSceneVec(1200, 0, 0),
          spoolId: 'SP-01',
          spoolIds: ['SP-01', 'SP-02'],
        ),
      ],
      runs: [
        PipeSceneRun(
          id: 's1',
          label: 'R1',
          start: PipeSceneVec(0, 0, 0),
          end: PipeSceneVec(1200, 0, 0),
          lengthMm: 1200,
          cutMm: 890,
          directionLabel: 'E',
          odMm: 114.3,
          dn: 100,
          spoolId: 'SP-01',
        ),
        PipeSceneRun(
          id: 's2',
          label: 'R2',
          start: PipeSceneVec(1200, 0, 0),
          end: PipeSceneVec(1200, 800, 0),
          lengthMm: 800,
          cutMm: 640,
          directionLabel: 'N',
          odMm: 114.3,
          dn: 100,
          spoolId: 'SP-02',
        ),
      ],
    );
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: Iso3dPreviewScreen(scene: split)),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('iso3d-spool-filter')), findsOneWidget);
    expect(find.byKey(const Key('iso3d-spool-all')), findsOneWidget);
    expect(find.textContaining('ISO 2000'), findsWidgets);
    await tester.tap(find.byKey(const Key('iso3d-spool-SP-01')));
    await tester.pump();
    expect(find.text('SP-01'), findsWidgets);
    expect(find.textContaining('ISO 1200'), findsWidgets);
    expect(find.textContaining('CUT 890'), findsWidgets);
    expect(find.textContaining('BW 2'), findsWidgets);
    expect(find.textContaining('FW 0'), findsWidgets);
    await tester.tap(find.byKey(const Key('iso3d-spool-SP-02')));
    await tester.pump();
    expect(find.textContaining('ISO 800'), findsWidgets);
    expect(find.textContaining('FW 1'), findsWidgets);
  });
}
