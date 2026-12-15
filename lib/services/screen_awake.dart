import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// The native lock is a single switch. Pausing a timer must not release
/// a lock still requested by field mode, and vice versa.
class ScreenAwake with WidgetsBindingObserver {
  ScreenAwake(this._apply, {bool foreground = true}) : _foreground = foreground;

  static final shared = _attach();

  static ScreenAwake _attach() {
    final binding = WidgetsBinding.instance;
    final state = binding.lifecycleState;
    final controller = ScreenAwake(
      (enabled) => WakelockPlus.toggle(enable: enabled),
      foreground: state == null || state == AppLifecycleState.resumed,
    );
    binding.addObserver(controller);
    return controller;
  }

  final Future<void> Function(bool) _apply;
  final _owners = Set<Object>.identity();
  bool _foreground;
  bool? _applied = false;
  Future<void> _tail = Future.value();

  bool get requested => _foreground && _owners.isNotEmpty;

  /// Keep one stable token per caller. False signals a platform failure.
  Future<bool> request(Object owner, bool enabled) {
    if (enabled) {
      _owners.add(owner);
    } else {
      _owners.remove(owner);
    }
    return _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _foreground) return;
    _foreground = active;
    // The OS may have dropped the lock while the app was in the background.
    if (active && _owners.isNotEmpty) _applied = null;
    unawaited(_sync());
  }

  Future<bool> _sync() {
    final result = _tail.then((_) async {
      final target = requested;
      if (_applied == target) return true;
      try {
        await _apply(target);
        _applied = target;
        return true;
      } catch (error) {
        // A later request, including a retry of the same state, must run.
        _applied = null;
        debugPrint('[screen awake] ${error.runtimeType}');
        return false;
      }
    });
    _tail = result.then<void>((_) {});
    return result;
  }
}
