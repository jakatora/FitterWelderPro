import 'dart:convert';

import 'scan_outputs.dart';

String _key(String number) => number.trim().toLowerCase();

/// A null entry is an explicit decision to omit a second reading of one joint.
/// The list follows drawing order. The raw OCR result is never changed.
typedef WeldNumbers = List<String?>;

enum NumberIssue { missing, duplicate, reserved, invalid }

class WeldNumberGroup {
  WeldNumberGroup(this.rows);

  final List<PlannedWeld> rows;
  String get mark => rows.first.number;
  late final String id = jsonEncode([
    for (final w in rows)
      [w.number, w.segmentIds, w.componentId, w.location, w.jointType]
  ]);

  NumberIssue? validate(WeldNumbers values, Set<String> reserved) {
    if (values.length != rows.length) return NumberIssue.missing;
    final seen = <String>{};
    for (final value in values.whereType<String>()) {
      final number = _key(value);
      if (number.isEmpty) return NumberIssue.missing;
      if (RegExp(r'[\x00-\x1f]|^[=+@-]').hasMatch(number)) {
        return NumberIssue.invalid;
      }
      if (!seen.add(number)) return NumberIssue.duplicate;
      if (reserved.contains(number)) return NumberIssue.reserved;
    }
    return seen.isEmpty ? NumberIssue.missing : null;
  }
}

/// Reserve other groups' original numbers too. Reopening or cancelling an
/// edit must never produce a collision in another part of the drawing.
class ScanWeldNumbers {
  final groups = <WeldNumberGroup>[];
  final choices = <String, WeldNumbers>{};
  final active = <PlannedWeld>[];
  final excluded = <PlannedWeld>[];
  final _reserved = <String>{};
  final _pending = <PlannedWeld>{};

  bool pending(PlannedWeld w) => _pending.contains(w) || w.needsReview;

  Set<String> reservedFor(WeldNumberGroup group) => _reserved.difference(
      {_key(group.mark), ...?choices[group.id]?.whereType<String>().map(_key)});

  final List<PlannedWeld> _raw;

  Map<String, WeldNumbers> restore(Map<String, WeldNumbers> answers) {
    final result = ScanWeldNumbers(_raw, answers);
    if (result.choices.length != answers.length) {
      throw const FormatException('Changed weld group');
    }
    return result.choices;
  }

  ScanWeldNumbers(List<PlannedWeld> raw, Map<String, WeldNumbers> answers)
      : _raw = raw {
    final byMark = <String, List<PlannedWeld>>{};
    for (final w in raw) {
      (byMark[_key(w.number)] ??= []).add(w);
    }
    _reserved.addAll(byMark.keys);
    final edits = <PlannedWeld, String?>{};
    for (final rows in byMark.values.where((g) => g.length > 1)) {
      final group = WeldNumberGroup(rows);
      groups.add(group);
      final result = answers[group.id];
      if (result == null ||
          group.validate(result, reservedFor(group)) != null) {
        _pending.addAll(rows);
        continue;
      }
      choices[group.id] = List.unmodifiable(result);
      for (final (i, w) in rows.indexed) {
        final value = result[i]?.trim();
        edits[w] = value;
        if (value != null) _reserved.add(_key(value));
      }
    }
    for (final w in raw) {
      if (!edits.containsKey(w)) {
        active.add(w);
      } else if (edits[w] case final value?) {
        active.add(w.withNumber(value));
      } else {
        excluded.add(w);
      }
    }
  }
}
