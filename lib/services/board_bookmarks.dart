import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../database/local_record_owner.dart';

/// Store only identifiers. Display text is fetched again so moderation and
/// deletion still apply when opening a saved post.
class BoardBookmarks {
  static final changed = ValueNotifier<int>(0);
  static String _key(LocalRecordOwner owner) => 'board_saved_v1_${owner.key}';

  static Future<List<int>> read(LocalRecordOwner owner) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    return (prefs.getStringList(_key(owner)) ?? const <String>[])
        .map(int.tryParse)
        .whereType<int>()
        .toList();
  }

  static Future<void> toggle(LocalRecordOwner owner, int id) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    final ids = [...?prefs.getStringList(_key(owner))];
    if (!ids.remove('$id')) ids.insert(0, '$id');
    if (!await prefs.setStringList(_key(owner), ids)) throw StateError('save');
    changed.value++;
  }

  static Future<void> clear(LocalRecordOwner owner) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    if (!await prefs.remove(_key(owner))) throw StateError('clear');
  }
}
