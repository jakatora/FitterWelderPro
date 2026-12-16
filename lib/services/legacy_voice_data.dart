import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';

/// Erases old locally stored records when their owner requests deletion.
class LegacyVoiceData {
  static const _historyKey = 'assistant_history_v1';
  static Future<void>? _pendingHistory;

  static Future<void> clearCorrections(LocalRecordOwner owner) {
    owner.requireCurrent();
    return _deleteCorrections(owner);
  }

  static Future<void> _deleteCorrections(LocalRecordOwner owner) {
    final digest = sha256.convert(utf8.encode(owner.key));
    return const FlutterSecureStorage()
        .delete(key: 'assistant_corrections_v1_$digest');
  }

  static Future<Future<void> Function()> prepareAccountDeletion(
      {LocalRecordOwner? bound}) async {
    final owner = bound ?? await LocalRecordOwner.capture();
    owner.requireCurrent();
    return cleanupFor(owner);
  }

  static Future<void> Function() cleanupFor(LocalRecordOwner owner) {
    if (owner.key == LocalRecordOwner.guest) {
      throw StateError('No account to delete');
    }
    // AccountService executes this callback after deleting the captured account.
    return () async {
      await Future.wait([
        _deleteCorrections(owner),
        _clearHistory(owner.key).then((cleared) {
          if (!cleared) throw StateError('Could not clear previous records');
        }),
      ]);
    };
  }

  static Future<bool> clearHistory(LocalRecordOwner owner) =>
      _clearHistory(owner.key, checkSession: owner.requireCurrent);

  static Future<bool> _clearHistory(String key,
      {void Function()? checkSession}) {
    final previous = _pendingHistory;
    final next = previous == null
        ? _removeHistory(key, checkSession)
        : previous.then((_) => _removeHistory(key, checkSession));
    final pending =
        next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _pendingHistory = pending;
    return next.whenComplete(() {
      if (identical(_pendingHistory, pending)) _pendingHistory = null;
    });
  }

  static Future<bool> _removeHistory(
      String key, void Function()? checkSession) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      checkSession?.call();
      final raw = prefs.getString(_historyKey);
      if (raw == null) return true;
      final rows = jsonDecode(raw);
      if (rows is! List ||
          rows.any((row) =>
              row is! Map ||
              row['id'] is! String ||
              row['kind'] is! String ||
              row['summary'] is! String ||
              row['recordId'] is! String ||
              row['at'] is! num)) {
        return false;
      }
      final otherOwners = rows
          .where((row) => (row['ownerScope'] ?? LocalRecordOwner.guest) != key)
          .toList();
      final expected = otherOwners.isEmpty ? null : jsonEncode(otherOwners);
      final saved = expected == null
          ? await prefs.remove(_historyKey)
          : await prefs.setString(_historyKey, expected);
      await prefs.reload();
      return saved && prefs.getString(_historyKey) == expected;
    } catch (_) {
      return false;
    }
  }
}
