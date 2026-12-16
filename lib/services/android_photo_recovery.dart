import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';
import 'account_service.dart';

enum DrawingTarget { pid, isoScan }

/// Android keeps a single lost image-picker result for the entire app.
/// Bind it to the owner and destination before handing off to Android.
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
    DrawingTarget? drawingTarget,
    bool weldChallenge = false,
  }) async {
    if (!_android) return open();
    if (_busy) throw StateError('A photo picker is already open');
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      owner?.requireCurrent();
      if (drawingTarget != null &&
          (owner == null || projectId != null || isoDrawing != null)) {
        throw ArgumentError(
            'Expected exactly one drawing destination with an owner');
      }
      if (weldChallenge) {
        if (owner == null ||
            owner.key == LocalRecordOwner.guest ||
            projectId != null ||
            isoDrawing != null ||
            drawingTarget != null) {
          throw ArgumentError('Expected only the signed-in weld author');
        }
        if (!await prefs.setStringList(_key, [owner.key, 'board', 'weld'])) {
          throw StateError('Could not remember the weld author');
        }
      } else if (owner != null &&
          (projectId != null || isoDrawing != null || drawingTarget != null)) {
        final destination = drawingTarget != null
            ? [owner.key, 'drawing', drawingTarget.name]
            : isoDrawing != null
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

  /// Read only the destination. The tool still verifies the owner again
  /// when it consumes Android's result and before accepting the preview.
  static Future<({LocalRecordOwner owner, DrawingTarget target})?>
      startupDrawing() async {
    if (!_android || _busy) return null;
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList(_key);
    if (pending == null || pending.length != 3 || pending[1] != 'drawing') {
      return null;
    }
    final target = DrawingTarget.values.asNameMap()[pending[2]];
    if (target == null) return null;
    // Restoring a saved login increments the revision. Take the snapshot
    // afterwards so a valid returning account can resume its own work.
    await AccountService.instance.loadIdentity();
    final owner = await LocalRecordOwner.capture();
    if (_busy ||
        !owner.isCurrent ||
        owner.key != pending.first ||
        !listEquals(prefs.getStringList(_key), pending)) {
      return null;
    }
    return (owner: owner, target: target);
  }

  static Future<bool> hasPendingDrawing(DrawingTarget target) async {
    if (!_android || _busy) return false;
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList(_key);
    return pending != null &&
        pending.length == 3 &&
        pending[1] == 'drawing' &&
        pending[2] == target.name;
  }

  static Future<String?> recoverDrawing(
    LocalRecordOwner owner,
    DrawingTarget target,
    Future<String?> Function() retrieve,
  ) =>
      _recover(owner, [owner.key, 'drawing', target.name], retrieve);

  static Future<String?> recoverWeldPhoto(
    LocalRecordOwner owner,
    Future<String?> Function() retrieve,
  ) async {
    if (owner.key == LocalRecordOwner.guest) return null;
    return _recover(owner, [owner.key, 'board', 'weld'], retrieve);
  }

  static Future<String?> recoverHeatPhoto(
    LocalRecordOwner owner,
    String projectId,
    Future<String?> Function() retrieve,
  ) =>
      _recover(owner, [owner.key, projectId], retrieve);

  static Future<String?> recoverIsoPhoto(
    LocalRecordOwner owner,
    String drawing,
    Future<String?> Function() retrieve,
  ) =>
      _recover(owner, [owner.key, 'iso', drawing], retrieve);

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
      // A malformed or cancelled result must not poison later launches.
      String? path;
      try {
        path = await retrieve();
        // Android may resume the activity while the picker is still copying
        // the file on a worker thread. Only poll an empty result. Never retry
        // an exception, reuse a consumed photo or cross an account change.
        for (final ms in const [140, 320, 720, 1150]) {
          if (path != null) break;
          owner.requireCurrent();
          await Future<void>.delayed(Duration(milliseconds: ms));
          owner.requireCurrent();
          if (!listEquals(prefs.getStringList(_key), destination)) return null;
          path = await retrieve();
        }
      } finally {
        if (listEquals(prefs.getStringList(_key), destination)) {
          await prefs.remove(_key);
        }
      }
      owner.requireCurrent();
      return path;
    } finally {
      _busy = false;
    }
  }
}
