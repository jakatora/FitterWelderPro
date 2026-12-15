import 'iso_fitting.dart';

class MaterialItem {
  final IsoFitting? fitting;
  final double? netMassKg;
  final double? densityKgM3;
  final String? materialGroup;
  final int joiningWelds;
  final String category; // PIPE, ELB90, etc.
  final String description;
  final int? quantity;
  final double? totalLengthMm;

  /// For a fitting WITHOUT a component-library entry — a project from the ISO
  /// scanner, or a library entry deleted after the segment was saved — the
  /// stored end kind (`axial` = elbow/tee family, `nonAxial` = flange, valve,
  /// reducer…). Lets the screen describe the row in the active language.
  /// Null for pipes and for fittings resolved from the library.
  final String? endKind;

  /// Pipe OD at that fitting (kind-based rows only).
  final double? diameterMm;

  /// Centre-to-end (take-out) stored on the segment for an axial fitting —
  /// the one number that identifies it when the type is unknown.
  final double? takeoutMm;

  /// True when segments point at a library entry that no longer exists.
  final bool libraryEntryMissing;

  /// PIPE rows: stock bars this Ø × wall takes on the cut list (same nesting
  /// with kerf as the cut-list screen, PDF and CSV). Null when the project's
  /// stock length is unknown — then only the net length is known.
  final int? bars;

  /// PIPE rows: the stock bar length [bars] are counted in.
  final double? stockLengthMm;

  MaterialItem({
    required this.category,
    this.fitting,
    this.netMassKg,
    this.materialGroup,
    this.densityKgM3,
    this.joiningWelds = 0,
    required this.description,
    this.quantity,
    this.totalLengthMm,
    this.endKind,
    this.diameterMm,
    this.takeoutMm,
    this.libraryEntryMissing = false,
    this.bars,
    this.stockLengthMm,
  });
}
