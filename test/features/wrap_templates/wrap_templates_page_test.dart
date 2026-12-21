import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/features/wrap_templates/wrap_templates_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:cut_list_app/widgets/readout.dart';

void main() {
  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(420, 4200),
    AppLanguage lang = AppLanguage.pl,
    Brightness brightness = Brightness.light,
    WrapSharePdf? sharePdf,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = AppLanguageController(lang);
    addTearDown(controller.dispose);
    await tester.pumpWidget(AppLanguageScope(
      controller: controller,
      child: MaterialApp(
        theme: brightness == Brightness.dark
            ? ThemeData(
                useMaterial3: true,
                brightness: Brightness.dark,
                colorScheme: ColorScheme.fromSeed(
                  seedColor: kArc,
                  brightness: Brightness.dark,
                ),
              )
            : buildAppTheme(),
        home: WrapTemplatesPage(sharePdf: sharePdf),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('domyślnie DN50, cięcie 45°, pokazuje obwód i tabelę',
      (tester) async {
    await pump(tester);
    expect(find.text('Szablony 1:1 (Owijki)'), findsOneWidget);
    expect(find.byKey(const ValueKey('wrap-preview')), findsOneWidget);
    expect(find.byKey(const ValueKey('wrap-table')), findsOneWidget);
    expect(find.byType(Readout), findsWidgets);
    expect(find.textContaining('189'), findsWidgets);
  });

  testWidgets('przełączenie na siodło i kolano liczy bez błędu', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('wrap-mode-saddle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wrap-header')), findsOneWidget);
    expect(find.byKey(const ValueKey('wrap-preview')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('wrap-mode-bend')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wrap-welds-3')), findsOneWidget);
    expect(find.textContaining('15'), findsWidgets);
  });

  testWidgets('zły kąt pokazuje komunikat i chowa PDF', (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const ValueKey('wrap-angle')), '80');
    await tester.pumpAndSettle();
    expect(find.textContaining('5°'), findsWidgets);
    expect(find.byKey(const ValueKey('wrap-export-pdf')), findsNothing);
  });

  testWidgets('mały ekran 360×740 i ciemny motyw nie wylewają się',
      (tester) async {
    await pump(tester,
        size: const Size(360, 740), brightness: Brightness.dark);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('wrap-mode-miter')), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('eksport PDF woła wstrzyknięty zapis', (tester) async {
    Uint8List? got;
    await pump(tester, sharePdf: (bytes, name, en, canDeliver) async {
      got = bytes;
      expect(name, contains('owijka'));
      expect(canDeliver(), isTrue);
      return true;
    });
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('wrap-export-pdf')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('wrap-export-pdf')));
    await tester.pumpAndSettle();
    expect(got, isNotNull);
    expect(String.fromCharCodes(got!.take(5)), '%PDF-');
  });
}
