import 'package:cut_list_app/screens/sanitary_tube_screen.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/widgets/fitter_size_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: SanitaryTubeScreen())));
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'pisanie od pustego wyniku do pełnego wymiaru zachowuje klawiaturę',
      (tester) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await start(tester);
    await tester.showKeyboard(find.byType(TextField));
    final focus =
        tester.widget<EditableText>(find.byType(EditableText)).focusNode;
    for (final q in ['5', '50', '50,', '50,8', '50,8 x', '50,8 x 1,65']) {
      tester.testTextInput.enterText(q);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue, reason: q);
      if (q == '50') {
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(focus.hasFocus, isTrue, reason: 'otwarcie klawiatury');
      }
    }
    expect(find.byType(FitterSizeRow), findsOneWidget);
    expect(find.text('2"'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('2 cale nie pokazują połówek ani 2 i pół cala', (tester) async {
    await start(tester);
    for (final q in ['2"', '2 cale', 'Ø50,80', '50.8 mm', '50,8 × 1,65']) {
      await search(tester, q);
      expect(find.byType(FitterSizeRow), findsOneWidget, reason: q);
      expect(
          find.descendant(
              of: find.byType(FitterSizeRow), matching: find.text('2"')),
          findsOneWidget);
    }
  });
  testWidgets('średnica w mm nie jest zaokrąglana ani mylona z NPS',
      (tester) async {
    await start(tester);
    for (final q in ['51', 'NPS 2', '50.8x1.50', '50,9 mm']) {
      await search(tester, q);
      expect(find.byType(FitterSizeRow), findsNothing, reason: q);
    }
    await search(tester, '1½″');
    expect(find.text('1 1/2"'), findsOneWidget);
  });
  testWidgets('DN 50 można otworzyć z pustego wyniku BPE bez przepisywania',
      (tester) async {
    await start(tester);
    await search(tester, 'DN 50');
    await tester.tap(find.text('Pokaż w DIN 11850'));
    await tester.pumpAndSettle();
    expect(find.text('DN50'), findsOneWidget);
    expect(find.byType(FitterSizeRow), findsOneWidget);
    await tester.tap(find.byTooltip('Wyczyść wyszukiwanie'));
    await tester.pumpAndSettle();
    expect(find.text('DN10'), findsOneWidget);
    await search(tester, 'DN10');
    expect(find.byType(FitterSizeRow), findsOneWidget);
    await search(tester, '53 x 1,5 mm');
    expect(find.text('DN50'), findsOneWidget);
  });
  testWidgets('odcinek BPE, schowek, unieważnienie odczytu i powrót',
      (tester) async {
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await start(tester);
    await search(tester, '50,8');
    await tester.longPress(find.text('47,50'));
    await tester.pumpAndSettle();
    expect(copied, '47,50');
    await tester.tap(find.byType(FitterSizeRow));
    await tester.pumpAndSettle();
    final length = find.byKey(const ValueKey('tube-length'));
    await tester.enterText(length, '6,125');
    await tester.pumpAndSettle();
    expect(find.text('12,484 kg'), findsOneWidget);
    expect(find.text('10,854 L'), findsOneWidget);
    final copy = find.text('Kopiuj zestawienie');
    await tester.ensureVisible(copy);
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    for (final part in [
      '2" · ASME BPE',
      'OD 50,80 mm',
      'ID 47,50 mm',
      '6,125 m',
      '12,484 kg',
      '10,854 L',
      '316L'
    ]) {
      expect(copied, contains(part));
    }
    expect(find.text('Skopiowano'), findsOneWidget);
    expect(find.text('Skopiowano do schowka'), findsNothing);
    for (final bad in [
      '0',
      '−1',
      '-6,125',
      'NaN',
      '0.0001',
      '1e309',
      '1000001',
      ''
    ]) {
      await tester.enterText(length, bad);
      await tester.pumpAndSettle();
      expect(find.text('Skopiowano'), findsNothing);
      expect(find.text('12,484 kg'), findsNothing);
      expect(
          tester
              .widget<FilledButton>(find.ancestor(
                  of: copy,
                  matching: find.byWidgetPredicate((w) => w is FilledButton)))
              .onPressed,
          isNull);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FitterSizeRow), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '50,8');
  });
  testWidgets('odcinek DIN na małym ekranie i niedostępny schowek',
      (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'denied');
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await start(tester);
    await tester.tap(find.text('DIN 11850'));
    await tester.pumpAndSettle();
    await search(tester, 'DN50');
    await tester.tap(find.byType(FitterSizeRow));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.enterText(find.byKey(const ValueKey('tube-length')), '12.5');
    await tester.pumpAndSettle();
    expect(find.text('24,269 kg'), findsOneWidget);
    expect(find.text('24,544 L'), findsOneWidget);
    final copy = find.text('Kopiuj zestawienie');
    await tester.ensureVisible(copy);
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(find.textContaining('Schowek jest niedostępny'), findsWidgets);
    expect(find.text('Skopiowano'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('krótki odcinek 1/4 cala nie pokazuje zera', (tester) async {
    await start(tester);
    await search(tester, '¼');
    await tester.tap(find.byType(FitterSizeRow));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('tube-length')), '0,001');
    await tester.pumpAndSettle();
    expect(find.text('< 0,001 kg'), findsOneWidget);
    expect(find.text('< 0,001 L'), findsOneWidget);
  });
}
