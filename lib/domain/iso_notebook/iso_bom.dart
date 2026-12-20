/// Deterministic bill of materials from a drawn ISO notebook route.
///
/// Pipe quantities are CUT totals already produced by the cut engine. Flange
/// gaskets and bolt kits are estimated only when DN is known; a missing DN
/// never invents a fastener size. Bolt counts come from ASME B16.5, which the
/// notebook already uses for Class 150 take-outs when PN / Class is not drawn.
library;

import '../../services/flange_catalog.dart';
import 'iso_route.dart';
import 'iso_spool_plan.dart';
import 'sketch_cut.dart';

class IsoBomPipeRow {
  const IsoBomPipeRow({
    required this.dnLabel,
    required this.dn,
    required this.pieceCount,
    required this.cutMm,
    required this.incompleteCount,
  });

  final String dnLabel;
  final int? dn;
  final int pieceCount;
  final double cutMm;
  final int incompleteCount;

  double get cutM => cutMm / 1000.0;
}

class IsoBomFittingRow {
  const IsoBomFittingRow({
    required this.toolName,
    required this.descriptionPl,
    required this.descriptionEn,
    required this.dnLabel,
    required this.dn,
    required this.quantity,
  });

  final String toolName;
  final String descriptionPl;
  final String descriptionEn;
  final String dnLabel;
  final int? dn;
  final int quantity;
}

class IsoBomFastenerRow {
  const IsoBomFastenerRow({
    required this.dn,
    required this.pairCount,
    required this.gasketCount,
    required this.boltKitCount,
    required this.boltsPerKit,
    required this.boltSize,
    required this.ratingLabel,
    required this.unknownDnPairs,
  });

  final int? dn;
  final int pairCount;
  final int gasketCount;
  final int boltKitCount;
  final int? boltsPerKit;
  final String? boltSize;
  final String ratingLabel;
  final int unknownDnPairs;
}

class IsoBomWeldRow {
  const IsoBomWeldRow({
    required this.shopCount,
    required this.fieldCount,
  });

  final int shopCount;
  final int fieldCount;
  int get total => shopCount + fieldCount;
}

class IsoBom {
  const IsoBom({
    required this.pipes,
    required this.fittings,
    required this.fasteners,
    required this.welds,
    required this.spools,
  });

  final List<IsoBomPipeRow> pipes;
  final List<IsoBomFittingRow> fittings;
  final List<IsoBomFastenerRow> fasteners;
  final IsoBomWeldRow welds;
  final IsoSpoolPlan spools;

  bool get isEmpty =>
      pipes.isEmpty && fittings.isEmpty && fasteners.isEmpty && welds.total == 0;
}

String isoBomFittingName(String tool, {required bool polish}) {
  return switch (tool) {
    'elbow90' => polish ? 'Kolano 90°' : 'Elbow 90°',
    'elbow45' => polish ? 'Kolano 45°' : 'Elbow 45°',
    'tee' => polish ? 'Trójnik' : 'Tee',
    'olet' => polish ? 'Króciec / olet' : 'Olet',
    'reducer' => polish ? 'Redukcja' : 'Reducer',
    'flange' => polish ? 'Kołnierz' : 'Flange',
    'blindFlange' => polish ? 'Kołnierz zaślepiający' : 'Blind flange',
    'cap' => polish ? 'Zaślepka' : 'Cap',
    'gateValve' => polish ? 'Zawór zasuwowy' : 'Gate valve',
    'ballValve' => polish ? 'Zawór kulowy' : 'Ball valve',
    'checkValve' => polish ? 'Zawór zwrotny' : 'Check valve',
    'globeValve' => polish ? 'Zawór grzybkowy' : 'Globe valve',
    'butterflyValve' => polish ? 'Zawór motylkowy' : 'Butterfly valve',
    _ => tool,
  };
}

int? _dnOfFitting(
  IsoRouteFitting fitting,
  List<IsoRoutePipe> pipes,
  double tol,
) {
  if (fitting.dn != null) return fitting.dn;
  for (final pipe in pipes) {
    if (isoRouteNear(pipe.a, fitting.pos, tol) ||
        isoRouteNear(pipe.b, fitting.pos, tol) ||
        isoRouteFoot(pipe, fitting.pos).distance <= tol) {
      if (pipe.dn != null) return pipe.dn;
    }
  }
  return null;
}

String _dnLabel(int? dn) => dn == null ? '—' : 'DN$dn';

int _compareDn(int? a, int? b) {
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return a.compareTo(b);
}

/// Class used for the bolt-count estimate when the sketch has no PN / Class.
const int kIsoBomDefaultFlangeClass = 150;

IsoBom buildIsoBom({
  required List<IsoRoutePipe> pipes,
  List<IsoRouteFitting> fittings = const [],
  IsoSpoolPlan? spoolPlan,
  double jointTolerance = kSketchJointTolerance,
  int flangeClass = kIsoBomDefaultFlangeClass,
}) {
  final plan = spoolPlan ??
      planIsoSpools(
        pipes: pipes,
        fittings: fittings,
        jointTolerance: jointTolerance,
      );

  final pipeBuckets = <int?, ({int pieces, double cut, int incomplete})>{};
  for (final pipe in pipes) {
    if (pipe.isReference) continue;
    final dn = pipe.dn;
    final prev = pipeBuckets[dn] ?? (pieces: 0, cut: 0.0, incomplete: 0);
    final cut = pipe.cutMm;
    if (cut == null || !cut.isFinite || cut <= 0) {
      pipeBuckets[dn] = (
        pieces: prev.pieces,
        cut: prev.cut,
        incomplete: prev.incomplete + 1,
      );
    } else {
      pipeBuckets[dn] = (
        pieces: prev.pieces + 1,
        cut: prev.cut + cut,
        incomplete: prev.incomplete,
      );
    }
  }
  final pipeRows = pipeBuckets.entries
      .map((e) => IsoBomPipeRow(
            dnLabel: _dnLabel(e.key),
            dn: e.key,
            pieceCount: e.value.pieces,
            cutMm: e.value.cut,
            incompleteCount: e.value.incomplete,
          ))
      .toList()
    ..sort((a, b) => _compareDn(a.dn, b.dn));

  final fitCounts = <(String, int?), int>{};
  for (final fitting in fittings) {
    if (isoRouteIsWeldMark(fitting.toolName) ||
        isoRouteIsSpoolBreak(fitting.toolName) ||
        isoRouteIsAnnotation(fitting.toolName) ||
        fitting.toolName == 'support' ||
        fitting.toolName == 'instrument') {
      continue;
    }
    if (_impliedBomFitting(fitting.toolName) == false) continue;
    final dn = _dnOfFitting(fitting, pipes, jointTolerance);
    final key = (fitting.toolName, dn);
    fitCounts[key] = (fitCounts[key] ?? 0) + 1;
  }
  final fittingRows = fitCounts.entries
      .map((e) => IsoBomFittingRow(
            toolName: e.key.$1,
            descriptionPl: isoBomFittingName(e.key.$1, polish: true),
            descriptionEn: isoBomFittingName(e.key.$1, polish: false),
            dnLabel: _dnLabel(e.key.$2),
            dn: e.key.$2,
            quantity: e.value,
          ))
      .toList()
    ..sort((a, b) {
      final byDn = _compareDn(a.dn, b.dn);
      if (byDn != 0) return byDn;
      return a.descriptionPl.compareTo(b.descriptionPl);
    });

  final fasteners = _flangeFasteners(
    pipes: pipes,
    fittings: fittings,
    jointTolerance: jointTolerance,
    flangeClass: flangeClass,
  );

  return IsoBom(
    pipes: pipeRows,
    fittings: fittingRows,
    fasteners: fasteners,
    welds: IsoBomWeldRow(
      shopCount: plan.shopWeldCount,
      fieldCount: plan.fieldWeldCount,
    ),
    spools: plan,
  );
}

bool _impliedBomFitting(String tool) =>
    tool == 'elbow90' ||
    tool == 'elbow45' ||
    tool == 'tee' ||
    tool == 'olet' ||
    tool == 'reducer' ||
    tool == 'flange' ||
    tool == 'blindFlange' ||
    tool == 'cap' ||
    isoRouteIsValve(tool);

List<IsoBomFastenerRow> _flangeFasteners({
  required List<IsoRoutePipe> pipes,
  required List<IsoRouteFitting> fittings,
  required double jointTolerance,
  required int flangeClass,
}) {
  final flanges = [
    for (final fitting in fittings)
      if (isoRouteIsFlange(fitting.toolName)) fitting,
  ];
  if (flanges.isEmpty) return const [];

  final used = <int>{};
  final pairsByDn = <int?, int>{};
  var unknown = 0;

  int? dnOf(IsoRouteFitting fitting) =>
      _dnOfFitting(fitting, pipes, jointTolerance);

  for (var i = 0; i < flanges.length; i++) {
    if (!used.add(i)) continue;
    var partner = -1;
    for (var j = i + 1; j < flanges.length; j++) {
      if (used.contains(j)) continue;
      if (isoRouteNear(flanges[i].pos, flanges[j].pos, jointTolerance)) {
        partner = j;
        break;
      }
    }
    if (partner >= 0) used.add(partner);
    final dn = dnOf(flanges[i]) ?? (partner >= 0 ? dnOf(flanges[partner]) : null);
    if (dn == null) {
      unknown++;
      pairsByDn[null] = (pairsByDn[null] ?? 0) + 1;
    } else {
      pairsByDn[dn] = (pairsByDn[dn] ?? 0) + 1;
    }
  }

  final rows = <IsoBomFastenerRow>[];
  final keys = pairsByDn.keys.toList()..sort(_compareDn);
  for (final dn in keys) {
    final pairs = pairsByDn[dn]!;
    if (dn == null) {
      rows.add(IsoBomFastenerRow(
        dn: null,
        pairCount: pairs,
        gasketCount: 0,
        boltKitCount: 0,
        boltsPerKit: null,
        boltSize: null,
        ratingLabel: '',
        unknownDnPairs: unknown,
      ));
      continue;
    }
    final bolting = FlangeCatalog.lookup(dn, flangeClass);
    rows.add(IsoBomFastenerRow(
      dn: dn,
      pairCount: pairs,
      gasketCount: pairs,
      boltKitCount: bolting == null ? 0 : pairs,
      boltsPerKit: bolting?.boltCount,
      boltSize: bolting?.boltSize,
      ratingLabel: 'Class $flangeClass',
      unknownDnPairs: 0,
    ));
  }
  return rows;
}

String _fmtMm(double mm) {
  if (!mm.isFinite) return '—';
  final rounded = mm.roundToDouble();
  return (mm - rounded).abs() < 0.05
      ? rounded.toStringAsFixed(0)
      : mm.toStringAsFixed(1);
}

/// Compact monospace BOM used by the notebook sheet, clipboard and PDF.
List<String> isoBomTextLines(IsoBom bom, {required bool polish}) {
  final lines = <String>[];
  if (bom.spools.spools.isNotEmpty) {
    lines.add(polish ? 'SPOOLE' : 'SPOOLS');
    for (final spool in bom.spools.spools) {
      final cut = spool.cutTotalMm == null
          ? (polish ? 'CUT —' : 'CUT —')
          : 'CUT ${_fmtMm(spool.cutTotalMm!)} mm';
      lines.add(
        '  ${spool.id}  ${spool.runCount} ${polish ? "odc." : "runs"}  '
        'ISO ${_fmtMm(spool.isoTotalMm)} mm  $cut  '
        '${polish ? "kszt." : "fit."} ${spool.fittingCount}  '
        'BW ${spool.shopWeldCount}  FW ${spool.fieldWeldCount}',
      );
      if (spool.pipeLabels.isNotEmpty) {
        lines.add('       ${spool.pipeLabels.join(", ")}');
      }
    }
    lines.add('');
  }

  lines.add(polish ? 'RURY (suma CUT)' : 'PIPE (CUT total)');
  if (bom.pipes.isEmpty) {
    lines.add(polish ? '  brak potwierdzonych cięć' : '  no confirmed cuts');
  }
  for (final row in bom.pipes) {
    final incomplete = row.incompleteCount > 0
        ? (polish
            ? '  · ${row.incompleteCount} bez CUT'
            : '  · ${row.incompleteCount} without CUT')
        : '';
    lines.add(
      '  ${row.dnLabel}  ${row.pieceCount} ${polish ? "odc." : "pcs"}  '
      '${_fmtMm(row.cutMm)} mm  (${row.cutM.toStringAsFixed(3)} m)$incomplete',
    );
  }

  if (bom.fittings.isNotEmpty) {
    lines.add('');
    lines.add(polish ? 'KSZTAŁTKI I ARMATURA' : 'FITTINGS AND VALVES');
    for (final row in bom.fittings) {
      final name = polish ? row.descriptionPl : row.descriptionEn;
      lines.add('  ${row.quantity} × $name  ${row.dnLabel}');
    }
  }

  if (bom.fasteners.isNotEmpty) {
    lines.add('');
    lines.add(polish ? 'POŁĄCZENIA KOŁNIERZOWE' : 'FLANGE JOINTS');
    for (final row in bom.fasteners) {
      if (row.dn == null) {
        lines.add(polish
            ? '  ${row.pairCount} para bez DN — nie szacuję uszczelek ani śrub'
            : '  ${row.pairCount} pair without DN — gaskets and bolts not estimated');
        continue;
      }
      lines.add(polish
          ? '  DN${row.dn}: ${row.gasketCount} uszcz. · ${row.boltKitCount} kpl. śrub'
              '${row.boltsPerKit == null ? "" : " (${row.boltsPerKit} × ${row.boltSize})"}'
              '  ${row.ratingLabel}'
          : '  DN${row.dn}: ${row.gasketCount} gaskets · ${row.boltKitCount} bolt kits'
              '${row.boltsPerKit == null ? "" : " (${row.boltsPerKit} × ${row.boltSize})"}'
              '  ${row.ratingLabel}');
      if (row.boltsPerKit == null) {
        lines.add(polish
            ? '       DN spoza tabeli B16.5 — liczba śrub nieznana'
            : '       DN outside the B16.5 table — bolt count unknown');
      }
    }
  }

  lines.add('');
  lines.add(polish
      ? 'SPOINY  BW ${bom.welds.shopCount}  ·  FW ${bom.welds.fieldCount}'
      : 'WELDS  BW ${bom.welds.shopCount}  ·  FW ${bom.welds.fieldCount}');
  return lines;
}
