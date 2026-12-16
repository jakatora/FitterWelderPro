import 'dart:convert';

import 'weld_entry.dart';

/// The exact split shown before the user approves an ISO import.
class WeldJournalImport {
  WeldJournalImport(this.drawingOrProject,
      {required List<WeldEntry> toInsert,
      required List<String> skipped,
      Map<String, Set<String?>> skippedSources = const {},
      Map<String, WeldEntry> candidates = const {},
      Set<String> separate = const {},
      this.separateSheet,
      required List<String> repeated,
      required List<String> unlinked,
      List<String> excluded = const [],
      List<String> pendingSpools = const [],
      List<String> pendingSizes = const []})
      : toInsert = List.unmodifiable(toInsert),
        skipped = List.unmodifiable(skipped),
        skippedSources = Map.unmodifiable({
          for (final e in skippedSources.entries)
            e.key: Set<String?>.unmodifiable(e.value),
        }),
        candidates = Map.unmodifiable(candidates),
        separate = Set.unmodifiable(separate),
        excluded = List.unmodifiable(excluded),
        repeated = List.unmodifiable(repeated),
        unlinked = List.unmodifiable(unlinked),
        pendingSpools = List.unmodifiable(pendingSpools),
        pendingSizes = List.unmodifiable(pendingSizes);

  final String drawingOrProject;
  final List<WeldEntry> toInsert;
  final List<String> skipped;

  /// Active journal links at review time, indexed by the displayed number.
  /// A missing project id never links a manual mark to a CUT by its name.
  final Map<String, Set<String?>> skippedSources;

  // Only reliable, fully located readings can be selected. Always rebuild
  // from the original preview, so cancel and deselect leave no sticky choice.
  final Map<String, WeldEntry> candidates;
  final Set<String> separate;
  final String? separateSheet;

  WeldJournalImport chooseSeparate(Set<String> marks, String sheet) {
    if (separate.isNotEmpty ||
        !marks.every((m) => skipped.contains(m) && candidates.containsKey(m))) {
      throw const ScanJournalChanged();
    }
    if (marks.isEmpty) return this;
    final entries = [...toInsert];
    for (final mark in skipped.where(marks.contains)) {
      final item = candidates[mark]!;
      entries.add(item.copyWith(
          notes: '${item.notes} · Odrębna spoina na arkuszu $sheet'));
    }
    return WeldJournalImport(drawingOrProject,
        toInsert: entries,
        skipped: skipped.where((m) => !marks.contains(m)).toList(),
        separate: marks,
        separateSheet: sheet,
        skippedSources: skippedSources,
        excluded: excluded,
        repeated: repeated,
        unlinked: unlinked,
        pendingSpools: pendingSpools,
        pendingSizes: pendingSizes);
  }

  List<String> skippedFor(String projectId) => [
        for (final mark in skipped)
          if (skippedSources[mark]?.contains(projectId) == true) mark,
      ];

  /// Readings explicitly omitted by the fitter, separate from existing rows.
  final List<String> excluded;
  final List<String> repeated;
  final List<String> unlinked;
  final List<String> pendingSpools;
  final List<String> pendingSizes;

  int get omittedCount =>
      skipped.length +
      excluded.length +
      repeated.length +
      unlinked.length +
      {...pendingSpools, ...pendingSizes}.length;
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
