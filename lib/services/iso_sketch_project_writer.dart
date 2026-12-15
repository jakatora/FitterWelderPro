/// Writes a CUT project planned from an ISO-notebook sketch
/// (`domain/iso_notebook/sketch_to_project.dart`) into the database.
///
/// Project and all pipe rows share one SQLite transaction. If a pipe fails,
/// the previous list remains intact without a separate cleanup step.
library;

import 'package:uuid/uuid.dart';

import '../database/project_dao.dart';
import '../domain/iso_notebook/sketch_to_project.dart';
import '../models/project.dart';
import 'iso_cut_progress.dart';

/// Creates the project and its segments; returns the new project's id.
Future<String> createProjectFromSketch(
  SketchProjectPlan plan,
  SketchProjectSettings settings, {
  ProjectDao? projectDao,
  IsoCutSource? source,
  int? nowMs,
}) async {
  if (!plan.canCreate) {
    throw StateError('the sketch plan has no segments to create');
  }
  final projects = projectDao ?? ProjectDao();
  const uuid = Uuid();
  final projectId = uuid.v4();
  final batch = uuid.v4();
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;

  final project = Project(
    id: projectId,
    name: settings.name,
    materialGroup: settings.materialGroup,
    diameterMm: settings.diameterMm,
    wallThicknessMm: settings.wallThicknessMm,
    currentDiameterMm: settings.diameterMm,
    stockLengthMm: settings.stockLengthMm,
    sawKerfMm: settings.sawKerfMm,
    // The gap every CUT of the plan was computed with — the segment
    // builder and the gap recompute read it back from here.
    gapMm: plan.gapMm,
    createdAt: now,
    updatedAt: now,
  );
  final rows = <Map<String, Object?>>[];
  for (final seg in plan.segments) {
    final size = sketchSegmentSize(seg, settings);
    final row = sketchSegmentRow(
      seg,
      id: uuid.v4(),
      projectId: projectId,
      diameterMm: size.diameterMm,
      wallThicknessMm: size.wallThicknessMm,
      nowMs: now,
    );
    if (source != null) {
      row['iso_origin'] = source.origin(batch, seg, project, row);
    }
    rows.add(row);
  }
  await projects.insertWithSegments(project, rows,
      sketch: source == null ? null : (drawing: source.drawing, batch: batch));
  return projectId;
}
