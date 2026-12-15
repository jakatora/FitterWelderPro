import 'dart:async';
import 'package:cut_list_app/services/weld_timer_service.dart';
import 'package:cut_list_app/services/screen_awake.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<bool> calls;
  late ScreenAwake screen;
  final timer = Object(), field = Object();
  setUp(() {
    calls = [];
    screen = ScreenAwake((value) async => calls.add(value));
  });
  test(
      'system timer effects do not clear a field request or a replacement timer',
      () async {
    final old = SystemWeldTimerEffects(screen: screen);
    final replacement = SystemWeldTimerEffects(screen: screen);
    await screen.request(field, true);
    await old.setKeepScreenOn(true);
    await screen.request(field, false);
    await replacement.setKeepScreenOn(true);
    await old.setKeepScreenOn(false);
    expect(calls, [true]);
    await screen.request(field, true);
    await replacement.setKeepScreenOn(false);
    expect(calls, [true]);
    await screen.request(field, false);
    expect(calls, [true, false]);
  });
  for (final stopTimer in [true, false]) {
    test(
        'only the final release turns off the lock, stop timer first: $stopTimer',
        () async {
      await screen.request(timer, true);
      await screen.request(field, true);
      await screen.request(timer, true);
      await screen.request(stopTimer ? timer : field, false);
      expect(calls, [true]);
      await screen.request(stopTimer ? field : timer, false);
      expect(calls, [true, false]);
    });
  }
  test('release in background and restore only owners still active', () async {
    await screen.request(field, true);
    screen.didChangeAppLifecycleState(AppLifecycleState.inactive);
    screen.didChangeAppLifecycleState(AppLifecycleState.paused);
    await screen.request(timer, true);
    expect(calls, [true, false]);
    await screen.request(field, false);
    screen.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true, false, true]);
    screen.didChangeAppLifecycleState(AppLifecycleState.hidden);
    await screen.request(timer, false);
    screen.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true, false, true, false]);
  });
  test('a delayed native enable cannot finish after a subsequent disable',
      () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    screen = ScreenAwake((on) async {
      calls.add(on);
      if (on) {
        started.complete();
        await gate.future;
      }
    });
    final first = screen.request(field, true);
    await started.future;
    final last = screen.request(field, false);
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true]);
    gate.complete();
    await Future.wait([first, last]);
    expect(calls, [true, false]);
  });
  test('a failed attempt is retryable without a stale success flag', () async {
    screen = ScreenAwake((on) async {
      calls.add(on);
      if (calls.length == 1) throw StateError('unavailable');
    });
    expect(await screen.request(field, true), isFalse);
    expect(await screen.request(field, true), isTrue);
    await screen.request(field, false);
    expect(calls, [true, true, false]);
  });
  test('a restored timer waits for the app to become visible', () async {
    screen = ScreenAwake((value) async => calls.add(value), foreground: false);
    await screen.request(timer, true);
    expect(calls, isEmpty);
    screen.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true]);
  });
}
