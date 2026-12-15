import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screen_awake.dart';

/// Device display preference only. No account or project content is stored.
/// Screen-on is deliberately opt-in for one app session.
class FieldMode extends ChangeNotifier {
  FieldMode({ScreenAwake? screen, Future<bool> Function(bool)? save})
      : _screen = screen,
        _save = save ?? _persist;

  static const key = 'field_contrast_v1';
  final ScreenAwake? _screen;
  final Future<bool> Function(bool) _save;
  final _owner = Object();
  bool _closed = false;
  final _display = ValueNotifier(false);
  ValueListenable<bool> get display => _display;
  bool _awake = false;
  bool _saving = false, _switching = false;
  bool _displayFailed = false, _screenFailed = false;
  bool _asked = false;
  bool get enhanced => _display.value;
  bool get awake => _awake;
  bool get saving => _saving;
  bool get switching => _switching;
  bool get displayFailed => _displayFailed;
  bool get screenFailed => _screenFailed;

  static Future<bool> _persist(bool value) async =>
      (await SharedPreferences.getInstance()).setBool(key, value);

  Future<void> restore() async {
    try {
      final stored = (await SharedPreferences.getInstance()).get(key);
      if (_closed || _asked || stored != true) return;
      _display.value = true;
      notifyListeners();
    } catch (_) {
      // Defaults still work when the preference store is unavailable.
    }
  }

  Future<void> setEnhanced(bool value) async {
    if (_closed || _saving) return;
    _asked = true;
    _saving = true;
    _displayFailed = false;
    notifyListeners();
    try {
      final saved = await _save(value);
      if (saved && !_closed) _display.value = value;
      _displayFailed = !saved;
    } catch (_) {
      _displayFailed = true;
    } finally {
      _saving = false;
      if (!_closed) notifyListeners();
    }
  }

  Future<void> setAwake(bool value) async {
    if (_closed || _switching) return;
    final screen = _screen ?? ScreenAwake.shared;
    _switching = true;
    _screenFailed = false;
    notifyListeners();
    final ok = await screen.request(_owner, value);
    if (_closed) return;
    if (ok) {
      _awake = value;
    } else {
      _screenFailed = true;
      // Do not leave an unsuccessful enable pending on the next resume.
      if (value) await screen.request(_owner, false);
    }
    _switching = false;
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    if (_awake || _switching) {
      unawaited((_screen ?? ScreenAwake.shared).request(_owner, false));
    }
    _display.dispose();
    super.dispose();
  }
}
