import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';

/// Android keeps a single lost image-picker result for the entire app.
/// Remember which heat register opened the picker before leaving the app.
class AndroidPhotoRecovery {
  static const _key = 'pending_heat_photo_project_v1';
  static bool _busy = false;
  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<T> pick<T>(
    Future<T> Function() open, {
    LocalRecordOwner? owner,
    String? projectId,
    String? isoDrawing,
  }) async {
    if (!_android) return open();
    if (_busy) throw StateError('A photo picker is already open');
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      owner?.requireCurrent();
      if (owner != null && (projectId != null || isoDrawing != null)) {
        final destination = isoDrawing != null
            ? [owner.key, 'iso', isoDrawing]
            : [owner.key, projectId!];
        if (!await prefs.setStringList(_key, destination)) {
          throw StateError('Could not remember the photo destination');
        }
      } else if (prefs.containsKey(_key) && !await prefs.remove(_key)) {
        throw StateError('Could not clear the previous photo destination');
      }
      try {
        owner?.requireCurrent();
        return await open();
      } finally {
        if (prefs.containsKey(_key)) await prefs.remove(_key);
      }
    } finally {
      _busy = false;
    }
  }

  static Future<String?> recoverHeatPhoto(
    LocalRecordOwner owner,
    String projectId,
    Future<String?> Function() retrieve,
  ) => _recover(owner, [owner.key, projectId], retrieve);

  static Future<String?> recoverIsoPhoto(
    LocalRecordOwner owner,
    String drawing,
    Future<String?> Function() retrieve,
  ) => _recover(owner, [owner.key, 'iso', drawing], retrieve);

  static Future<String?> _recover(
    LocalRecordOwner owner,
    List<String> destination,
    Future<String?> Function() retrieve,
  ) async {
    if (!_android || _busy) return null;
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      owner.requireCurrent();
      if (!listEquals(prefs.getStringList(_key), destination)) {
        return null;
      }
      final path = await retrieve();
      await prefs.remove(_key);
      owner.requireCurrent();
      return path;
    } finally {
      _busy = false;
    }
  }
}
