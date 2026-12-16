import 'dart:async';
import 'dart:io';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'weld_game_test.dart' hide main;
import 'drawing_photo_recovery_test.dart' show WorkshopPicker, marker, until;
import 'package:cut_list_app/services/board_photo.dart';

void main() {
  testWidgets('a cancelled weld photo clears its marker after bounded retries',
      (t) async {
    final f = GameFixture();
    await f.start(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await (await SharedPreferences.getInstance())
        .setStringList(marker, ['account:test-account', 'board', 'weld']);
    final picker = WorkshopPicker()..path = null;
    debugWeldPicker = picker;
    addTearDown(() => debugWeldPicker = null);
    await open(t, const CommunityBoardScreen());
    await until(t, () => picker.recovered == 5);
    expect(
        (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
    expect(by('weld-restore-use'), findsNothing);
  });
  testWidgets('the Android picker can finish copying after the board resumes',
      (t) async {
    final fx = GameFixture();
    await fx.start(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final picker = await pendingWeld();
    final selected = picker.path;
    picker.path = null;
    await open(t, const CommunityBoardScreen());
    expect(picker.recovered, inInclusiveRange(1, 4));
    picker.path = selected;
    await until(t, () => by('weld-restore-use').evaluate().isNotEmpty);
    await press(t, by('weld-restore-skip'));
    expect(fx.sends, isEmpty);
  });
  testWidgets(
      'a weld picker remembers its destination before Android can interrupt it',
      (t) async {
    final f = GameFixture();
    await f.start(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final picker = WorkshopPicker()..path = null;
    debugWeldPicker = picker;
    addTearDown(() => debugWeldPicker = null);
    await open(t, const WeldComposer());
    await press(t, by('weld-pick'));
    expect(picker.metadata, isFalse);
    expect(picker.source, ImageSource.gallery);
    expect(picker.destination, ['account:test-account', 'board', 'weld']);
    expect(
        (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
  });

  testWidgets(
      'a recovered photo confirms publication only on a successful retry',
      (t) async {
    final fx = GameFixture()..loseConfirmation = true;
    await fx.start(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pendingWeld();
    await open(t, const CommunityBoardScreen());
    await until(t, () => by('weld-restore-use').evaluate().isNotEmpty);
    await settle(t);
    await press(t, by('weld-restore-use'));
    await press(t, by('process-TIG'));
    await t.enterText(by('weld-amps'), '120');
    await press(t, by('weld-publish'));
    await settle(t);
    final success = find.text('Zagadka jest już na tablicy.');
    expect(success, findsNothing);
    expect(fx.sends, hasLength(2));
    fx.loseConfirmation = false;
    await press(t, by('weld-publish'));
    await settle(t);
    expect(success, findsOneWidget);
    expect(find.byType(WeldComposer), findsNothing);
    expect(fx.sends.map((r) => r.headers['idempotency-key']).toSet(),
        hasLength(1));
  });

  for (final action in ['use', 'skip', 'session']) {
    testWidgets('a recovered weld stays private on $action', (t) async {
      final fx = GameFixture();
      await fx.start(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final picker = await pendingWeld();
      await open(t, const CommunityBoardScreen());
      await until(t, () => by('weld-restore-use').evaluate().isNotEmpty);
      await settle(t);
      expect(picker.recovered, 1);
      expect(
          (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
      if (action == 'session') {
        await AccountService.instance.forgetSession();
        await settle(t);
      } else {
        await press(t, by('weld-restore-$action'));
      }
      expect(by('weld-restore-use'), findsNothing);
      if (action == 'use') {
        expect(by('weld-preview'), findsOneWidget);
        expect(t.widget<TextField>(by('weld-amps')).controller!.text, isEmpty);
        await AccountService.instance.forgetSession();
        await settle(t);
      }
      expect(by('weld-preview'), findsNothing);
      expect(find.byType(WeldComposer), findsNothing);
      expect(fx.sends, isEmpty);
    });
  }
  for (final mode in [
    'foreign',
    'module',
    'consent',
    'people',
    'saved',
    'multiple',
    'expired'
  ]) {
    testWidgets('weld recovery refuses $mode', (t) async {
      final fx = GameFixture();
      await fx.start(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final picker = await pendingWeld(
          owner: mode == 'foreign' ? 'account:someone' : 'account:test-account',
          drawing: mode == 'module');
      if (mode == 'consent') LegalConsent.instance.resetForTest();
      if (mode == 'multiple') picker.multiple = true;
      if (mode == 'expired') picker.release = Completer<void>();
      await open(
          t,
          CommunityBoardScreen(
              section: mode == 'people'
                  ? BoardSection.people
                  : mode == 'saved'
                      ? BoardSection.saved
                      : BoardSection.feed));
      if (mode == 'expired') {
        await AccountService.instance.forgetSession();
        final prefs = await SharedPreferences.getInstance();
        picker.release!.complete();
        await until(t, () => !prefs.containsKey(marker));
        await settle(t);
      }
      final consumed = ['multiple', 'expired'].contains(mode);
      expect(picker.recovered, consumed ? 1 : 0);
      expect((await SharedPreferences.getInstance()).containsKey(marker),
          !consumed);
      expect(by('weld-restore-use'), findsNothing);
      expect(find.byType(WeldComposer), findsNothing);
      expect(fx.sends, isEmpty);
    });
  }
}

Future<WorkshopPicker> pendingWeld(
    {String owner = 'account:test-account', bool drawing = false}) async {
  final picker = WorkshopPicker()
    ..path = File('assets/workshop/kolnierz.jpg').absolute.path;
  debugWeldPicker = picker;
  addTearDown(() => debugWeldPicker = null);
  await (await SharedPreferences.getInstance()).setStringList(
      marker, drawing ? [owner, 'drawing', 'pid'] : [owner, 'board', 'weld']);
  return picker;
}
