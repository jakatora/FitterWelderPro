/// Where heat / MTR certificate photos live, and how a picked one gets there.
///
/// FilePicker hands back a path in its own cache (wiped by "clear cache") or,
/// on some Android versions, straight into the user's gallery. A heat number
/// whose photo is only a reference to such a file loses its evidence the day
/// the cache is cleared, and was never included in a backup: the backup
/// carries `<documents>/heat_photos` (see `data_backup.dart`). So every
/// picked photo is COPIED into that folder and the copy's path is what the
/// database stores — the same rule `heat_photos_screen.dart` already follows.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../database/attachment_columns.dart';
import '../database/db.dart';

/// Tests only: a folder used instead of `<documents>/heat_photos`, so screen
/// tests can save a photo without the path_provider plugin.
@visibleForTesting
Directory? debugHeatPhotosDirectoryOverride;

/// `<documents>/heat_photos` — the one folder the backup archives.
Future<Directory> heatPhotosDirectory() async =>
    debugHeatPhotosDirectoryOverride ??
    Directory(
      p.join((await getApplicationDocumentsDirectory()).path, 'heat_photos'),
    );

/// Copies [sourcePath] into [heatPhotosDir] (default: [heatPhotosDirectory])
/// under a fresh UUID name, keeping the extension, and returns the new path.
///
/// Existing owned files can be reused. Set [independentCopy] when a picker
/// starts a new attachment, so removing the old record cannot invalidate it. Throws [FileSystemException] when the source cannot be
/// read or the copy cannot be written — the caller decides what to tell the
/// user; nothing is recorded half-way here.
Future<String> persistPickedHeatPhoto(
  String sourcePath, {
  Directory? heatPhotosDir,
  bool independentCopy = false,
}) async {
  final dir = heatPhotosDir ?? await heatPhotosDirectory();
  final source = File(sourcePath);
  if (!await source.exists()) {
    throw FileSystemException('Picked photo does not exist', sourcePath);
  }
  if (!independentCopy &&
      p.isWithin(p.normalize(dir.absolute.path), p.normalize(source.absolute.path))) {
    return sourcePath;
  }
  if (!await dir.exists()) await dir.create(recursive: true);
  final ext = p.extension(sourcePath);
  final name = '${const Uuid().v4()}${ext.isEmpty ? '.jpg' : ext}';
  final copy = File(p.join(dir.path, name));
  try {
    return (await source.copy(copy.path)).path;
  } on FileSystemException {
    // A full disk can leave a partial destination which has no database row.
    try {
      if (await copy.exists()) await copy.delete();
    } on FileSystemException catch (_) {}
    rethrow;
  }
}

/// Only remove an app-owned attachment when none of the local records still
/// points to it. Heat numbers, ISO scans, WPS and certificates share the same
/// attachment directory, including records belonging to other signed-in users.
Future<bool> deleteUnusedHeatPhoto(String? path, {Directory? ownedRoot}) async {
  if (path == null || path.trim().isEmpty) return false;
  return await deleteUnusedHeatPhotos([path], ownedRoot: ownedRoot) > 0;
}

Future<int> deleteUnusedHeatPhotos(Iterable<String> paths,
    {Directory? ownedRoot}) async {
  if (paths.isEmpty) return 0;
  String pathKey(String path) {
    final normalized = p.normalize(p.absolute(path));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  try {
    final root = ownedRoot ?? await heatPhotosDirectory();
    final rootPath = pathKey(root.path);
    final candidates = <String, File>{};
    for (final path in paths) {
      final key = pathKey(path);
      if (p.isWithin(rootPath, key)) candidates[key] = File(path);
    }
    if (candidates.isEmpty || !await root.exists()) return 0;
    final resolvedRoot = pathKey(await root.resolveSymbolicLinks());
    final db = await AppDatabase.get();
    return await db.transaction((txn) async {
      // Snapshot all attachment columns once for a whole project purge. A
      // failed query aborts cleanup before any file has been touched.
      for (final entry in kPhotoPathColumns.entries) {
        final rows = await txn.query(entry.key,
            columns: [entry.value],
            distinct: true,
            where: '${entry.value} IS NOT NULL');
        for (final row in rows) {
          final path = row[entry.value] as String?;
          if (path != null && path.isNotEmpty) candidates.remove(pathKey(path));
        }
        if (candidates.isEmpty) return 0;
      }
      var removed = 0;
      for (final file in candidates.values) {
        try {
          if (!await file.exists()) continue;
          final realPath = pathKey(await file.resolveSymbolicLinks());
          if (!p.isWithin(resolvedRoot, realPath)) continue;
          await file.delete();
          removed++;
        } on FileSystemException {
          // A temporarily open file may remain after its record was removed.
        }
      }
      return removed;
    });
  } catch (error) {
    debugPrint('Attachment cleanup skipped: ${error.runtimeType}');
    return 0;
  }
}
