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
}
