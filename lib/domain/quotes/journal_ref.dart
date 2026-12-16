import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../weld_journal/weld_entry.dart';
import 'iso_issue.dart';

/// A quote may contain only part of a journal, even within a single package.
/// Keep a key per weld, not per drawing number, filter or editable quote label.
class JournalRef {
  final String key;
  final String revision;
  final String label;
  final IsoIssue? issue;
  const JournalRef._(this.key, this.revision, this.label, this.issue);

  // The label is built from these exact fields below. Do not split at an
  // arbitrary slash, which can also be part of a drawing or weld number.
  String? get weldMark {
    final drawing = issue;
    if (drawing == null) return null;
    final prefix = '${drawing.number} / ';
    if (!label.startsWith(prefix)) return null;
    final mark = label.substring(prefix.length).trim();
    return mark.isEmpty || mark == '—' ? null : mark;
  }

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
    return JournalRef._(
        keyFor(w.id), revision, label, IsoIssue.from(w.isoDrawing, w.isoRev));
  }

  Map<String, Object> toJson() => {
        'key': key,
        'revision': revision,
        'label': label,
        if (issue != null) 'isoIssue': issue!.toJson()
      };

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
          JournalRef._(key, rev, label, IsoIssue.read(item['isoIssue'])),
    ]);
  }
}
