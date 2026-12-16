import 'dart:convert';

import 'weld_entry.dart';

/// The exact split shown before the user approves an ISO import.
class WeldJournalImport {
  WeldJournalImport(this.drawingOrProject,
      {required List<WeldEntry> toInsert,
      required List<String> skipped,
      required List<String> repeated,
      required List<String> unlinked,
      List<String> pendingSpools = const []})
      : toInsert = List.unmodifiable(toInsert),
        skipped = List.unmodifiable(skipped),
        repeated = List.unmodifiable(repeated),
        unlinked = List.unmodifiable(unlinked),
        pendingSpools = List.unmodifiable(pendingSpools);

  final String drawingOrProject;
  final List<WeldEntry> toInsert;
  final List<String> skipped;
  final List<String> repeated;
  final List<String> unlinked;
  final List<String> pendingSpools;

  int get omittedCount =>
      skipped.length + repeated.length + unlinked.length + pendingSpools.length;
}

/// A reviewed number became occupied or a previously skipped weld disappeared.
class ScanJournalChanged implements Exception {
  const ScanJournalChanged();
}

/// Separate fields also when an imported drawing or joint contains a pipe.
String weldJournalKey(String drawingOrProject, String weldNo) => jsonEncode(
    [drawingOrProject.trim().toLowerCase(), weldNo.trim().toLowerCase()]);

String weldDrawingOrProject(String drawing, String name) =>
    drawing.trim().isEmpty ? name : drawing;
