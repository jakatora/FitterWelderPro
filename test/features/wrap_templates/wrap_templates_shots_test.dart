import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:cut_list_app/features/wrap_templates/wrap_around_template_math.dart';
import 'package:cut_list_app/features/wrap_templates/wrap_around_template_pdf.dart';
import 'package:cut_list_app/features/wrap_templates/wrap_templates_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';

/// Zrzuty i PDF do artefaktów. Domyślnie pomijane.
/// flutter test test/features/wrap_templates/wrap_templates_shots_test.dart \
///   --dart-define=WRAP_SHOTS=true --update-goldens
void main() {
  const enabled = bool.fromEnvironment('WRAP_SHOTS');
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    if (!enabled) return;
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
  });

  testWidgets('zrzut ekranu szablonów 1:1', (tester) async {
    if (!enabled) return;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(),
        home: const WrapTemplatesPage(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final destination = Directory('/opt/cursor/artifacts').absolute.uri;
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile(destination.resolve('wrap-templates-screen.png')));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('wrap-preview')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile(destination.resolve('wrap-templates-preview.png')));
  });

  testWidgets('zrzut siodła i tabeli rzędnych', (tester) async {
    if (!enabled) return;
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(),
        home: const WrapTemplatesPage(),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wrap-mode-saddle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final destination = Directory('/opt/cursor/artifacts').absolute.uri;
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile(destination.resolve('wrap-templates-saddle.png')));
  });

  test('PDF DN50 i DN200 do podglądu', () async {
    if (!enabled) return;
    final font =
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    final bold =
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    final out = Directory('/opt/cursor/artifacts');
    await out.create(recursive: true);
    for (final sample in [
      (50, 60.3, 'wrap-dn50-miter-45.pdf'),
      (200, 219.1, 'wrap-dn200-miter-45.pdf'),
    ]) {
      final template = computeWrapTemplate(WrapTemplateInput(
        mode: WrapMode.miter,
        odMm: sample.$2,
        cutAngleDeg: 45,
        divisions: 16,
      ));
      final bytes = await buildWrapAroundPdf(
        template,
        font: font,
        bold: bold,
        en: false,
        generatedAt: DateTime.utc(2026, 12, 21, 17),
        dn: sample.$1,
      );
      await File('${out.path}/${sample.$3}').writeAsBytes(bytes);
    }

    final saddle = computeWrapTemplate(const WrapTemplateInput(
      mode: WrapMode.saddle,
      odMm: 60.3,
      wallMm: 3.91,
      headerOdMm: 114.3,
      saddleAngleDeg: 90,
      divisions: 16,
    ));
    final saddlePdf = await buildWrapAroundPdf(
      saddle,
      font: font,
      bold: bold,
      en: false,
      generatedAt: DateTime.utc(2026, 12, 21, 17),
      dn: 50,
    );
    await File('${out.path}/wrap-dn50-saddle-90.pdf').writeAsBytes(saddlePdf);
  });
}
