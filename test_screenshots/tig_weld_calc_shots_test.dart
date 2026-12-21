// Zrzuty kalkulatora przedmuchu / energii / preheat.
// flutter test test_screenshots/tig_weld_calc_shots_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cut_list_app/features/tig_weld_calc/tig_weld_calc_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/support/workshop_fonts.dart';

const _out = '/opt/cursor/artifacts';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot-root')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/$name.png').writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  setUpAll(() async {
    await loadWorkshopFonts();
    await Directory(_out).create(recursive: true);
  });

  Future<void> pump(WidgetTester tester, {ThemeData? theme}) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme ?? buildAppTheme(),
        home: const RepaintBoundary(
          key: ValueKey('shot-root'),
          child: TigWeldCalcPage(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('zrzuty zakładek kalkulatora', (tester) async {
    await pump(tester);
    await _shot(tester, 'tig_purge_default');

    await tester.enterText(find.byKey(const ValueKey('tig-e90')), '2');
    await tester.enterText(find.byKey(const ValueKey('tig-o2')), '80');
    await tester.pumpAndSettle();
    await _shot(tester, 'tig_purge_elbows_o2');

    await tester.tap(find.text('Energia kJ/mm'));
    await tester.pumpAndSettle();
    await _shot(tester, 'tig_heat_input');

    await tester.enterText(find.byKey(const ValueKey('tig-i')), '180');
    await tester.enterText(find.byKey(const ValueKey('tig-v')), '50');
    await tester.pumpAndSettle();
    await _shot(tester, 'tig_heat_input_austenitic_warn');

    await tester.tap(find.text('Preheat / interpass'));
    await tester.pumpAndSettle();
    await _shot(tester, 'tig_preheat_austenitic');

    await tester.tap(find.byKey(const ValueKey('tig-group-p91')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('tig-thick')), '15');
    await tester.pumpAndSettle();
    await _shot(tester, 'tig_preheat_p91');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await pump(
      tester,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: kWorkshopFontFamily,
        colorScheme:
            ColorScheme.fromSeed(seedColor: kArc, brightness: Brightness.dark),
      ),
    );
    await _shot(tester, 'tig_purge_dark');
  });
}
