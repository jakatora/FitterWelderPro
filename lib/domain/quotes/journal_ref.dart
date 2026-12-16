import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../weld_journal/weld_entry.dart';

/// A quote may contain only part of a journal, even within a single package.
/// Keep a key per weld, not per drawing number, filter or editable quote label.
class JournalRef {
  final String key;
  final String revision;
  final String label;
  const JournalRef._(this.key, this.revision, this.label);

  static String _digest(Object data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();

  static String keyFor(String id) => _digest(['journal-row-v1', id]);

  factory JournalRef.fromEntry(WeldEntry w) {
    // Welding progress and notes do not change the quoted work.
    final revision = _digest([
      w.projectName,
      w.pipeName,
      w.isoDrawing,
      w.isoRev,
      w.spool,
      w.weldNo,
      w.jointType,
      w.od,
      w.t,
      w.headerOd,
      w.position,
      w.shopField,
      w.material,
      w.method,
      w.testPackage,
    ]);
    final label = [
      if (w.isoDrawing.trim().isNotEmpty) w.isoDrawing.trim(),
      w.weldNo.trim().isEmpty ? '—' : w.weldNo.trim(),
    ].join(' / ');
    return JournalRef._(keyFor(w.id), revision, label);
  }

  Map<String, String> toJson() =>
      {'key': key, 'revision': revision, 'label': label};

  static List<JournalRef> read(Object? data) {
    if (data is! List) return const [];
    return List.unmodifiable([
      for (final item in data)
        if (item
            case {
              'key': String key,
              'revision': String rev,
              'label': String label
            } when key.isNotEmpty && rev.isNotEmpty)
          JournalRef._(key, rev, label),
    ]);
  }
}
