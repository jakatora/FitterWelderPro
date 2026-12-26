part of 'pipe_scene.dart';

/// Drawing dimensions for a Class 150 welding neck. Visual reference only.
/// https://www.welflow.com/wp-content/uploads/2022/04/ANSI-ASME-B16.5-150LB-Flanges.pdf#page=6
/// https://cnkpipefitting.com/wp-content/uploads/2026/02/ASME-B16.5-Class-150-Weld-Neck-Flange-Dimensions.pdf
/// Neither the profile nor the drilling geometry supplies a CUT dimension.
class FlangeOutline {
  final double outer, plate, hub, pitch, hole;
  const FlangeOutline(this.outer, this.plate, this.hub, this.pitch, this.hole);
  static const class150 = <int, FlangeOutline>{
    15: FlangeOutline(88.9, 11.2, 30.2, 60.45, 15.7),
    20: FlangeOutline(98.6, 12.7, 38.1, 69.85, 15.7),
    25: FlangeOutline(108, 14.2, 49.3, 79.25, 15.7),
    32: FlangeOutline(117.3, 15.7, 58.7, 88.9, 15.7),
    40: FlangeOutline(127, 17.5, 65, 98.6, 15.7),
    50: FlangeOutline(152.4, 19.1, 77.7, 120.7, 19.1),
    65: FlangeOutline(177.8, 22.4, 90.4, 139.7, 19.1),
    80: FlangeOutline(190.5, 23.9, 108, 152.4, 19.1),
    100: FlangeOutline(228.6, 23.9, 134.9, 190.5, 19.1),
    150: FlangeOutline(279.4, 25.4, 192, 241.3, 22.4),
    200: FlangeOutline(342.9, 28.4, 246.1, 298.5, 22.4),
    250: FlangeOutline(406.4, 30.2, 304.8, 362, 25.4),
    300: FlangeOutline(482.6, 31.75, 365.3, 431.8, 25.4),
  };
}

/// The node is the gasket face. [outward] points from the weld to the face,
/// regardless of which end of the pipe the operator drew first.
class WeldNeckBody {
  final PipeSceneVec outward;
  final int dn, holes;
  final double od, length, bore;
  final bool through;
  final FlangeOutline? outline;
  const WeldNeckBody._(this.outward, this.dn, this.od, this.length,
      this.through, this.outline, this.holes, this.bore);

  double get correction => through ? 0 : length;
  PipeSceneVec weld(PipeSceneVec face) => face - outward * length;

  static WeldNeckBody? resolve({
    required PipeSceneVec towardFace,
    required int? dn,
    required int? fittingDn,
    required double? od,
    required double? length,
    required bool? through,
    required double iso,
    double? wall,
    bool class150 = false,
  }) {
    final axis = towardFace.unit;
    if (axis == null ||
        dn == null ||
        dn <= 0 ||
        (fittingDn != null && dn != fittingDn) ||
        od == null ||
        !od.isFinite ||
        od <= 0 ||
        length == null ||
        !length.isFinite ||
        length <= 0 ||
        through == null ||
        !iso.isFinite ||
        iso <= (through ? length : 0)) {
      return null;
    }
    final row = class150 ? FlangeOutline.class150[dn] : null;
    if (row != null && (row.plate >= length || row.hub <= od)) return null;
    final holes =
        row == null ? 0 : FlangeCatalog.lookup(dn, 150)?.boltCount ?? 0;
    final bore = wall != null && wall.isFinite && wall > 0 && wall * 2 < od
        ? od - 2 * wall
        : od * .89;
    return WeldNeckBody._(axis, dn, od, length, through, row, holes, bore);
  }
}
