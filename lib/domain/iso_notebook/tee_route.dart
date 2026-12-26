/// Pipe indices stay bound to the original drawing even when the route
/// walks a pipe from B to A.
typedef PipeRouteStep = ({int index, bool reversed});

/// Trace an isolated tee from the incoming main leg, then the outlet,
/// then from the tee out along the branch. A pipe's drawn direction at
/// the tee identifies the through inlet, not the order of the drawing.
/// Ambiguous directions, loops or additional junctions defer to the caller.
List<PipeRouteStep>? openTeeRoute<T>({
  required List<({T a, T b})> edges,
  required bool Function(T, T) same,
  required T joint,
  required int branchIndex,
  bool Function(T)? terminalAllowed,
}) {
  final used = <int>{};
  List<PipeRouteStep>? inlet, outlet, branch;
  for (var i = 0; i < edges.length; i++) {
    final edge = edges[i];
    final enters = same(edge.b, joint);
    if (!enters && !same(edge.a, joint)) continue;
    if (enters && same(edge.a, joint)) return null;
    final path = <PipeRouteStep>[];
    var current = joint;
    var index = i;
    while (true) {
      if (!used.add(index)) return null;
      final leg = edges[index];
      final reverse = same(leg.b, current);
      if (reverse && same(leg.a, current)) return null;
      path.add((index: index, reversed: reverse));
      current = reverse ? leg.a : leg.b;
      int? next;
      for (var j = 0; j < edges.length; j++) {
        if (j == index) continue;
        final other = edges[j];
        if (!same(other.a, current) && !same(other.b, current)) continue;
        if (next != null) return null;
        next = j;
      }
      if (next == null) break;
      index = next;
    }
    if (terminalAllowed != null && !terminalAllowed(current)) return null;
    if (i == branchIndex) {
      branch = path;
    } else if (enters) {
      if (inlet != null) return null;
      inlet = [
        for (final step in path.reversed)
          (index: step.index, reversed: !step.reversed)
      ];
    } else {
      if (outlet != null) return null;
      outlet = path;
    }
  }
  if (inlet == null || outlet == null || branch == null) return null;
  return [...inlet, ...outlet, ...branch];
}
