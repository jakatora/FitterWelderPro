import 'dart:async';
import 'package:cut_list_app/app.dart';
import 'package:cut_list_app/services/field_mode.dart';
import 'package:cut_list_app/services/screen_awake.dart';
import 'package:cut_list_app/theme/field_theme.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:cut_list_app/widgets/field_mode_sheet.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/pipe_slope_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_database.dart';
import '../test_prefs.dart';

void main() {
  useTestDatabase();
  Finder k(String key) => find.byKey(ValueKey(key));
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  test('device setting survives restart, screen lease lasts one session',
      () async {
    seedFreshInstall();
    final calls = <bool>[];
    final screen = ScreenAwake((value) async => calls.add(value));
    final mode = FieldMode(screen: screen);
    await mode.restore();
    expect(mode.enhanced, isFalse);
    expect(mode.awake, isFalse);
    await mode.setEnhanced(true);
    expect(calls, isEmpty);
    await mode.setAwake(true);
    expect(calls, [true]);
    mode.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true, false]);
    final next = FieldMode(screen: screen);
    await next.restore();
    expect(next.enhanced, isTrue);
    expect(next.awake, isFalse);
    expect(calls, [true, false]);
    await next.setEnhanced(false);
    expect(
        (await SharedPreferences.getInstance()).getBool(FieldMode.key), false);
    next.dispose();
  });

  test('late read, duplicate taps, malformed preference and disposal',
      () async {
    seedFreshInstall(extra: {FieldMode.key: 'unexpected'});
    final gate = Completer<bool>();
    var writes = 0;
    final mode = FieldMode(save: (_) {
      writes++;
      return gate.future;
    });
    await mode.restore();
    expect(mode.enhanced, isFalse);
    final operation = mode.setEnhanced(true);
    await mode.setEnhanced(false);
    expect(writes, 1);
    mode.dispose();
    gate.complete(true);
    await operation;
    seedFreshInstall(extra: {FieldMode.key: true});
    final fresh = FieldMode(save: (_) async => true);
    final reading = fresh.restore();
    await fresh.setEnhanced(false);
    await reading;
    expect(fresh.enhanced, isFalse);
    fresh.dispose();
  });

  test('closing during a native request releases only the field owner',
      () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    final calls = <bool>[];
    final screen = ScreenAwake((value) async {
      calls.add(value);
      if (value) {
        started.complete();
        await gate.future;
      }
    });
    final mode = FieldMode(screen: screen);
    final operation = mode.setAwake(true);
    await started.future;
    mode.dispose();
    expect(screen.requested, isFalse);
    gate.complete();
    await operation;
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true, false]);
  });

  testWidgets(
      'undo recalculates a solved slope, restores drafts and expires after edits and mode changes',
      (t) async {
    seedFreshInstall();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 840);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(),
        child: MaterialApp(
            theme: buildAppTheme(), home: const PipeSlopeScreen())));
    await t.pumpAndSettle();
    Finder field(String label) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label);
    String value(String label) =>
        t.widget<TextField>(field(label)).controller!.text;
    final preset = find.descendant(
        of: find.byType(ActionChip), matching: find.textContaining('1:100'));
    final undo = k('slope-undo-preset');
    await t.enterText(field('Rzut poziomy'), '6000');
    await t.enterText(field('Nachylenie'), '1,25');
    await tap(t, find.text('OBLICZ'));
    expect(value('Wznios'), '75,0');
    await tap(t, preset);
    await tap(t, preset);
    expect(value('Wznios'), '60,0');
    await tap(t, undo);
    expect(value('Nachylenie'), '1,25');
    expect(value('Wznios'), '75,0');
    expect(undo, findsNothing);
    await t.enterText(field('Nachylenie'), '1:');
    await tap(t, preset);
    await tap(t, undo);
    expect(value('Nachylenie'), '1:');
    expect(value('Wznios'), isEmpty);
    await tap(t, preset);
    await t.enterText(field('Rzut poziomy'), '6100');
    await t.pumpAndSettle();
    expect(undo, findsNothing);
    expect(value('Wznios'), isEmpty);
    await t.enterText(field('Nachylenie'), '2');
    await tap(t, preset);
    await tap(t, find.text('Oblicz rzut poziomy'));
    expect(undo, findsNothing);
  });
  test('failed native release can be retried and does not change contrast',
      () async {
    final calls = <bool>[];
    final screen = ScreenAwake((value) async {
      calls.add(value);
      if (calls.length == 2) throw StateError('timeout');
    });
    final mode = FieldMode(screen: screen);
    await mode.setAwake(true);
    await mode.setAwake(false);
    expect(mode.screenFailed, isTrue);
    expect(mode.awake, isTrue);
    await mode.setAwake(false);
    expect(calls, [true, false, false]);
    expect(mode.screenFailed, isFalse);
    expect(mode.awake, isFalse);
    expect(mode.enhanced, isFalse);
    mode.dispose();
  });

  testWidgets('keyboard and rotation keep an unsolved form and a usable panel',
      (t) async {
    seedFreshInstall();
    final mode = FieldMode();
    addTearDown(mode.dispose);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 680);
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(),
        child: FieldModeScope(
            mode: mode,
            child: MaterialApp(
                theme: buildAppTheme(), home: const PipeSlopeScreen()))));
    await t.pumpAndSettle();
    final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Nachylenie');
    await t.enterText(field, '1:');
    t.view.viewInsets = const FakeViewPadding(bottom: 290);
    await t.pumpAndSettle();
    await tap(t, k('field-settings'));
    expect(t.testTextInput.isVisible, isFalse);
    t.view.resetViewInsets();
    t.view.physicalSize = const Size(680, 320);
    await t.pumpAndSettle();
    await tap(t, k('field-enhance'));
    await t.ensureVisible(k('field-awake'));
    await t.pumpAndSettle();
    expect(k('field-close').hitTestable(), findsOneWidget);
    await tap(t, k('field-close'));
    expect(t.widget<TextField>(field).controller!.text, '1:');
    expect(k('inclined-length'), findsNothing);
    expect(t.takeException(), isNull);
  });
  testWidgets('failure and retry do not leave a hidden screen request',
      (t) async {
    seedFreshInstall();
    var fail = true;
    final lock = ScreenAwake((on) async {
      if (fail && on) throw StateError('timeout');
    });
    final mode = FieldMode(screen: lock, save: (_) async => !fail);
    addTearDown(mode.dispose);
    await t.pumpWidget(FieldModeScope(
        mode: mode,
        child: AppLanguageScope(
            controller: AppLanguageController(),
            child: const MaterialApp(
                home: Scaffold(body: Center(child: FieldModeButton()))))));
    await tap(t, k('field-settings'));
    await tap(t, k('field-enhance'));
    await tap(t, k('field-awake'));
    expect(lock.requested, isFalse);
    expect(mode.enhanced, isFalse);
    expect(mode.awake, isFalse);
    expect(find.textContaining('Spróbuj ponownie'), findsNWidgets(2));
    fail = false;
    await tap(t, k('field-enhance'));
    await tap(t, k('field-awake'));
    expect(find.textContaining('Spróbuj ponownie'), findsNothing);
    expect(mode.awake, isTrue);
    await tap(t, k('field-close'));
    await tap(t, k('field-settings'));
    expect(t.widget<SwitchListTile>(k('field-awake')).value, isTrue);
    await tap(t, k('field-awake'));
    expect(lock.requested, isFalse);
    expect(mode.enhanced, isTrue);
  });

  testWidgets(
      'a live calculator keeps both dimensions, result and navigation through display changes',
      (t) async {
    seedFreshInstall();
    final mode = FieldMode();
    addTearDown(mode.dispose);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 700);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(),
        child: FieldModeScope(
            mode: mode,
            child: ListenableBuilder(
                listenable: mode,
                builder: (context, _) => MaterialApp(
                    theme: mode.enhanced
                        ? fieldTheme(buildAppTheme())
                        : buildAppTheme(),
                    home: const PipeSlopeScreen())))));
    await t.pumpAndSettle();
    Finder field(String label) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label);
    await t.enterText(field('Rzut poziomy'), '6000');
    await t.enterText(field('Nachylenie'), '1:150');
    await tap(t, k('field-settings'));
    await tap(t, k('field-enhance'));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field('Nachylenie')).controller!.text, '1:150');
    expect(t.getSize(field('Nachylenie')).height, greaterThanOrEqualTo(58));
    await tap(t, find.text('OBLICZ'));
    expect(
        t
            .getSize(find.ancestor(
                of: find.text('OBLICZ'),
                matching: find.byWidgetPredicate((w) => w is FilledButton)))
            .height,
        greaterThanOrEqualTo(58));
    expect(t.widget<TextField>(field('Wznios')).controller!.text, '40,0');
    await tap(t, k('field-settings'));
    await tap(t, k('field-enhance'));
    await tap(t, k('field-close'));
    expect(t.widget<TextField>(field('Wznios')).controller!.text, '40,0');
    expect(t.widget<TextField>(field('Rzut poziomy')).controller!.text, '6000');
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'tool search, profile and app restart share only visual preferences',
      (t) async {
    seedFreshInstall();
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await flushTestDatabase(t);
        await t.pump(const Duration(milliseconds: 130));
      }
    }

    Future<void> press(Finder f) async {
      await t.tap(f);
      await settle();
    }

    Future<void> launch() async {
      await t.pumpWidget(const CutListApp());
      await settle();
      await press(find.widgetWithText(NavigationDestination, 'Narzędzia'));
    }

    await launch();
    await t.enterText(find.byType(TextField).first, 'spadek');
    await settle();
    await press(k('field-settings'));
    await press(k('field-enhance'));
    await press(k('field-close'));
    expect(find.text('spadek'), findsOneWidget);
    await press(find.widgetWithText(NavigationDestination, 'Profil'));
    await press(k('field-settings'));
    expect(t.widget<SwitchListTile>(k('field-enhance')).value, isTrue);
    await press(k('field-close'));
    final saved =
        (await SharedPreferences.getInstance()).getBool(FieldMode.key)!;
    await t.pumpWidget(const SizedBox());
    await settle();
    seedFreshInstall(extra: {FieldMode.key: saved});
    await launch();
    await press(k('field-settings'));
    expect(t.widget<SwitchListTile>(k('field-enhance')).value, isTrue);
    expect(t.widget<SwitchListTile>(k('field-awake')).value, isFalse);
    await press(k('field-enhance'));
    await press(k('field-close'));
    expect((await SharedPreferences.getInstance()).getBool(FieldMode.key),
        isFalse);
    expect(t.takeException(), isNull);
  });
}
