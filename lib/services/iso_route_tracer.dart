import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;
import 'iso_dimension_dots.dart' show IsoDotLine;
import 'iso_dimension_locations.dart' show OfflineIsoPrint;
import 'local_iso_dimensions.dart' show LocalIsoDimensionMode, LocalIsoEnd, LocalIsoRun;

/// Recognized component type along a sequentially traced isometric route.
enum IsoRouteComponentKind {
  open,
  elbow90,
  elbow45,
  tee,
  valve,
  reducer,
  flange,
  inlineJoint,
}

/// Inline component hint (for valves, reducers, or flanges located on the sheet).
enum IsoInlineComponentKind { valve, reducer, flange }

final class IsoInlineComponentHint {
  const IsoInlineComponentHint({
    required this.at,
    required this.kind,
    this.mm,
    this.box,
  });
  final Offset at;
  final IsoInlineComponentKind kind;
  final double? mm;
  final Rect? box;
}

/// A printed non-pipe dimension (such as a 146 mm valve body) paired with
/// an inline component gap along the traced route.
final class IsoValveBodyLabel {
  const IsoValveBodyLabel({
    required this.mm,
    required this.box,
    required this.at,
    this.kind = IsoRouteComponentKind.valve,
    this.valveIndex,
  });
  final double mm;
  final Rect box;
  final Offset at;
  final IsoRouteComponentKind kind;
  final int? valveIndex;
}

/// Distinguishes center-to-center pipe axis dimensions from component/valve body dimensions.
enum IsoDimensionKind { pipeAxis, valveBody }

final class IsoTracedNode {
  const IsoTracedNode({
    required this.id,
    required this.position,
    required this.kind,
    required this.segmentIndices,
  });
  final int id;
  final Offset position;
  final IsoRouteComponentKind kind;
  /// 1-based sequence numbers of pipe segments incident to this node.
  final List<int> segmentIndices;
}

final class IsoValveGap {
  const IsoValveGap({
    required this.a,
    required this.b,
    required this.beforeSegment,
    required this.afterSegment,
    this.kind = IsoRouteComponentKind.valve,
  });
  final Offset a;
  final Offset b;
  /// 1-based sequence numbers of the pipe segments immediately before and after this component.
  final int beforeSegment;
  final int afterSegment;
  final IsoRouteComponentKind kind;
  Offset get midpoint => (a + b) / 2;
}

final class IsoTracedSegment {
  const IsoTracedSegment({
    required this.sequenceNumber,
    required this.print,
    required this.from,
    required this.to,
    required this.startComponent,
    required this.endComponent,
    this.dimensionKind = IsoDimensionKind.pipeAxis,
    this.dimensionMode = LocalIsoDimensionMode.axis,
    this.branchIndex = 0,
    this.parentSegment,
    this.parentNodeId,
    this.dn,
  });
  final int sequenceNumber;
  final OfflineIsoPrint print;
  final Offset from;
  final Offset to;
  final IsoRouteComponentKind startComponent;
  final IsoRouteComponentKind endComponent;
  final IsoDimensionKind dimensionKind;
  final LocalIsoDimensionMode dimensionMode;
  final int branchIndex;
  final int? parentSegment;
  final int? parentNodeId;
  final int? dn;
  bool get isMainRun => branchIndex == 0;
  String branchLabel({bool polish = true}) => branchIndex == 0
      ? (polish ? 'Główna' : 'Main')
      : (polish ? 'Gałąź $branchIndex' : 'Branch $branchIndex');
  IsoDotLine get orientedPipe => (a: from, b: to);
  double? get mm => print.readings.length == 1 ? print.readings.single : null;

  /// Approximate isometric compass/vertical direction from [from] to [to].
  String get isometricDirection {
    final d = to - from;
    if (d.distance < 1e-6) return '';
    // Screen Y grows downward; invert for standard vertical/compass intuition.
    final angle = math.atan2(-d.dy, d.dx) * 180 / math.pi;
    if (angle >= 67.5 && angle < 112.5) return 'UP';
    if (angle <= -67.5 && angle > -112.5) return 'DOWN';
    if (angle >= 22.5 && angle < 67.5) return 'NE';
    if (angle >= 112.5 && angle < 157.5) return 'NW';
    if (angle <= -22.5 && angle > -67.5) return 'SE';
    if (angle <= -112.5 && angle > -157.5) return 'SW';
    if (angle >= -22.5 && angle < 22.5) return 'E';
    return 'W';
  }
}

final class IsoTracedRoute {
  const IsoTracedRoute({
    required this.segments,
    required this.nodes,
    required this.valves,
  });
  final List<IsoTracedSegment> segments;
  final List<IsoTracedNode> nodes;
  final List<IsoValveGap> valves;

  /// Assign each printed body size to its nearest gap before choosing
  /// between readings. Reversing the trace must not move a label.
  int? nearestValve(Offset point, {required double maxDistance}) {
    int? index;
    var limit = maxDistance;
    for (final (i, gap) in valves.indexed) {
      final d = (point - gap.midpoint).distance;
      if (d >= maxDistance) continue;
      if (d < limit - 1e-8) {
        index = i;
        limit = d;
      } else if ((limit - d).abs() <= 1e-8) {
        index = null;
      }
    }
    return index;
  }

  List<OfflineIsoPrint> get orderedPrints => [for (final s in segments) s.print];

  int get branchCount => {for (final s in segments) s.branchIndex}.length;

  Map<int, List<IsoTracedSegment>> get segmentsByBranch {
    final grouped = <int, List<IsoTracedSegment>>{};
    for (final s in segments) {
      (grouped[s.branchIndex] ??= []).add(s);
    }
    return Map.unmodifiable({
      for (final e in grouped.entries) e.key: List<IsoTracedSegment>.unmodifiable(e.value),
    });
  }

  /// Convert the sequentially traced route to LocalIsoRuns for CUT calculation.
  /// Returns null if any segment lacks a confirmed single mm dimension.
  List<LocalIsoRun>? toLocalIsoRuns({
    required int dn,
    Map<int, int> segmentDns = const {},
  }) {
    if (segments.isEmpty || dn < 1 || dn > 9999) return null;
    LocalIsoEnd mapEnd(IsoRouteComponentKind k) => switch (k) {
          IsoRouteComponentKind.elbow90 => LocalIsoEnd.elbow90,
          IsoRouteComponentKind.elbow45 => LocalIsoEnd.elbow45,
          IsoRouteComponentKind.tee => LocalIsoEnd.tee,
          IsoRouteComponentKind.valve => LocalIsoEnd.valve,
          IsoRouteComponentKind.reducer => LocalIsoEnd.reducer,
          IsoRouteComponentKind.flange => LocalIsoEnd.flange,
          IsoRouteComponentKind.open ||
          IsoRouteComponentKind.inlineJoint =>
            LocalIsoEnd.open,
        };
    final runs = <LocalIsoRun>[];
    for (final s in segments) {
      final mm = s.mm;
      if (mm == null) return null;
      final segDn = segmentDns[s.sequenceNumber] ?? s.dn ?? dn;
      if (segDn < 1 || segDn > 9999) return null;
      runs.add((
        mm: mm,
        dn: segDn,
        start: mapEnd(s.startComponent),
        end: mapEnd(s.endComponent),
      ));
    }
    return runs;
  }
}

IsoRouteComponentKind _hintToKind(IsoInlineComponentKind k) => switch (k) {
      IsoInlineComponentKind.valve => IsoRouteComponentKind.valve,
      IsoInlineComponentKind.reducer => IsoRouteComponentKind.reducer,
      IsoInlineComponentKind.flange => IsoRouteComponentKind.flange,
    };

/// Match non-pipe OCR numbers (e.g., 146 mm valve bodies) to inline component
/// gaps detected along [route] so verification overlays can display every
/// number read from the drawing and clearly distinguish component bodies from
/// pipe cuts.
List<IsoValveBodyLabel> matchValveBodyDimensions(
  IsoTracedRoute route,
  Map<double, List<Rect>> allNumbers,
  List<OfflineIsoPrint> prints, {
  double maxDistance = .055,
}) {
  if (route.valves.isEmpty || allNumbers.isEmpty) return const [];
  bool isPipeBox(Rect box) =>
      prints.any((p) => p.box.overlaps(box) || (p.box.center - box.center).distance < .004);

  final byGap = <int, List<({double mm, Rect box})>>{};
  for (final entry in allNumbers.entries) {
    final mm = entry.key;
    if (!mm.isFinite || mm < 30 || mm > 800) continue;
    for (final box in entry.value) {
      if (!box.isFinite || box.isEmpty || isPipeBox(box)) continue;
      final vi = route.nearestValve(box.center, maxDistance: maxDistance);
      if (vi != null) (byGap[vi] ??= []).add((mm: mm, box: box));
    }
  }

  final labels = <IsoValveBodyLabel>[];
  for (final (vi, gap) in route.valves.indexed) {
    final options = byGap[vi];
    if (options == null) continue;
    double distance(Rect box) => (box.center - gap.midpoint).distance;
    options.sort((a, b) => distance(a.box).compareTo(distance(b.box)));
    final best = options.first;
    // Conflicting OCR of the same print is not an independent measurement.
    if (options.any((c) => c.mm != best.mm &&
        (c.box.overlaps(best.box) ||
            (distance(c.box) - distance(best.box)).abs() < 1e-8))) {
      continue;
    }
    labels.add(IsoValveBodyLabel(
      mm: best.mm,
      box: best.box,
      at: gap.midpoint,
      kind: gap.kind,
      valveIndex: vi,
    ));
  }
  return List.unmodifiable(labels);
}

/// Trace pipe segments sequentially from start to end across 90°/45° elbows,
/// offsets, tees, reducers, flanges, and collinear inline valve gaps so
/// component order and connectivity are preserved deterministically.
IsoTracedRoute traceIsoRoute(
  List<OfflineIsoPrint> prints, {
  double near = .0055,
  int? defaultDn,
  Map<int, int> segmentDns = const {},
  List<IsoInlineComponentHint> componentHints = const [],
  bool reversed = false,
}) {
  if (prints.isEmpty) {
    return const IsoTracedRoute(segments: [], nodes: [], valves: []);
  }
  final n = prints.length;

  // 1. Cluster endpoints within `near` into graph nodes.
  final nodePositions = <Offset>[];
  final nodeCounts = <int>[];
  int cluster(Offset p) {
    int best = -1;
    var bestDist = near;
    for (int i = 0; i < nodePositions.length; i++) {
      final d = (nodePositions[i] - p).distance;
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    if (best >= 0) {
      final c = nodeCounts[best];
      nodePositions[best] =
          (nodePositions[best] * c.toDouble() + p) / (c + 1).toDouble();
      nodeCounts[best] = c + 1;
      return best;
    }
    nodePositions.add(p);
    nodeCounts.add(1);
    return nodePositions.length - 1;
  }

  final edgeA = List<int>.filled(n, 0);
  final edgeB = List<int>.filled(n, 0);
  final adj = <int, List<int>>{};
  for (int i = 0; i < n; i++) {
    final pipe = prints[i].witness.pipe;
    final u = cluster(pipe.a);
    final v = cluster(pipe.b);
    edgeA[i] = u;
    edgeB[i] = v;
    (adj[u] ??= []).add(i);
    (adj[v] ??= []).add(i);
  }

  Offset outwardUnit(int edgeIdx, int atNode) {
    final pipe = prints[edgeIdx].witness.pipe;
    final a = edgeA[edgeIdx] == atNode ? pipe.a : pipe.b;
    final b = edgeA[edgeIdx] == atNode ? pipe.b : pipe.a;
    final d = a - b;
    final len = d.distance;
    return len > 1e-6 ? d / len : Offset.zero;
  }

  IsoRouteComponentKind? hintNear(Offset p, {double radius = .020}) {
    IsoRouteComponentKind? best;
    var bestDist = radius;
    for (final h in componentHints) {
      final d = (h.at - p).distance;
      if (d < bestDist) {
        bestDist = d;
        best = _hintToKind(h.kind);
      }
    }
    return best;
  }

  // 2. Detect collinear inline valve / flange / reducer gaps between degree-1 free ends.
  final freeNodes = [
    for (int i = 0; i < nodePositions.length; i++)
      if ((adj[i]?.length ?? 0) == 1) i
  ];
  final valvePartner = <int, int>{};
  final gapKindByNode = <int, IsoRouteComponentKind>{};
  final valveCandidates = <({int u, int v, double dist, IsoRouteComponentKind kind})>[];
  for (int i = 0; i < freeNodes.length; i++) {
    final u = freeNodes[i];
    final eu = adj[u]!.single;
    final dirU = outwardUnit(eu, u);
    if (dirU == Offset.zero) continue;
    for (int j = i + 1; j < freeNodes.length; j++) {
      final v = freeNodes[j];
      final ev = adj[v]!.single;
      if (eu == ev) continue;
      final dirV = outwardUnit(ev, v);
      if (dirV == Offset.zero) continue;
      final gap = nodePositions[v] - nodePositions[u];
      final dist = gap.distance;
      if (dist < .0018 || dist > .032) continue;
      final gUnit = gap / dist;
      final dotU = dirU.dx * gUnit.dx + dirU.dy * gUnit.dy;
      final dotV = dirV.dx * (-gUnit.dx) + dirV.dy * (-gUnit.dy);
      if (dotU < .96 || dotV < .96) continue;
      final perp = (gap.dx * (-dirU.dy) + gap.dy * dirU.dx).abs();
      if (perp > .006) continue;
      final mid = (nodePositions[u] + nodePositions[v]) / 2;
      final dnU = segmentDns[eu] ?? defaultDn, dnV = segmentDns[ev] ?? defaultDn;
      final hinted = hintNear(mid);
      final kind = hinted ??
          (dnU != null && dnV != null && dnU != dnV
              ? IsoRouteComponentKind.reducer
              : dist < .0072
                  ? IsoRouteComponentKind.flange
                  : IsoRouteComponentKind.valve);
      valveCandidates.add((u: u, v: v, dist: dist, kind: kind));
    }
  }
  valveCandidates.sort((a, b) => a.dist.compareTo(b.dist));
  for (final c in valveCandidates) {
    if (valvePartner.containsKey(c.u) || valvePartner.containsKey(c.v)) continue;
    valvePartner[c.u] = c.v;
    valvePartner[c.v] = c.u;
    gapKindByNode[c.u] = c.kind;
    gapKindByNode[c.v] = c.kind;
  }

  // 3. Classify every node.
  final nodeKind = List<IsoRouteComponentKind>.filled(
      nodePositions.length, IsoRouteComponentKind.open);
  for (int i = 0; i < nodePositions.length; i++) {
    final inc = adj[i] ?? const <int>[];
    if (valvePartner.containsKey(i)) {
      nodeKind[i] = gapKindByNode[i] ?? IsoRouteComponentKind.valve;
    } else if (inc.length == 1) {
      nodeKind[i] =
          hintNear(nodePositions[i], radius: .015) ?? IsoRouteComponentKind.open;
    } else if (inc.length == 2) {
      final e0 = inc[0], e1 = inc[1];
      final d0 = outwardUnit(e0, i);
      final d1 = outwardUnit(e1, i);
      final dot = (d0.dx * d1.dx + d0.dy * d1.dy).abs();
      final dn0 = segmentDns[e0] ?? defaultDn, dn1 = segmentDns[e1] ?? defaultDn;
      if (prints[e0].witness.isOffset || prints[e1].witness.isOffset) {
        nodeKind[i] = IsoRouteComponentKind.elbow45;
      } else if (dot >= .95) {
        if (dn0 != null && dn1 != null && dn0 != dn1) {
          nodeKind[i] = IsoRouteComponentKind.reducer;
        } else {
          nodeKind[i] = hintNear(nodePositions[i], radius: .015) ??
              IsoRouteComponentKind.inlineJoint;
        }
      } else if (dot >= .68) {
        // 45° elbows & isometric offsets project to ~30°–45° deflection (|dot| ~0.71–0.87),
        // whereas 90° isometric elbows project to ~60°/120° (|dot| ~0.50) or 90° (|dot| ~0.00).
        nodeKind[i] = IsoRouteComponentKind.elbow45;
      } else {
        nodeKind[i] = IsoRouteComponentKind.elbow90;
      }
    } else if (inc.length >= 3) {
      nodeKind[i] = IsoRouteComponentKind.tee;
    }
  }

  // 4. Walk each connected component sequentially from its canonical start.
  final visitedEdge = List<bool>.filled(n, false);
  final segments = <IsoTracedSegment>[];
  final valves = <IsoValveGap>[];
  final edgeToSeq = <int, int>{};
  final nodeSeqs = <int, List<int>>{};
  var nextBranch = 0;

  double startScore(int nodeId) {
    final p = nodePositions[nodeId];
    return p.dy * 1.25 + p.dx;
  }

  int otherNode(int edgeIdx, int nodeId) =>
      edgeA[edgeIdx] == nodeId ? edgeB[edgeIdx] : edgeA[edgeIdx];

  // Collect connected components of edges (bridging across inline gaps).
  while (visitedEdge.any((v) => !v)) {
    final seedEdge = visitedEdge.indexOf(false);
    final queue = <int>[edgeA[seedEdge], edgeB[seedEdge]];
    final seenNodes = <int>{...queue};
    while (queue.isNotEmpty) {
      final u = queue.removeAt(0);
      for (final e in adj[u] ?? const <int>[]) {
        if (visitedEdge[e]) continue;
        final v = otherNode(e, u);
        if (seenNodes.add(v)) queue.add(v);
      }
      final vp = valvePartner[u];
      if (vp != null && seenNodes.add(vp)) queue.add(vp);
    }

    // Pick canonical start node: terminal degree-1 end (not an inline gap face) with lowest top-left score.
    final terminalEnds = [
      for (final u in seenNodes)
        if ((adj[u]?.length ?? 0) == 1 && !valvePartner.containsKey(u)) u
    ]..sort((a, b) => startScore(a).compareTo(startScore(b)));
    final startNode = terminalEnds.isNotEmpty
        ? terminalEnds.first
        : (seenNodes.toList()
              ..sort((a, b) => startScore(a).compareTo(startScore(b))))
            .first;

    // Sequential walk from startNode; continue straight through tees on the
    // main run and queue branch spurs deterministically with their origin node.
    final pendingStarts = <({
      int node,
      int branch,
      int? parentSeq,
      int? parentNodeId,
      int? forcedFirstEdge,
      int? inheritedDn,
    })>[
      (
        node: startNode,
        branch: nextBranch++,
        parentSeq: null,
        parentNodeId: null,
        forcedFirstEdge: null,
        inheritedDn: defaultDn,
      )
    ];
    while (pendingStarts.isNotEmpty) {
      final task = pendingStarts.removeAt(0);
      var curNode = task.node;
      var curBranch = task.branch;
      var curParent = task.parentSeq;
      final branchOriginNode = task.parentNodeId;
      var forcedEdge = task.forcedFirstEdge;
      var curDn = task.inheritedDn;
      Offset? incomingDir;
      while (true) {
        final outgoing = [
          for (final e in adj[curNode] ?? const <int>[])
            if (!visitedEdge[e]) e
        ];
        if (outgoing.isEmpty) break;
        int chosen;
        if (forcedEdge != null && outgoing.contains(forcedEdge)) {
          chosen = forcedEdge;
          forcedEdge = null;
        } else {
          forcedEdge = null;
          outgoing.sort((a, b) {
            if (incomingDir != null && outgoing.length > 1) {
              // Prefer collinear straight-through continuation at tees so the
              // main header finishes sequentially before branch spurs.
              final la = -outwardUnit(a, curNode);
              final lb = -outwardUnit(b, curNode);
              final dotA = incomingDir.dx * la.dx + incomingDir.dy * la.dy;
              final dotB = incomingDir.dx * lb.dx + incomingDir.dy * lb.dy;
              if ((dotA - dotB).abs() > .08) {
                return dotB.compareTo(dotA);
              }
            }
            final pa = nodePositions[otherNode(a, curNode)];
            final pb = nodePositions[otherNode(b, curNode)];
            return pa.dx == pb.dx
                ? pa.dy.compareTo(pb.dy)
                : pa.dx.compareTo(pb.dx);
          });
          chosen = outgoing.first;
          for (int k = 1; k < outgoing.length; k++) {
            pendingStarts.add((
              node: curNode,
              branch: nextBranch++,
              parentSeq: curParent ??
                  (nodeSeqs[curNode]?.isNotEmpty == true
                      ? nodeSeqs[curNode]!.first
                      : null),
              parentNodeId: curNode,
              forcedFirstEdge: outgoing[k],
              inheritedDn: curDn,
            ));
          }
        }
        visitedEdge[chosen] = true;
        final nextNode = otherNode(chosen, curNode);
        final pipe = prints[chosen].witness.pipe;
        final forward = edgeA[chosen] == curNode;
        final fromPt = forward ? pipe.a : pipe.b;
        final toPt = forward ? pipe.b : pipe.a;
        final stepVec = toPt - fromPt;
        final stepLen = stepVec.distance;
        incomingDir = stepLen > 1e-6 ? stepVec / stepLen : incomingDir;
        final segDn = segmentDns[chosen] ?? curDn;
        if (segDn != null) curDn = segDn;
        final seq = segments.length + 1;
        edgeToSeq[chosen] = seq;
        (nodeSeqs[curNode] ??= []).add(seq);
        (nodeSeqs[nextNode] ??= []).add(seq);
        segments.add(IsoTracedSegment(
          sequenceNumber: seq,
          print: prints[chosen],
          from: fromPt,
          to: toPt,
          startComponent: nodeKind[curNode],
          endComponent: nodeKind[nextNode],
          branchIndex: curBranch,
          parentSegment: curParent,
          parentNodeId: branchOriginNode,
          dn: segDn,
        ));
        curParent = seq;

        // If nextNode is an inline component face (valve, flange, reducer), step across the gap!
        final partner = valvePartner[nextNode];
        if (partner != null) {
          final partnerEdge = (adj[partner] ?? const <int>[])
              .where((e) => !visitedEdge[e])
              .singleOrNull;
          if (partnerEdge != null) {
            final nextSeq = segments.length + 1;
            valves.add(IsoValveGap(
              a: nodePositions[nextNode],
              b: nodePositions[partner],
              beforeSegment: seq,
              afterSegment: nextSeq,
              kind: gapKindByNode[nextNode] ?? IsoRouteComponentKind.valve,
            ));
            curNode = partner;
            continue;
          }
        }
        curNode = nextNode;
      }
    }
  }

  final nodes = <IsoTracedNode>[
    for (int i = 0; i < nodePositions.length; i++)
      if (nodeSeqs[i] != null && nodeSeqs[i]!.isNotEmpty)
        IsoTracedNode(
          id: i,
          position: nodePositions[i],
          kind: nodeKind[i],
          segmentIndices: List.unmodifiable(nodeSeqs[i]!),
        )
  ];

  final route = IsoTracedRoute(
    segments: List.unmodifiable(segments),
    nodes: List.unmodifiable(nodes),
    valves: List.unmodifiable(valves),
  );
  return reversed ? reverseIsoRoute(route) : route;
}

/// Flip a sequentially traced route so it runs from the opposite end
/// (Start <-> Koniec).
///
/// Reverses segment order within the main run (branchIndex == 0), swaps
/// from <-> to and startComponent <-> endComponent on every reversed
/// segment, keeps branch spurs numbered cleanly 1..K in encounter order along
/// the flipped main run, and remaps node/valve segment indices in lockstep.
IsoTracedRoute reverseIsoRoute(IsoTracedRoute route) {
  if (route.segments.isEmpty) return route;
  if (route.segments.length == 1) {
    final s = route.segments.single;
    return IsoTracedRoute(
      segments: List.unmodifiable([
        IsoTracedSegment(
          sequenceNumber: 1,
          print: s.print,
          from: s.to,
          to: s.from,
          startComponent: s.endComponent,
          endComponent: s.startComponent,
          dimensionKind: s.dimensionKind,
          dimensionMode: s.dimensionMode,
          branchIndex: s.branchIndex,
          parentSegment: null,
          parentNodeId: s.parentNodeId,
          dn: s.dn,
        ),
      ]),
      nodes: route.nodes,
      valves: route.valves,
    );
  }

  final mainSegs = <IsoTracedSegment>[
    for (final s in route.segments)
      if (s.branchIndex == 0) s,
  ];
  final branches = <int, List<IsoTracedSegment>>{};
  for (final s in route.segments) {
    if (s.branchIndex > 0) {
      (branches[s.branchIndex] ??= []).add(s);
    }
  }

  final newSegments = <IsoTracedSegment>[];
  final oldToNewSeq = <int, int>{};

  // 1. Reverse the main run and swap from<->to and startComponent<->endComponent.
  int? prevMainSeq;
  for (final s in mainSegs.reversed) {
    final newSeq = newSegments.length + 1;
    oldToNewSeq[s.sequenceNumber] = newSeq;
    newSegments.add(IsoTracedSegment(
      sequenceNumber: newSeq,
      print: s.print,
      from: s.to,
      to: s.from,
      startComponent: s.endComponent,
      endComponent: s.startComponent,
      dimensionKind: s.dimensionKind,
      dimensionMode: s.dimensionMode,
      branchIndex: 0,
      parentSegment: prevMainSeq,
      parentNodeId: null,
      dn: s.dn,
    ));
    prevMainSeq = newSeq;
  }

  // 2. Order branch spurs cleanly by their tee attachment position along the
  //    flipped main run, preserving each branch's outward walk from the tee.
  final nodeById = {for (final n in route.nodes) n.id: n};
  int branchAttachSeq(List<IsoTracedSegment> bSegs) {
    final originId = bSegs.first.parentNodeId;
    if (originId != null && nodeById[originId] != null) {
      final attached = [
        for (final oldIdx in nodeById[originId]!.segmentIndices)
          if (oldToNewSeq[oldIdx] != null) oldToNewSeq[oldIdx]!,
      ];
      if (attached.isNotEmpty) {
        attached.sort();
        return attached.first;
      }
    }
    final oldParent = bSegs.first.parentSegment;
    return oldParent != null ? (oldToNewSeq[oldParent] ?? 999999) : 999999;
  }

  final sortedBranchKeys = branches.keys.toList()
    ..sort((a, b) {
      final cmp = branchAttachSeq(branches[a]!).compareTo(branchAttachSeq(branches[b]!));
      return cmp != 0 ? cmp : a.compareTo(b);
    });

  var newBranchIdx = 1;
  for (final oldKey in sortedBranchKeys) {
    final bSegs = branches[oldKey]!;
    int? prevBranchSeq = branchAttachSeq(bSegs);
    if (prevBranchSeq == 999999) prevBranchSeq = null;
    for (final s in bSegs) {
      final newSeq = newSegments.length + 1;
      oldToNewSeq[s.sequenceNumber] = newSeq;
      newSegments.add(IsoTracedSegment(
        sequenceNumber: newSeq,
        print: s.print,
        from: s.from,
        to: s.to,
        startComponent: s.startComponent,
        endComponent: s.endComponent,
        dimensionKind: s.dimensionKind,
        dimensionMode: s.dimensionMode,
        branchIndex: newBranchIdx,
        parentSegment: prevBranchSeq,
        parentNodeId: s.parentNodeId,
        dn: s.dn,
      ));
      prevBranchSeq = newSeq;
    }
    newBranchIdx++;
  }

  // 3. Remap node segment indices.
  final newNodes = <IsoTracedNode>[
    for (final n in route.nodes)
      IsoTracedNode(
        id: n.id,
        position: n.position,
        kind: n.kind,
        segmentIndices: List.unmodifiable(
          [
            for (final oldIdx in n.segmentIndices)
              if (oldToNewSeq[oldIdx] != null) oldToNewSeq[oldIdx]!,
          ]..sort(),
        ),
      ),
  ];

  // 4. Remap inline component gaps (swapping a<->b when the gap was traversed
  //    in reverse on the main run) and sort in walk order.
  final newValves = <IsoValveGap>[
    for (final v in route.valves)
      () {
        final b = oldToNewSeq[v.beforeSegment] ?? v.beforeSegment;
        final a = oldToNewSeq[v.afterSegment] ?? v.afterSegment;
        if (b > a) {
          return IsoValveGap(
            a: v.b,
            b: v.a,
            beforeSegment: a,
            afterSegment: b,
            kind: v.kind,
          );
        }
        return IsoValveGap(
          a: v.a,
          b: v.b,
          beforeSegment: b,
          afterSegment: a,
          kind: v.kind,
        );
      }(),
  ]..sort((x, y) => x.beforeSegment.compareTo(y.beforeSegment));

  return IsoTracedRoute(
    segments: List.unmodifiable(newSegments),
    nodes: List.unmodifiable(newNodes),
    valves: List.unmodifiable(newValves),
  );
}

