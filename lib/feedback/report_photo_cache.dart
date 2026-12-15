import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../database/local_record_owner.dart';
import 'feedback_signal.dart';

/// Temporary, app-private snapshots. Neither the gallery path nor the photo
/// goes into preferences, the project photo store, backups or the public feed.
class ReportPhotoCache {
  static const maxBytes = 360000;
  @visibleForTesting
  static Directory? testDirectory;

  static String _digest(String value) =>
      sha256.convert(utf8.encode(value)).toString();
  static Future<Directory> _folder(LocalRecordOwner owner) async {
    final base = testDirectory ?? await getApplicationCacheDirectory();
    return Directory(p.join(base.path, 'private_reports', _digest(owner.key)));
  }

  static Future<File> _file(LocalRecordOwner owner, String id) async =>
      File(p.join((await _folder(owner)).path, '${_digest(id)}.jpg'));

  static String signature(FeedbackSignal item, Uint8List bytes) =>
      _digest('${jsonEncode(item.toJson())}:${sha256.convert(bytes)}');

  static Future<String> save(
      LocalRecordOwner owner, FeedbackSignal item, Uint8List bytes) async {
    if (!item.isExplicit ||
        !const {'home.problem', 'home.idea'}.contains(item.tool) ||
        bytes.length < 4 ||
        bytes.length > maxBytes ||
        bytes[0] != 255 ||
        bytes[1] != 216 ||
        bytes[bytes.length - 2] != 255 ||
        bytes.last != 217) {
      throw const FormatException('Invalid report photo');
    }
    final file = await _file(owner, item.id);
    await file.parent.create(recursive: true);
    owner.requireCurrent();
    await file.writeAsBytes(bytes, flush: true);
    return signature(item, bytes);
  }

  static Future<Uint8List?> read(
      LocalRecordOwner owner, FeedbackSignal item, String digest) async {
    try {
      final file = await _file(owner, item.id);
      if (await file.length() > maxBytes) return null;
      final data = await file.readAsBytes();
      owner.requireCurrent();
      return signature(item, data) == digest ? data : null;
    } on FileSystemException {
      return null;
    }
  }

  static Future<void> remove(LocalRecordOwner owner, String id) async {
    final file = await _file(owner, id);
    if (await file.exists()) await file.delete();
  }

  static Future<void> clear(LocalRecordOwner owner) async {
    final folder = await _folder(owner);
    if (!await folder.exists()) return;
    await for (final file in folder.list(followLinks: false)) {
      if (file is File &&
          RegExp(r'^[a-f0-9]{64}\.jpg$').hasMatch(p.basename(file.path))) {
        await file.delete();
      }
    }
  }
}
