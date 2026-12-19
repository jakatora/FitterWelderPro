/// North-arrow mapping of the ISO notebook grid onto N/S, E/W and UP/DOWN.
///
/// The rules match the notebook compass: the arrow heading is +N; of the two
/// remaining axes the more vertical paper heading is UP (pointing toward the
/// top of the sheet) and the last axis is E (pointing toward +paper-x).
library;

import 'dart:math' as math;
import 'dart:ui' show Offset;

import '../iso_notebook/spatial_route.dart';
import 'pipe_scene.dart';

enum IsoGridAxis { i, ii, iii }

/// Paper headings of the six notebook directions, index = heading 0…5.
const List<Offset> kIsoPaperHeadings = [
  Offset(1, 0),
  Offset(0.5, -0.8660254037844387),
  Offset(-0.5, -0.8660254037844387),
  Offset(-1, 0),
  Offset(-0.5, 0.8660254037844387),
  Offset(0.5, 0.8660254037844387),
];

const List<IsoGridAxis> kIsoAxisByHeading = [
  IsoGridAxis.i,
  IsoGridAxis.iii,
  IsoGridAxis.ii,
  IsoGridAxis.i,
  IsoGridAxis.iii,
  IsoGridAxis.ii,
];

class IsoNorthMapping {
  const IsoNorthMapping({
    required this.nsAxis,
    required this.northPaper,
    required this.ewAxis,
    required this.eastPaper,
    required this.upAxis,
    required this.upPaper,
  });

  final IsoGridAxis nsAxis;
  final Offset northPaper;
  final IsoGridAxis ewAxis;
  final Offset eastPaper;
  final IsoGridAxis upAxis;
  final Offset upPaper;

  static IsoNorthMapping? fromNorthDir(int dir) {
    if (dir < 0 || dir > 5) return null;
    final nsAxis = kIsoAxisByHeading[dir];
    final northPaper = kIsoPaperHeadings[dir];

    Offset positivePaper(IsoGridAxis axis) {
      var best = kIsoPaperHeadings[0];
      var bestScore = -double.infinity;
      for (var i = 0; i < 6; i++) {
        if (kIsoAxisByHeading[i] != axis) continue;
        final v = kIsoPaperHeadings[i];
        final score = v.dx * 1.0 + (-v.dy) * 0.001;
        if (score > bestScore) {
          bestScore = score;
          best = v;
        }
      }
      return best;
    }

    final remaining =
        IsoGridAxis.values.where((axis) => axis != nsAxis).toList();
    final h0 = positivePaper(remaining[0]);
    final h1 = positivePaper(remaining[1]);
    final upAxis = h0.dx.abs() < h1.dx.abs() ? remaining[0] : remaining[1];
    final ewAxis = upAxis == remaining[0] ? remaining[1] : remaining[0];
    final upPaper = upAxis == remaining[0] ? h0 : h1;
    final eastPaper = ewAxis == remaining[0] ? h0 : h1;
    final upFinal = upPaper.dy <= 0 ? upPaper : -upPaper;

    return IsoNorthMapping(
      nsAxis: nsAxis,
      northPaper: northPaper,
      ewAxis: ewAxis,
      eastPaper: eastPaper,
      upAxis: upAxis,
      upPaper: upFinal,
    );
  }

  /// Paper heading of the positive grid direction of [axis].
  Offset positivePaperOf(IsoGridAxis axis) => switch (axis) {
        IsoGridAxis.i => kIsoPaperHeadings[0],
        IsoGridAxis.ii => kIsoPaperHeadings[5],
        IsoGridAxis.iii => kIsoPaperHeadings[4],
      };

  PipeSceneVec _worldOfPositive(IsoGridAxis axis) {
    final paper = positivePaperOf(axis);
    if (axis == nsAxis) {
      final north = paper.dx * northPaper.dx + paper.dy * northPaper.dy >= 0;
      return north ? PipeSceneVec.north : -PipeSceneVec.north;
    }
    if (axis == ewAxis) {
      final east = paper.dx * eastPaper.dx + paper.dy * eastPaper.dy >= 0;
      return east ? PipeSceneVec.east : -PipeSceneVec.east;
    }
    final up = paper.dx * upPaper.dx + paper.dy * upPaper.dy >= 0;
    return up ? PipeSceneVec.up : -PipeSceneVec.up;
  }

  /// Notebook I/II/III vector → east/north/up millimetres.
  PipeSceneVec toGeographic(IsoSpatialVector v) =>
      _worldOfPositive(IsoGridAxis.i) * v.i +
      _worldOfPositive(IsoGridAxis.ii) * v.ii +
      _worldOfPositive(IsoGridAxis.iii) * v.iii;
}

/// Closest of the six notebook headings, or null when the paper line is empty.
int? closestIsoHeading(double dx, double dy) {
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 1e-9) return null;
  final ux = dx / len, uy = dy / len;
  var best = 0;
  var bestDot = -2.0;
  for (var i = 0; i < 6; i++) {
    final h = kIsoPaperHeadings[i];
    final d = ux * h.dx + uy * h.dy;
    if (d > bestDot) {
      bestDot = d;
      best = i;
    }
  }
  // 6° matches the notebook axis tag; a looser match would invent a 3D axis
  // for a slope the fitter drew off the grid.
  if (bestDot < 0.9945218953682733) return null; // cos(6°)
  return best;
}

PipeSceneVec notebookVectorToScene(IsoSpatialVector v, IsoNorthMapping? mapping) {
  if (mapping == null) return PipeSceneVec(v.i, v.ii, v.iii);
  return mapping.toGeographic(v);
}
