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
    await tester.tap(find.byKey(const Key('iso3d-labels')));
    await tester.pump();
    expect(find.text('Etykiety wył.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('iso3d-zoom-in')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('iso3d-reset')));
    await tester.pump();
    await tester.drag(find.byKey(const Key('iso3d-canvas')), const Offset(40, 10));
    await tester.pump();
  });
}
