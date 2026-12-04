import 'dart:io';
import 'dart:ui' show Offset, PlatformDispatcher, Rect;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

Future<Directory> _reportRoot() async {
  final cache = await getTemporaryDirectory();
  return Directory(p.join(cache.path, 'fwp_reports')).create(recursive: true);
}

Future<Directory> createWorkshopShareDirectory(String prefix) async {
  final cache = !kIsWeb && Platform.isAndroid
      ? await _reportRoot()
      : await getTemporaryDirectory();
  return cache.createTemp(prefix);
}

/// Hand a single document to the system. Keep independently readable revisions
/// even if two jobs use the same filename or the recipient reads it later.
Future<ShareResult> shareWorkshopFile(
  XFile source, {
  required String subject,
  String? fileName,
  Rect? sharePositionOrigin,
  bool Function()? canDeliver,
  void Function()? validateOwner,
}) async {
  bool current() {
    validateOwner?.call();
    return canDeliver?.call() ?? true;
  }

  const cancelled = ShareResult('', ShareResultStatus.dismissed);
  if (!current()) return cancelled;
  if (!kIsWeb && Platform.isAndroid) {
    final root = await _reportRoot();
    final name = p.basename(fileName ?? source.name);
    if (name.isEmpty || name == '.' || name == '..') {
      throw const FormatException('Missing attachment name');
    }
    var file = File(source.path);
    Directory? snapshot;
    try {
      if (!current()) return cancelled;
      if (!p.equals(file.parent.parent.path, root.path) ||
          p.basename(file.path) != name) {
        final size = await file.length();
        snapshot = await root.createTemp('export_');
        file = await file.copy(p.join(snapshot.path, name));
        if (await file.length() != size) {
          throw FileSystemException('Incomplete attachment', file.path);
        }
      }
      if (!current()) {
        await snapshot?.delete(recursive: true);
        return cancelled;
      }
    } catch (_) {
      if (snapshot != null && await snapshot.exists()) {
        await snapshot.delete(recursive: true);
      }
      rethrow;
    }
    final target = await const MethodChannel('fitterwelder/report_document')
        .invokeMethod<String>('share', {'path': file.path, 'subject': subject});
    return target == null || target.isEmpty
        ? cancelled
        : ShareResult(target, ShareResultStatus.success);
  }
  final view = PlatformDispatcher.instance.implicitView;
  final bounds =
      view == null ? null : view.physicalSize / view.devicePixelRatio;
  final origin = sharePositionOrigin ??
      (bounds == null || bounds.isEmpty
          ? null
          : Rect.fromCenter(
              center: bounds.center(Offset.zero), width: 1, height: 1));
  return Share.shareXFiles([source],
      subject: subject,
      fileNameOverrides: fileName == null ? null : [fileName],
      sharePositionOrigin: origin);
}
