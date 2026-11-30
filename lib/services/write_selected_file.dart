import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

/// Commit only a complete file, while the originating project or account is current.
Future<bool> writeSelectedFile(
  String path,
  Uint8List bytes, {
  required bool Function() canDeliver,
}) async {
  if (!canDeliver()) return false;
  final temporary = File(p.join(p.dirname(path), '.fwp-${const Uuid().v4()}.tmp'));
  try {
    await temporary.writeAsBytes(bytes, flush: true);
    if (!canDeliver()) return false;
    await temporary.rename(path);
    return true;
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}

