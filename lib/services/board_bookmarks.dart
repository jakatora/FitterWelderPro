import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../database/local_record_owner.dart';

/// Store only identifiers. Display text is fetched again so moderation and
/// deletion still apply when opening a saved post.
class BoardBookmarks {
  static final changed = ValueNotifier<int>(0);
  static String _key(LocalRecordOwner owner) => 'board_saved_v1_${owner.key}';

  static Future<void>? _tail;

  // SharedPreferences modifies its cache before the platform confirms a
  // write. Keep readers behind pending changes, including after a failure.
  static Future<T> _access<T>(LocalRecordOwner owner,
      Future<T> Function(SharedPreferences prefs, String key) action) {
    Future<T> run() async {
      owner.requireCurrent();
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      owner.requireCurrent();
      return action(prefs, _key(owner));
    }

    final previous = _tail;
    final result = previous == null ? run() : previous.then((_) => run());
    final settled =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _tail = settled;
    settled.then((_) {
      if (identical(_tail, settled)) _tail = null;
    });
    return result;
  }

  static Future<List<int>> read(LocalRecordOwner owner) => _access(
      owner,
      (prefs, key) async => (prefs.getStringList(key) ?? const <String>[])
          .map(int.tryParse)
          .whereType<int>()
          .toList());

  static Future<void> toggle(LocalRecordOwner owner, int id) =>
      _update(owner, id, null);

  /// Use the state requested on screen. If a previous write succeeded but
  /// its confirmation was lost, retrying must leave the bookmark in place.
  static Future<void> setSaved(LocalRecordOwner owner, int id, bool saved) =>
      _update(owner, id, saved);

  static Future<void> _update(LocalRecordOwner owner, int id, bool? target) =>
      _access(owner, (prefs, key) async {
        final ids = [...?prefs.getStringList(key)];
        final exists = ids.contains('$id');
        if (target != exists) {
          if (exists) {
            ids.removeWhere((value) => value == '$id');
          } else {
            ids.insert(0, '$id');
          }
          if (!await prefs.setStringList(key, ids)) throw StateError('save');
          await prefs.reload();
          if (!listEquals(prefs.getStringList(key), ids)) {
            throw StateError('save');
          }
        }
        owner.requireCurrent();
        changed.value++;
      });

  static Future<void> clear(LocalRecordOwner owner) =>
      _access(owner, (prefs, key) async {
        if (!await prefs.remove(key)) throw StateError('clear');
        await prefs.reload();
        owner.requireCurrent();
        if (prefs.containsKey(key)) throw StateError('clear');
        changed.value++;
      });
}
