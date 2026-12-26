part of 'iso_notebook_screen.dart';

PipeScene _sceneForSketch(List<_Item> items, double gapMm,
    Map<_Seg, _CheckedPipe> checkedCuts, Set<int> reversedForReading,
    {required bool english, required String title}) {
  final segments =
      items.whereType<_Seg>().where((s) => s.t == _Tool.pipe).toList();
  final comps = items.whereType<_Comp>().toList();
  const step = _IsoState._s;
  int? northDir;
  for (final it in items) {
    if (it is _Comp && it.t == _Tool.northArrow) {
      northDir = it.dir;
      break;
    }
  }
  final pipes = <NotebookPipeInput>[];
  var n = 0;
  for (final seg in segments) {
    n++;

    final checked = checkedCuts[seg];
    final b = checked?.breakdown;
    bool? through(SideStop? stop) {
      if (checked?.issue != null || b == null || b.refUnconfirmed) return null;
      return switch (stop) {
        SideStop.face => false,
        SideStop.end => true,
        _ => null,
      };
    }

    bool? face(SideStop? stop) {
      if (checked?.issue != null || b == null || b.refUnconfirmed) return null;
      return switch (stop) {
        SideStop.face => true,
        SideStop.centre => false,
        _ => null,
      };
    }

    pipes.add(NotebookPipeInput(
      id: 'p$n',
      ax: seg.a.dx,
      ay: seg.a.dy,
      bx: seg.b.dx,
      by: seg.b.dy,
      iso: seg.calc?.iso,
      cutMm:
          checked?.issue == null && b?.cutMm.isFinite == true ? b?.cutMm : null,
      takeoutA: b?.axial.leftMm.toDouble(),
      takeoutB: b?.axial.rightMm.toDouble(),
      faceA: face(b?.stopA),
      faceB: face(b?.stopB),
      throughA: through(b?.stopA),
      throughB: through(b?.stopB),
      gapMm: gapMm,
      spatialDirection: seg.spatialDirection,
      dn: sketchInferredDn(seg, comps, step * 0.45, pipes: segments),
      dimensionWarning: checked?.issue != null &&
              (b?.size.issue != null || seg.calc?.needsCheck == true)
          ? (english ? checked!.issue!.en : checked!.issue!.pl)
          : null,
      label: '${sketchPipeLabel(n)}${seg.sourceTag}',
    ));
  }
  final fittings = <NotebookFittingInput>[
    for (final c in comps)
      NotebookFittingInput(
        id: '${c.t.name}@${c.pos.dx.toStringAsFixed(1)},${c.pos.dy.toStringAsFixed(1)}',
        x: c.pos.dx,
        y: c.pos.dy,
        toolName: c.dimensionTool.name,
        elbowTakeoutMm: c.hasElbowDimension ? c.cteMm!.toDouble() : null,
        dn: c.dn,
        dnOut: c.dnOut,
        bodyLengthMm: c.physicalLengthMm?.toDouble(),
        weldNeck: c.endA == EndConnection.weldNeck ||
            c.endB == EndConnection.weldNeck,
        label: c.label,
        scanRef: c.scanRef,
        spatialBend: c.spatialBend,
        spatialTee: c.spatialTee,
        firstHeading: c.dir,
        secondHeading: c.elbowSubtype == _ElbowSubtype.lr45 ||
                c.elbowSubtype == _ElbowSubtype.sr45
            ? null
            : c.dir2,
      ),
  ];
  return buildNotebookPipeScene(
    reversedReadingIds: {for (final i in reversedForReading) pipes[i].id},
    english: english,
    pipes: pipes,
    fittings: fittings,
    northDir: northDir,
    jointTolerance: step * 0.45,
    title: title,
  );
}

/// A new sketch is admitted only after the actual notebook codec, cutting
/// engine and geographic 3D reader all agree with the reviewed scan.
enum IsoImportProblem { incomplete, topology, fitting, direction, dimensions }

typedef _ScanDrawingRun = ({
  PipeSceneVec ray,
  double span,
  double bodyA,
  double bodyB,
  int? photoNumber,
  SketchScanWall? scanWall,
  double length,
  double cut,
  int dn,
  SideStop a,
  SideStop b,
  String? start,
  String? end
});

IsoDrawingRecord buildScanDrawing({
  required PipeScene scene,
  required List<PlannedSegment> segments,
  required String name,
  bool usePhotoNumbers = false,
  Map<String, double> reviewedWalls = const {},
  double? headerWall,
  double? headerOd,
  ({int dn, int angle})? confirmedElbows,
  Map<String, int> teeElbows = const {},
}) {
  if (segments.isEmpty ||
      scene.runs.length != segments.length ||
      scene.omittedRunCount != 0 ||
      scene.dimensionWarnings.isNotEmpty) {
    throw IsoImportProblem.incomplete;
  }
  if (scene.frame != PipeSceneFrame.geographic ||
      scene.directionWarnings.isNotEmpty ||
      scene.elbowIssues.isNotEmpty) {
    throw IsoImportProblem.direction;
  }
  if (segments.any((s) => s.sourceParts.length != 1)) {
    throw IsoImportProblem.topology;
  }
  final parts = {for (final s in segments) s.sourceId: s};
  final fittings = {for (final f in scene.fittings) f.id: f};
  if (parts.length != segments.length ||
      fittings.length != scene.fittings.length ||
      fittings.values.any((f) =>
          f.connection != SceneConnection.welded ||
          (f.kind != PipeSceneFittingKind.elbow &&
              f.tee == null &&
              f.reducer == null))) {
    throw IsoImportProblem.fitting;
  }
  final gap = segments.first.gapMm;
  if (!gap.isFinite || gap < 0) throw IsoImportProblem.dimensions;
  final takeouts = <String, int>{};
  final runs = <_ScanDrawingRun>[];
  // A branch resumes at a visited fitting. Only an unvisited end may
  // be added, otherwise this is a loop or a disconnected drawing.
  final incomingIndex = <String, int>{};
  final outgoingIndices = <String, List<int>>{};
  for (final r in scene.runs) {
    final s = parts.remove(r.id);
    final stops = s?.stops;
    final iso = s?.isoMm;
    final cut = s?.cutMm;
    final dn = s?.dn;
    if (s == null ||
        !s.isComplete ||
        stops == null ||
        iso == null ||
        cut == null ||
        dn == null ||
        dn <= 0 ||
        dn != r.dn ||
        s.gapMm != gap ||
        r.cutMm != cut ||
        !iso.isFinite ||
        !cut.isFinite ||
        cut <= 0 ||
        iso <= 0 ||
        r.lengthMm != iso ||
        r.printConflict ||
        r.missingDimension) {
      throw IsoImportProblem.incomplete;
    }
    final route = r.route;
    final direction = r.delta.unit;
    if (route == null || direction == null) throw IsoImportProblem.direction;
    final backwards = route.backwards;
    final ray = backwards ? -direction : direction;
    final first = backwards ? s.end : s.start;
    final last = backwards ? s.start : s.end;
    final from = route.from, to = route.to;
    if (first.componentId != from ||
        last.componentId != to ||
        (runs.isNotEmpty &&
            (from == null || !incomingIndex.containsKey(from))) ||
        (to != null &&
            (from == to ||
                incomingIndex.containsKey(to) ||
                outgoingIndices.containsKey(to)))) {
      throw IsoImportProblem.topology;
    }
    if (from != null) (outgoingIndices[from] ??= []).add(runs.length);
    if (to != null) incomingIndex[to] = runs.length;
    for (final side in [first, last]) {
      final id = side.componentId;
      if (id == null && side.isOpenEnd) continue;
      final f = fittings[id];
      if (id == null || f == null || side.socketWeld) {
        throw IsoImportProblem.fitting;
      }
      if (f.reducer case final body?) {
        if (side.tool != 'reducer' ||
            !side.isPhysical ||
            side.bodyLengthMm != body.length ||
            body.length != body.length.round() ||
            !(r.id == body.largeRun && dn == body.largeDn ||
                r.id == body.smallRun && dn == body.smallDn)) {
          throw IsoImportProblem.fitting;
        }
        continue;
      }
      if (f.tee case final tee?) {
        if (side.tool != 'tee' ||
            !side.isAxial ||
            side.takeoutMm != tee.reach(r.id) ||
            tee.c != tee.c.round() ||
            dn != (r.id == tee.branchId ? tee.branchDn : tee.runDn)) {
          throw IsoImportProblem.fitting;
        }
        continue;
      }
      final t = side.takeoutMm;
      if (!side.isAxial ||
          (side.tool != 'elbow90' && side.tool != 'elbow45') ||
          f.dn != dn ||
          t == null ||
          !t.isFinite ||
          t <= 0 ||
          t != t.round() ||
          (takeouts.containsKey(id) && takeouts[id] != t)) {
        throw IsoImportProblem.fitting;
      }
      takeouts[id] = t.toInt();
    }
    final od = s.diameterMm;
    final mm = s.wallThicknessMm;
    final individual = reviewedWalls.containsKey(s.sourceId);
    final checked = individual ? reviewedWalls[s.sourceId] == mm
        : od == headerOd && mm == headerWall;
    final wall = checked && mm != null && od != null
        ? SketchScanWall(dn, od, mm, individual: individual) : null;
    runs.add((
      scanWall: wall?.standardOd == true ? wall : null,
      ray: ray,
      photoNumber: usePhotoNumbers ? s.seqNo : null,
      span: r.delta.length,
      bodyA: backwards ? r.endBodyMm : r.startBodyMm,
      bodyB: backwards ? r.startBodyMm : r.endBodyMm,
      length: iso,
      cut: cut,
      dn: dn,
      // A scanner may leave the default centre stop on a free end.
      // No fitting exists there. Preserve the actual pipe face if a
      // fitter later extends the sketch with an elbow or a reducer.
      a: first.isOpenEnd
          ? SideStop.face
          : (backwards ? stops.end : stops.start),
      b: last.isOpenEnd ? SideStop.face : (backwards ? stops.start : stops.end),
      start: route.from,
      end: route.to
    ));
  }
  if ({...incomingIndex.keys, ...outgoingIndices.keys}.length !=
      fittings.length) {
    throw IsoImportProblem.fitting;
  }

  // Try other paper orientations when two distinct 3D nodes would touch
  // on the grid. The geographic direction of each run remains unchanged.
  for (final north in [1, 2, 4, 5, 0, 3]) {
    final mapping = IsoNorthMapping.fromNorthDir(north)!;
    IsoSpatialVector local(PipeSceneVec world) => IsoSpatialVector(
        world.dot(mapping.toGeographic(IsoSpatialVector.gridHeading(0))),
        world.dot(mapping.toGeographic(IsoSpatialVector.gridHeading(5))),
        world.dot(mapping.toGeographic(IsoSpatialVector.gridHeading(4))));
    final rays = [for (final r in runs) local(r.ray)];
    final joints = <String, Offset>{};
    final points = [Offset.zero];
    if (runs.first.start case final first?) joints[first] = Offset.zero;
    final items = <_Item>[];
    for (int i = 0; i < runs.length; i++) {
      final r = runs[i];
      final start = i == 0 ? Offset.zero : joints[r.start]!;
      final v = rays[i].projected;
      final d = Offset(v.x, v.y);
      if (d.distance < .10) break;
      final next = start + d / d.distance * (_IsoState._s * 5);
      if (points.any((p) => (next - p).distance < _IsoState._s * 1.6)) break;
      points.add(next);
      if (r.end case final id?) joints[id] = next;
      items.add(_Seg(start, next, _Tool.pipe,
          pipeDn: fittings.isEmpty ? r.dn : null,
          photoNumber: r.photoNumber,
          scanWall: r.scanWall,
          spatialDirection: rays[i],
          calc:
              _CutCalc(isoLengthExpression(r.length), stopA: r.a, stopB: r.b)));
    }
    if (items.length != runs.length) continue;
    int heading(IsoSpatialVector ray) {
      final d = ray.projected;
      return _IsoState.symbolHeading(Offset(d.x, d.y));
    }

    for (final joint in joints.entries) {
      final id = joint.key;
      final fitting = fittings[id]!;
      final before = incomingIndex[id];
      final after = outgoingIndices[id] ?? const <int>[];
      final count = (before == null ? 0 : 1) + after.length;
      if (fitting.tee case final tee?) {
        final run = local(tee.axis), branch = local(tee.branch);
        if (count != 3 || run.dot(branch).abs() > 1e-8) {
          throw IsoImportProblem.direction;
        }
        items.add(_Comp(joint.value, _Tool.tee,
            scanRef: _scanFittingTag(id),
            dn: tee.runDn,
            dnOut: tee.runDn == tee.branchDn ? null : tee.branchDn,
            cteMm: tee.c.toInt(),
            dir: heading(run),
            dir2: heading(branch),
            spatialTee: IsoSpatialTee(run: run, branch: branch)));
        continue;
      }
      if (fitting.reducer case final body?) {
        if (count != 2) throw IsoImportProblem.topology;
        final axis = local(body.axis);
        items.add(_Comp(joint.value, _Tool.reducer,
            scanRef: _scanFittingTag(id),
            dn: body.largeDn,
            dnOut: body.smallDn,
            physicalLengthMm: body.length.toInt(),
            dir: heading(axis),
            spatialDirection: axis));
        continue;
      }
      final degrees = fitting.elbowDegrees;
      if (degrees != 90 && degrees != 45) throw IsoImportProblem.fitting;
      final outlet = fitting.outgoing?.unit;
      if (after.length > 1 ||
          ((before == null || after.isEmpty) && outlet == null)) {
        throw IsoImportProblem.direction;
      }
      final incoming = before == null ? local(-outlet!) : rays[before];
      final outgoing = after.isEmpty ? local(outlet!) : rays[after.single];
      if ((incoming.angleTo(outgoing) - degrees!).abs() > 1e-7) {
        throw IsoImportProblem.direction;
      }
      final back = incoming.projected, forward = outgoing.projected;
      // A discrete heading orients only the fallback symbol. The stored
      // physical bend and pipe ray retain their actual 3D directions.
      final u = Offset(-back.x, -back.y), v = Offset(forward.x, forward.y);
      if (u.distance < .10 || v.distance < .10) break;
      final dir = _IsoState.symbolHeading(u);
      final dir2 = _IsoState.symbolHeading(v);
      final family = degrees == 45 ? _ElbowSubtype.lr45 : _ElbowSubtype.lr90;
      final confirmedDn = confirmedElbows?.angle == degrees
          ? confirmedElbows?.dn : degrees == 90 ? teeElbows[id] : null;
      final confirmed = confirmedDn != null && fitting.dn == confirmedDn &&
          isoMatchedElbowRadiusMm(confirmedDn, family.name, takeouts[id]) != null;
      items.add(_Comp(
          joint.value, degrees == 45 ? _Tool.elbow45 : _Tool.elbow90,
          dir: dir,
          dir2: dir2,
          // Preserve the short review reference on the same physical bend.
          // It is a display label only, never the sketch node or a dimension.
          scanRef: _scanFittingTag(id),
          dn: fitting.dn,
          elbowSubtype: confirmed ? family : null,
          cteMm: takeouts[id],
          spatialBend:
              IsoSpatialElbow(incoming: incoming, outgoing: outgoing)));
    }
    if (items.length != runs.length + fittings.length) continue;
    final left = points.map((p) => p.dx).reduce(math.min);
    final top = points.map((p) => p.dy).reduce(math.min);
    items.add(_Comp(Offset(left, top - 64), _Tool.northArrow, dir: north));
    final encoded = jsonEncode(
        _encodeIsoSketch(_IsoSketch(name: name, items: items, gapMm: gap)));
    final restored = _decodeIsoSketch(jsonDecode(encoded));
    if (restored.skippedItems != 0 ||
        restored.gapMm != gap ||
        restored.items.length != items.length) {
      throw IsoImportProblem.dimensions;
    }
    if (!_matchesScan(restored, runs, scene)) continue;
    final now = DateTime.now().millisecondsSinceEpoch;
    return IsoDrawingRecord(
        id: const Uuid().v4(),
        name: name,
        json: encoded,
        createdAt: now,
        updatedAt: now);
  }
  throw IsoImportProblem.dimensions;
}

bool _matchesScan(
    _IsoSketch restored, List<_ScanDrawingRun> expected, PipeScene source) {
  final pipes = restored.items.whereType<_Seg>().toList();
  final comps = restored.items.whereType<_Comp>().toList();
  const tol = _IsoState._s * .45;
  final checks = <_Seg, _CheckedPipe>{};
  for (final p in pipes) {
    final b = sketchCutBreakdown(p, comps,
        tol: tol, gapMm: restored.gapMm, pipes: pipes);
    final issue = sketchCutIssue(p, comps, b, tol: tol);
    if (issue != null || b == null || b.refUnconfirmed) {
      return false;
    }
    checks[p] = (issue: issue, breakdown: b);
  }
  final read = _sceneForSketch(restored.items, restored.gapMm, checks,
      sketchReversedTeeIndices(pipes, comps, tol),
      english: true, title: restored.name);
  if (read.frame != PipeSceneFrame.geographic ||
      read.runs.length != expected.length ||
      read.elbowIssues.isNotEmpty ||
      read.fittings.any((f) =>
          f.kind != PipeSceneFittingKind.elbow &&
          f.tee == null &&
          f.reducer == null) ||
      read.fittings.length != comps.length - 1) {
    return false;
  }
  // Match joints by their incident pipe ends. Positions and fitting IDs
  // are local to the new sketch. An equal tee can have identical take-outs
  // on all three ports, so the lengths alone cannot identify its branch.
  final nodes = <String, String>{};
  final ids = <String, String>{};
  bool sameNode(String? sourceId, String? node) =>
      sourceId == null || (node != null && (nodes[sourceId] ??= node) == node);
  for (int i = 0; i < expected.length; i++) {
    final s = expected[i], r = read.runs[i];
    final ray = r.delta.unit;
    ids[source.runs[i].id] = r.id;
    if (!sameNode(s.start, r.startNode) ||
        !sameNode(s.end, r.endNode) ||
        r.id != 'p${i + 1}' ||
        r.dn != s.dn ||
        r.lengthMm != s.length ||
        r.cutMm == null ||
        (r.cutMm! - s.cut).abs() > 1e-6 ||
        ray == null ||
        (r.delta.length - s.span).abs() > .001 ||
        (r.startBodyMm - s.bodyA).abs() > .001 ||
        (r.endBodyMm - s.bodyB).abs() > .001 ||
        (ray - s.ray).length > 1e-7) {
      return false;
    }
  }
  final byNode = {for (final f in read.fittings) f.node: f};
  if (nodes.values.toSet().length != source.fittings.length) return false;
  for (final f in source.fittings) {
    final copy = byNode[nodes[f.id]];
    if (copy == null || copy.kind != f.kind) return false;
    if (copy.scanRef != _scanFittingTag(f.id)) return false;
    if (f.tee case final tee?) {
      if (copy.tee?.branchId != ids[tee.branchId]) return false;
    }
    if (f.reducer case final reducer?) {
      if (copy.reducer?.largeRun != ids[reducer.largeRun] ||
          copy.reducer?.smallRun != ids[reducer.smallRun]) {
        return false;
      }
    }
  }
  return true;
}

String _scanFittingTag(Object? id) =>
    id is String && RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,7}$').hasMatch(id) ? id : '';
