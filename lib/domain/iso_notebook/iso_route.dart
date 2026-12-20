/// Shared ISO notebook route inputs for spooling, BOM and site checks.
///
/// Paper coordinates only decide connectivity. Lengths stay the typed ISO
/// millimetres and the CUT already computed by the cut engine — nothing here
/// invents a missing dimension from the drawn line.
library;

import 'dart:ui' show Offset;

import '../../services/iso_parser.dart';
import 'sketch_cut.dart';
import 'spatial_route.dart';

/// One straight pipe on the sketch.
class IsoRoutePipe {
  const IsoRoutePipe({
    required this.id,
    required this.label,
    required this.a,
    required this.b,
    this.iso,
    this.cutMm,
    this.dn,
    this.spatialDirection,
    this.isReference = false,
    this.needsCheck = false,
  });

  final String id;
  final String label;
  final Offset a, b;

  /// ISO expression as typed, or null when the pipe has no dimension.
  final String? iso;

  /// Saw length from the CUT engine, or null when the cut is not known.
  final double? cutMm;
  final int? dn;
  final IsoSpatialVector? spatialDirection;
  final bool isReference;
  final bool needsCheck;

  Offset get midpoint => Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
}

/// A fitting, valve, weld mark or spool break placed on the sketch.
class IsoRouteFitting {
  const IsoRouteFitting({
    required this.id,
    required this.pos,
    required this.toolName,
    this.dn,
    this.dnOut,
    this.label = '',
  });

  final String id;
  final Offset pos;
  final String toolName;
  final int? dn;
  final int? dnOut;
  final String label;
}

/// Parsed ISO millimetres, or null when the expression is missing or invalid.
double? isoRouteLengthMm(String? iso) {
  if (iso == null) return null;
  final trimmed = iso.trim();
  if (trimmed.isEmpty) return null;
  final body = trimmed.startsWith('(') && trimmed.endsWith(')')
      ? trimmed.substring(1, trimmed.length - 1)
      : trimmed;
  try {
    final mm = parseIsoExpression(body);
    return mm.isFinite ? mm : null;
  } catch (_) {
    return null;
  }
}

bool isoRouteIsShopWeld(String tool) => tool == 'weld';
bool isoRouteIsFieldWeld(String tool) => tool == 'fieldWeld';
bool isoRouteIsSpoolBreak(String tool) => tool == 'spoolBreak';
bool isoRouteIsWeldMark(String tool) =>
    isoRouteIsShopWeld(tool) || isoRouteIsFieldWeld(tool);

bool isoRouteIsAnnotation(String tool) =>
    tool == 'northArrow' || tool == 'flowArrow' || tool == 'text';

bool isoRouteIsFlange(String tool) =>
    tool == 'flange' || tool == 'blindFlange';

bool isoRouteIsValve(String tool) =>
    tool == 'gateValve' ||
    tool == 'ballValve' ||
    tool == 'checkValve' ||
    tool == 'globeValve' ||
    tool == 'butterflyValve';

/// Fittings that occupy a pipe end and need room for a weld or assembly.
bool isoRouteIsAssemblyFitting(String tool) {
  if (isoRouteIsWeldMark(tool) ||
      isoRouteIsSpoolBreak(tool) ||
      isoRouteIsAnnotation(tool) ||
      tool == 'support' ||
      tool == 'instrument') {
    return false;
  }
  return sketchIsAxialTool(tool) ||
      sketchIsPhysicalTool(tool) ||
      isoRouteIsValve(tool) ||
      isoRouteIsFlange(tool) ||
      tool == 'cap' ||
      tool == 'reducer';
}

/// Distance from [point] to the pipe centreline, and the fraction along a→b.
({double distance, double t}) isoRouteFoot(IsoRoutePipe pipe, Offset point) {
  final ab = pipe.b - pipe.a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 < 1e-9) {
    return (distance: (point - pipe.a).distance, t: 0);
  }
  final t = (((point - pipe.a).dx * ab.dx + (point - pipe.a).dy * ab.dy) / len2)
      .clamp(0.0, 1.0);
  final foot = pipe.a + ab * t;
  return (distance: (point - foot).distance, t: t);
}

int isoRouteCompareReading(Offset a, Offset b) {
  final dy = a.dy.compareTo(b.dy);
  if (dy != 0) return dy;
  return a.dx.compareTo(b.dx);
}

int isoRouteComparePipes(IsoRoutePipe a, IsoRoutePipe b) {
  final byRead = isoRouteCompareReading(a.midpoint, b.midpoint);
  if (byRead != 0) return byRead;
  return a.label.compareTo(b.label);
}

/// `SP-01`, `SP-02`, … — two digits until the tenth spool, then as needed.
String isoSpoolLabel(int indexFrom1) {
  if (indexFrom1 < 1) {
    throw ArgumentError.value(indexFrom1, 'indexFrom1', 'Spool numbers start at 1');
  }
  final digits = indexFrom1 < 100 ? 2 : indexFrom1.toString().length;
  return 'SP-${indexFrom1.toString().padLeft(digits, '0')}';
}

double isoRouteNodeDistance(Offset a, Offset b) => (a - b).distance;

bool isoRouteNear(Offset a, Offset b, double tol) =>
    isoRouteNodeDistance(a, b) <= tol;

/// Nearest pipe whose centreline is within [tol] of [point].
IsoRoutePipe? isoRouteNearestPipe(
  Iterable<IsoRoutePipe> pipes,
  Offset point,
  double tol,
) {
  IsoRoutePipe? best;
  var bestDist = tol;
  for (final pipe in pipes) {
    final foot = isoRouteFoot(pipe, point);
    if (foot.distance > bestDist) continue;
    bestDist = foot.distance;
    best = pipe;
  }
  return best;
}
