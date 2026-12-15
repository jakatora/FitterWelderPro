import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/pipe_slope_screen.dart';
import 'package:cut_list_app/widgets/number_field.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import '../test_prefs.dart';
import '../support/test_account.dart';

void main() {
  setUp(() async {
    seedFreshInstall();
    await seedGuestAccount();
  });
  Finder k(String s) => find.byKey(ValueKey(s));
  Finder field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label);
  String value(WidgetTester t, String label) =>
      t.widget<TextField>(field(label)).controller!.text;
  Future<void> start(WidgetTester t,
      {PipeSlopeScreen page = const PipeSlopeScreen()}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(theme: buildAppTheme(), home: page)));
    await t.pumpAndSettle();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets('decimal pad has a ratio key for an empty or custom numerator',
      (t) async {
    await start(t);
    final input = field('Nachylenie');
    final button = k('slope-colon');
    expect(t.widget<TextField>(input).keyboardType, numberKeyboard());
    await t.enterText(field('Rzut poziomy'), '6000');
    await tap(t, button);
    expect(value(t, 'Nachylenie'), '1:');
    expect(button, findsNothing);
    expect(t.widget<TextField>(input).focusNode!.hasFocus, isTrue);
    expect(t.widget<TextField>(input).controller!.selection.baseOffset, 2);
    t.testTextInput.updateEditingValue(const TextEditingValue(
        text: '1:150', selection: TextSelection.collapsed(offset: 5)));
    await t.pumpAndSettle();
    await tap(t, find.text('OBLICZ'));
    expect(value(t, 'Wznios'), '40,0');
    await t.enterText(input, '2,5');
    await tap(t, find.text('OBLICZ'));
    expect(value(t, 'Wznios'), '150,0');
    await tap(t, button);
    expect(value(t, 'Nachylenie'), '2,5:');
    expect(value(t, 'Wznios'), isEmpty);
    await t.enterText(input, '2,5:200');
    await tap(t, find.text('OBLICZ'));
    expect(value(t, 'Wznios'), '75,0');
    await close(t);
  });
  testWidgets('pasted percentages and ratios stay untouched, zero is rejected',
      (t) async {
    await start(t);
    for (final text in ['1,25%', '1.25%', '1:150']) {
      await t.enterText(field('Nachylenie'), text);
      await t.pumpAndSettle();
      expect(k('slope-colon'), findsNothing);
      expect(value(t, 'Nachylenie'), text);
    }
    for (final invalid in ['1e5', '-2', '1/100']) {
      await t.enterText(field('Nachylenie'), invalid);
      await t.pumpAndSettle();
      expect(value(t, 'Nachylenie'), '1:150');
    }
    await t.enterText(field('Nachylenie'), '0');
    await t.pumpAndSettle();
    await tap(t, k('slope-colon'));
    expect(value(t, 'Nachylenie'), '0');
    expect(find.textContaining('przed dwukropkiem'), findsOneWidget);
    await close(t);
  });
}
