import 'dart:convert';

import 'weld_entry.dart';

/// The exact split shown before the user approves an ISO import.
class WeldJournalImport {
  WeldJournalImport(this.drawingOrProject,
      {required List<WeldEntry> toInsert,
      required List<String> skipped,
      Map<String, Set<String?>> skippedSources = const {},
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
