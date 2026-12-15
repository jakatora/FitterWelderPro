import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';
import '../widgets/local_record_scope.dart';

class SlopeDraftChanged implements Exception {}

/// One unfinished pipe slope per local owner. A completed calculation belongs
/// in history, so never serialize outputs or a previous calculation result.
class SlopeDraft {
  SlopeDraft(this.session);

  final LocalRecordSession session;
  String? _seen;
  // Local deletion must also invalidate a queued edit from an empty form.
  static int _deletion = 0;
  int? _openedAt;

  static String _key(LocalRecordOwner owner) => 'slope_draft_v1.${owner.key}';

  // Order reads as well as writes so reopening immediately after leaving an
  // editor cannot overtake the final write dispatched from dispose.
  static Future<void>? _tail;
  static Future<T> _queue<T>(Future<T> Function() task) {
    final result = (_tail ?? Future<void>.value()).then((_) => task());
    final done = result.then<void>((_) {}, onError: (Object _) {});
    _tail = done;
    done.then((_) {
      if (identical(_tail, done)) _tail = null;
    });
    return result;
  }

  static final _number = RegExp(r'^[0-9+., -]*$');
  static final _slope = RegExp(r'^[0-9+.,:% -]*$');
  static bool _valid(Map<String, String> fields) {
    const outputs = {
      'length_to_rise': 'rise',
      'rise_to_length': 'length',
      'slope_from_lr': 'slope',
    };
    final output = outputs[fields['mode']];
    if (fields.length != 6 ||
        output == null ||
        fields[output] != '' ||
        !const {'0', '1'}.contains(fields['down'])) {
      return false;
    }
    var hasValue = false;
    for (final key in ['length', 'rise', 'slope', 'start']) {
      final value = fields[key];
      if (value == null ||
          value.length > 48 ||
          !(key == 'slope' ? _slope : _number).hasMatch(value)) {
        return false;
      }
      if (value.trim().isNotEmpty) hasValue = true;
    }
    return hasValue;
  }

  static Map<String, String>? _decode(Object? raw) {
    if (raw is! String || raw.length > 512) return null;
    try {
      final object = jsonDecode(raw);
      if (object is! Map || object.values.any((v) => v is! String)) return null;
      final data = Map<String, String>.from(object);
      return _valid(data) ? data : null;
    } on FormatException {
      return null;
    }
  }

  static Future<void> _write(
      SharedPreferences prefs, String key, String? raw) async {
    try {
      final ok = raw == null
          ? await prefs.remove(key)
          : await prefs.setString(key, raw);
      if (!ok) throw StateError('Slope draft write failed');
    } catch (_) {
      await prefs.reload();
      rethrow;
    }
  }

  Future<Map<String, String>?> read() => _queue(() async {
        final owner = await session.captureOwner();
        final prefs = await SharedPreferences.getInstance();
        owner.requireCurrent();
        final key = _key(owner);
        final raw = prefs.get(key);
        final data = _decode(raw);
        if (raw != null && data == null) await _write(prefs, key, null);
        owner.requireCurrent();
        _seen = data == null ? null : raw as String;
        _openedAt = _deletion;
        return data;
      });

  Future<void> _compare(String? raw, {bool verifyOnly = false}) =>
      _queue(() async {
        final owner = await session.captureOwner();
        final prefs = await SharedPreferences.getInstance();
        owner.requireCurrent();
        final key = _key(owner);
        if (_openedAt != _deletion || prefs.get(key) != _seen) {
          throw SlopeDraftChanged();
        }
        if (verifyOnly || raw == _seen) return;
        await _write(prefs, key, raw);
        owner.requireCurrent();
        _seen = raw;
      });

  Future<void> verify() => _compare(null, verifyOnly: true);

  Future<void> replace(Map<String, String>? fields) {
    if (fields != null && !_valid(fields)) {
      return Future.error(const FormatException('Unsupported slope draft'));
    }
    return _compare(fields == null ? null : jsonEncode(fields));
  }

  static Future<void> clear(LocalRecordOwner owner) => _queue(() async {
        final prefs = await SharedPreferences.getInstance();
        owner.requireCurrent();
        final key = _key(owner);
        _deletion++;
        if (prefs.containsKey(key)) await _write(prefs, key, null);
        owner.requireCurrent();
      });
}
