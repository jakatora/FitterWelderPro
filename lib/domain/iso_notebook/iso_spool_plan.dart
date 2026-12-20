/// Splits an ISO notebook route into numbered spools and classifies welds.
///
/// A spool break already drawn on the sketch is the only split. Without a
/// break the whole sheet is one spool `SP-01`. Shop welds (BW) stay inside a
/// spool; field welds (FW) sit on spool breaks, explicit field-weld marks and
/// joints that connect two different spools.
library;

import 'dart:ui' show Offset;

import 'iso_route.dart';
import 'sketch_cut.dart';

enum IsoWeldKind { shop, field }

class IsoWeldSite {
  const IsoWeldSite({
    required this.at,
    required this.kind,
    required this.count,
    this.spoolId,
    this.pipeLabels = const [],
  });

  final Offset at;
  final IsoWeldKind kind;

  /// Circumferential welds at this joint (an elbow is two, a tee three).
  final int count;
  final String? spoolId;
  final List<String> pipeLabels;
}

class IsoSpool {
  const IsoSpool({
    required this.id,
    required this.pipeIds,
    required this.pipeLabels,
    required this.fittingIds,
    required this.shopWeldCount,
    required this.fieldWeldCount,
    required this.isoTotalMm,
    required this.cutTotalMm,
    required this.cutKnownCount,
    required this.fittingCount,
  });

  final String id;
  final List<String> pipeIds;
  final List<String> pipeLabels;
  final List<String> fittingIds;
  final int shopWeldCount;
  final int fieldWeldCount;
  final double isoTotalMm;
  final double? cutTotalMm;
  final int cutKnownCount;
  final int fittingCount;

  int get runCount => pipeIds.length;
}

class IsoSpoolPlan {
  const IsoSpoolPlan({
    required this.spools,
    required this.pipeSpool,
    required this.fittingSpool,
    required this.fittingSpools,
    required this.welds,
    required this.midPipeBreakIds,
  });

  final List<IsoSpool> spools;
  final Map<String, String> pipeSpool;
  final Map<String, String> fittingSpool;
  final Map<String, List<String>> fittingSpools;
  final List<IsoWeldSite> welds;
  final List<String> midPipeBreakIds;

  bool get hasSplit => spools.length > 1;

  int get shopWeldCount =>
      welds.where((w) => w.kind == IsoWeldKind.shop).fold(0, (n, w) => n + w.count);

  int get fieldWeldCount =>
      welds.where((w) => w.kind == IsoWeldKind.field).fold(0, (n, w) => n + w.count);

  String? spoolOfPipe(String pipeId) => pipeSpool[pipeId];

  IsoSpool? spoolById(String id) {
    for (final spool in spools) {
      if (spool.id == id) return spool;
    }
    return null;
  }

  IsoSpoolPlan forSpool(String spoolId) {
    final spool = spoolById(spoolId);
    if (spool == null) return this;
    return IsoSpoolPlan(
      spools: [spool],
      pipeSpool: {
        for (final id in spool.pipeIds) id: spoolId,
      },
      fittingSpool: {
        for (final id in spool.fittingIds)
          if (fittingSpool[id] != null) id: fittingSpool[id]!,
      },
      fittingSpools: {
        for (final id in spool.fittingIds)
          if (fittingSpools[id] != null) id: fittingSpools[id]!,
      },
      welds: [
        for (final weld in welds)
          if (weld.spoolId == spoolId ||
              (weld.kind == IsoWeldKind.field &&
                  weld.pipeLabels.any(spool.pipeLabels.contains)))
            weld,
      ],
      midPipeBreakIds: midPipeBreakIds,
    );
  }
}

class _Port {
  _Port(this.pipeId, this.end);
  final String pipeId;
  final int end; // 0 = a, 1 = b
}

class _UnionFind {
  _UnionFind(int n) : _p = List<int>.generate(n, (i) => i);
  final List<int> _p;
  int find(int i) {
    var x = i;
    while (_p[x] != x) {
      _p[x] = _p[_p[x]];
      x = _p[x];
    }
    return x;
  }

  void union(int a, int b) {
    final pa = find(a), pb = find(b);
    if (pa != pb) _p[pb] = pa;
  }
}

int _nodeIndex(List<Offset> nodes, Offset p, double tol) {
  for (var i = 0; i < nodes.length; i++) {
    if (isoRouteNear(nodes[i], p, tol)) return i;
  }
  nodes.add(p);
  return nodes.length - 1;
}

bool _fittingOnPipe(IsoRouteFitting fitting, IsoRoutePipe pipe, double tol) {
  return isoRouteFoot(pipe, fitting.pos).distance <= tol;
}

/// Builds spool numbers, pipe assignment and BW / FW weld sites.
IsoSpoolPlan planIsoSpools({
  required List<IsoRoutePipe> pipes,
  List<IsoRouteFitting> fittings = const [],
  double jointTolerance = kSketchJointTolerance,
}) {
  if (pipes.isEmpty) {
    return const IsoSpoolPlan(
      spools: [],
      pipeSpool: {},
      fittingSpool: {},
      fittingSpools: {},
      welds: [],
      midPipeBreakIds: [],
    );
  }

  final ordered = [...pipes]..sort(isoRouteComparePipes);
  final nodes = <Offset>[];
  final endNode = <String, List<int>>{};
  for (final pipe in ordered) {
    endNode[pipe.id] = [
      _nodeIndex(nodes, pipe.a, jointTolerance),
      _nodeIndex(nodes, pipe.b, jointTolerance),
    ];
  }

  final portsAt = List<List<_Port>>.generate(nodes.length, (_) => []);
  for (final pipe in ordered) {
    portsAt[endNode[pipe.id]![0]].add(_Port(pipe.id, 0));
    portsAt[endNode[pipe.id]![1]].add(_Port(pipe.id, 1));
  }

  final boundaryNodes = <int>{};
  final midSplit = <String, double>{}; // pipeId → t of break
  final midPipeBreakIds = <String>[];

  for (final fitting in fittings) {
    if (!isoRouteIsSpoolBreak(fitting.toolName)) continue;
    var snapped = false;
    for (var i = 0; i < nodes.length; i++) {
      if (isoRouteNear(nodes[i], fitting.pos, jointTolerance)) {
        boundaryNodes.add(i);
        snapped = true;
        break;
      }
    }
    if (snapped) continue;
    final pipe = isoRouteNearestPipe(ordered, fitting.pos, jointTolerance * 2);
    if (pipe == null) continue;
    final foot = isoRouteFoot(pipe, fitting.pos);
    if (foot.t <= 0.08 || foot.t >= 0.92) {
      final node = foot.t < 0.5 ? endNode[pipe.id]![0] : endNode[pipe.id]![1];
      boundaryNodes.add(node);
    } else {
      midSplit[pipe.id] = foot.t;
      midPipeBreakIds.add(fitting.id);
    }
  }

  // Port ids: pipe index * 2 + end.
  final pipeIndex = {for (var i = 0; i < ordered.length; i++) ordered[i].id: i};
  int portId(String pipeId, int end) => pipeIndex[pipeId]! * 2 + end;
  final uf = _UnionFind(ordered.length * 2);

  for (final pipe in ordered) {
    if (!midSplit.containsKey(pipe.id)) {
      uf.union(portId(pipe.id, 0), portId(pipe.id, 1));
    }
  }

  for (var n = 0; n < nodes.length; n++) {
    if (boundaryNodes.contains(n)) continue;
    final ports = portsAt[n];
    if (ports.length < 2) continue;
    for (var i = 1; i < ports.length; i++) {
      uf.union(portId(ports[0].pipeId, ports[0].end),
          portId(ports[i].pipeId, ports[i].end));
    }
  }

  // Mid-pipe break: the pipe body stays with end A (reading / drawing start).
  // Pipes that only touch end B form the next spool.
  final rootPipes = <int, List<IsoRoutePipe>>{};
  for (final pipe in ordered) {
    final root = uf.find(portId(pipe.id, 0));
    (rootPipes[root] ??= []).add(pipe);
    if (midSplit.containsKey(pipe.id)) {
      final rootB = uf.find(portId(pipe.id, 1));
      rootPipes.putIfAbsent(rootB, () => []);
    }
  }

  final groups = rootPipes.entries.where((e) => e.value.isNotEmpty).toList()
    ..sort((a, b) {
      final pa = [...a.value]..sort(isoRouteComparePipes);
      final pb = [...b.value]..sort(isoRouteComparePipes);
      return isoRouteComparePipes(pa.first, pb.first);
    });

  // Empty B-side of a mid-split still needs a spool if anything is attached
  // only through port B. Collect those pipes now.
  final assigned = <String>{
    for (final group in groups) for (final pipe in group.value) pipe.id,
  };
  for (final pipe in ordered) {
    if (assigned.contains(pipe.id)) continue;
    groups.add(MapEntry(uf.find(portId(pipe.id, 0)), [pipe]));
    assigned.add(pipe.id);
  }

  final pipeSpool = <String, String>{};
  final spoolPipes = <String, List<IsoRoutePipe>>{};
  for (var i = 0; i < groups.length; i++) {
    final id = isoSpoolLabel(i + 1);
    final members = [...groups[i].value]..sort(isoRouteComparePipes);
    spoolPipes[id] = members;
    for (final pipe in members) {
      pipeSpool[pipe.id] = id;
    }
  }

  // A mid-split pipe is listed on the A-side spool; B-side pipes keep theirs.
  for (final pipe in ordered) {
    pipeSpool.putIfAbsent(pipe.id, () => isoSpoolLabel(1));
  }

  final fittingSpools = <String, List<String>>{};
  final fittingSpool = <String, String>{};
  for (final fitting in fittings) {
    if (isoRouteIsAnnotation(fitting.toolName)) continue;
    final ids = <String>{};
    for (final pipe in ordered) {
      if (isoRouteNear(pipe.a, fitting.pos, jointTolerance) ||
          isoRouteNear(pipe.b, fitting.pos, jointTolerance) ||
          _fittingOnPipe(fitting, pipe, jointTolerance)) {
        final spool = pipeSpool[pipe.id];
        if (spool != null) ids.add(spool);
      }
    }
    if (isoRouteIsSpoolBreak(fitting.toolName) && ids.length == 1) {
      // Joint break: neighbouring pipes may already sit in different spools.
      for (var n = 0; n < nodes.length; n++) {
        if (!isoRouteNear(nodes[n], fitting.pos, jointTolerance) &&
            !_fittingOnPipe(
                fitting,
                isoRouteNearestPipe(ordered, fitting.pos, jointTolerance * 2) ??
                    ordered.first,
                jointTolerance * 2)) {
          continue;
        }
        for (final port in portsAt[n]) {
          final spool = pipeSpool[port.pipeId];
          if (spool != null) ids.add(spool);
        }
      }
    }
    if (ids.isEmpty) continue;
    final sorted = ids.toList()..sort();
    fittingSpools[fitting.id] = sorted;
    fittingSpool[fitting.id] = sorted.first;
  }

  final welds = _classifyWelds(
    pipes: ordered,
    fittings: fittings,
    pipeSpool: pipeSpool,
    boundaryNodes: boundaryNodes,
    nodes: nodes,
    endNode: endNode,
    jointTolerance: jointTolerance,
    midSplit: midSplit,
  );

  final spoolList = <IsoSpool>[];
  for (final entry in spoolPipes.entries) {
    final members = entry.value;
    var iso = 0.0;
    var cut = 0.0;
    var cutKnown = 0;
    for (final pipe in members) {
      final mm = isoRouteLengthMm(pipe.iso);
      if (mm != null && mm > 0 && !pipe.isReference) iso += mm;
      final cutMm = pipe.cutMm;
      if (cutMm != null && cutMm.isFinite && cutMm > 0 && !pipe.isReference) {
        cut += cutMm;
        cutKnown++;
      }
    }
    final fittingIds = [
      for (final fitting in fittings)
        if ((fittingSpools[fitting.id] ?? const []).contains(entry.key) &&
            !isoRouteIsWeldMark(fitting.toolName) &&
            !isoRouteIsSpoolBreak(fitting.toolName) &&
            !isoRouteIsAnnotation(fitting.toolName) &&
            fitting.toolName != 'support' &&
            fitting.toolName != 'instrument')
          fitting.id,
    ];
    var shop = 0, field = 0;
    for (final weld in welds) {
      final belongs = weld.spoolId == entry.key ||
          (weld.kind == IsoWeldKind.field &&
              weld.pipeLabels.any((label) =>
                  members.any((pipe) => pipe.label == label)));
      if (!belongs) continue;
      if (weld.kind == IsoWeldKind.shop) {
        shop += weld.count;
      } else {
        field += weld.count;
      }
    }
    spoolList.add(IsoSpool(
      id: entry.key,
      pipeIds: [for (final pipe in members) pipe.id],
      pipeLabels: [for (final pipe in members) pipe.label],
      fittingIds: fittingIds,
      shopWeldCount: shop,
      fieldWeldCount: field,
      isoTotalMm: iso,
      cutTotalMm: cutKnown == 0 ? null : cut,
      cutKnownCount: cutKnown,
      fittingCount: fittingIds.length,
    ));
  }

  return IsoSpoolPlan(
    spools: List.unmodifiable(spoolList),
    pipeSpool: Map.unmodifiable(pipeSpool),
    fittingSpool: Map.unmodifiable(fittingSpool),
    fittingSpools: Map.unmodifiable(fittingSpools),
    welds: List.unmodifiable(welds),
    midPipeBreakIds: List.unmodifiable(midPipeBreakIds),
  );
}

int _impliedWeldCount(String tool) {
  if (tool == 'elbow90' || tool == 'elbow45') return 2;
  if (tool == 'tee') return 3;
  if (tool == 'olet' || isoRouteIsFlange(tool) || tool == 'cap') return 1;
  if (tool == 'reducer' || isoRouteIsValve(tool)) return 2;
  return 0;
}

List<IsoWeldSite> _classifyWelds({
  required List<IsoRoutePipe> pipes,
  required List<IsoRouteFitting> fittings,
  required Map<String, String> pipeSpool,
  required Set<int> boundaryNodes,
  required List<Offset> nodes,
  required Map<String, List<int>> endNode,
  required double jointTolerance,
  required Map<String, double> midSplit,
}) {
  final sites = <IsoWeldSite>[];
  final covered = <int>{};

  bool nearAny(Offset at, bool Function(IsoRouteFitting f) test) {
    for (final fitting in fittings) {
      if (test(fitting) && isoRouteNear(fitting.pos, at, jointTolerance)) {
        return true;
      }
    }
    return false;
  }

  List<String> labelsNear(Offset at) => [
        for (final pipe in pipes)
          if (isoRouteNear(pipe.a, at, jointTolerance) ||
              isoRouteNear(pipe.b, at, jointTolerance) ||
              isoRouteFoot(pipe, at).distance <= jointTolerance)
            pipe.label,
      ];

  String? spoolNear(Offset at) {
    final ids = <String>{};
    for (final pipe in pipes) {
      if (isoRouteNear(pipe.a, at, jointTolerance) ||
          isoRouteNear(pipe.b, at, jointTolerance) ||
          isoRouteFoot(pipe, at).distance <= jointTolerance) {
        final spool = pipeSpool[pipe.id];
        if (spool != null) ids.add(spool);
      }
    }
    if (ids.isEmpty) return null;
    final sorted = ids.toList()..sort();
    return sorted.first;
  }

  bool isBoundary(Offset at) {
    for (final n in boundaryNodes) {
      if (isoRouteNear(nodes[n], at, jointTolerance)) return true;
    }
    for (final pipe in pipes) {
      if (!midSplit.containsKey(pipe.id)) continue;
      if (isoRouteFoot(pipe, at).distance <= jointTolerance) return true;
    }
    final spools = <String>{};
    for (final pipe in pipes) {
      if (isoRouteNear(pipe.a, at, jointTolerance) ||
          isoRouteNear(pipe.b, at, jointTolerance)) {
        final spool = pipeSpool[pipe.id];
        if (spool != null) spools.add(spool);
      }
    }
    return spools.length > 1;
  }

  void addSite(Offset at, IsoWeldKind kind, int count) {
    if (count <= 0) return;
    for (var i = 0; i < sites.length; i++) {
      if (!isoRouteNear(sites[i].at, at, jointTolerance)) continue;
      final existing = sites[i];
      final mergedKind =
          existing.kind == IsoWeldKind.field || kind == IsoWeldKind.field
              ? IsoWeldKind.field
              : IsoWeldKind.shop;
      sites[i] = IsoWeldSite(
        at: existing.at,
        kind: mergedKind,
        count: mathMax(existing.count, count),
        spoolId: existing.spoolId ?? spoolNear(at),
        pipeLabels: existing.pipeLabels.isEmpty
            ? labelsNear(at)
            : existing.pipeLabels,
      );
      return;
    }
    sites.add(IsoWeldSite(
      at: at,
      kind: kind,
      count: count,
      spoolId: spoolNear(at),
      pipeLabels: labelsNear(at),
    ));
  }

  for (final fitting in fittings) {
    final implied = _impliedWeldCount(fitting.toolName);
    if (implied > 0) {
      final field = isBoundary(fitting.pos) ||
          nearAny(fitting.pos, (f) => isoRouteIsFieldWeld(f.toolName)) ||
          nearAny(fitting.pos, (f) => isoRouteIsSpoolBreak(f.toolName));
      addSite(
        fitting.pos,
        field ? IsoWeldKind.field : IsoWeldKind.shop,
        implied,
      );
      for (var n = 0; n < nodes.length; n++) {
        if (isoRouteNear(nodes[n], fitting.pos, jointTolerance)) covered.add(n);
      }
    }
  }

  for (final fitting in fittings) {
    if (isoRouteIsFieldWeld(fitting.toolName) ||
        isoRouteIsSpoolBreak(fitting.toolName)) {
      addSite(fitting.pos, IsoWeldKind.field, 1);
    } else if (isoRouteIsShopWeld(fitting.toolName)) {
      final field = isBoundary(fitting.pos) ||
          nearAny(fitting.pos, (f) => isoRouteIsFieldWeld(f.toolName)) ||
          nearAny(fitting.pos, (f) => isoRouteIsSpoolBreak(f.toolName));
      addSite(
        fitting.pos,
        field ? IsoWeldKind.field : IsoWeldKind.shop,
        1,
      );
    }
  }

  // Pipe-to-pipe joints with no fitting still take a shop weld unless the
  // joint is a spool boundary.
  for (var n = 0; n < nodes.length; n++) {
    if (covered.contains(n)) continue;
    var pipesHere = 0;
    for (final pipe in pipes) {
      if (endNode[pipe.id]![0] == n || endNode[pipe.id]![1] == n) pipesHere++;
    }
    if (pipesHere < 2) continue;
    addSite(
      nodes[n],
      isBoundary(nodes[n]) ? IsoWeldKind.field : IsoWeldKind.shop,
      1,
    );
  }

  sites.sort((a, b) => isoRouteCompareReading(a.at, b.at));
  return sites;
}

int mathMax(int a, int b) => a > b ? a : b;
