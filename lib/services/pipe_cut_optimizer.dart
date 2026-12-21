import '../models/project.dart';
import '../models/segment.dart';
import 'bar_nesting.dart' show formatCutMm, kMaxCutPlanPieces;
import 'cut_list_summary.dart' show cutGroupKey, segmentLabel;

/// Default stock lengths offered on the optimizer: 6 m and 12 m pipes.
const kPipeStock6mMm = 6000.0;
const kPipeStock12mMm = 12000.0;

/// Offcuts at least this long are kept as reusable remnants (mm).
const kDefaultRemnantMinMm = 300.0;

const _kFitEps = 1e-6;

/// One requested cut taken from a CUT list (or typed for a test).
class PipeCutPiece {
  final double lengthMm;
  final double diameterMm;
  final double wallMm;
  final String material;
  final String? label;
  final String? sourceId;

  const PipeCutPiece({
    required this.lengthMm,
    required this.diameterMm,
    required this.wallMm,
    required this.material,
    this.label,
    this.sourceId,
  });
}

/// Settings of one optimization run.
class PipeCutOptimizerSettings {
  final double stockLengthMm;
  final double kerfMm;
  final double endAllowanceMm;
  final double remnantMinMm;

  const PipeCutOptimizerSettings({
    required this.stockLengthMm,
    required this.kerfMm,
    this.endAllowanceMm = 0,
    this.remnantMinMm = kDefaultRemnantMinMm,
  });
}

/// Why a run cannot produce a plan. The UI maps [code] to a Polish/English
/// sentence; [details] lists the offending labels or lengths.
enum PipeCutOptimizerErrorCode {
  invalidStock,
  invalidKerf,
  invalidAllowance,
  invalidRemnantMin,
  emptyCuts,
  invalidCuts,
  oversizeCuts,
  tooManyPieces,
}

class PipeCutOptimizerException implements Exception {
  final PipeCutOptimizerErrorCode code;
  final List<String> details;

  const PipeCutOptimizerException(this.code, [this.details = const []]);

  @override
  String toString() => 'PipeCutOptimizerException($code, $details)';
}

/// A piece placed on a bar. [packedMm] is [cutMm] plus the end allowance.
class PackedPipeCut {
  final double cutMm;
  final double packedMm;
  final String? label;
  final String? sourceId;

  const PackedPipeCut({
    required this.cutMm,
    required this.packedMm,
    this.label,
    this.sourceId,
  });
}

/// One stock bar after nesting.
class PackedPipeBar {
  final List<PackedPipeCut> pieces;
  final double remainingMm;
  final int cutsCount;
  final double kerfLossMm;
  final bool remnantUsable;

  const PackedPipeBar({
    required this.pieces,
    required this.remainingMm,
    required this.cutsCount,
    required this.kerfLossMm,
    required this.remnantUsable,
  });

  double piecesMm(double endAllowanceMm) => pieces.fold<double>(
      0, (sum, p) => sum + (p.packedMm - endAllowanceMm).clamp(0, p.packedMm));
}

/// One Ø × wall × material group, already nested.
class PipeCutGroupPlan {
  final double diameterMm;
  final double wallMm;
  final String material;
  final List<PackedPipeBar> bars;

  const PipeCutGroupPlan({
    required this.diameterMm,
    required this.wallMm,
    required this.material,
    required this.bars,
  });

  int get barCount => bars.length;

  double netMm(double endAllowanceMm) =>
      bars.fold<double>(0, (sum, bar) => sum + bar.piecesMm(endAllowanceMm));

  double get remainingMm =>
      bars.fold<double>(0, (sum, bar) => sum + bar.remainingMm);

  double get kerfLossMm =>
      bars.fold<double>(0, (sum, bar) => sum + bar.kerfLossMm);

  double usableRemnantMm() => bars.fold<double>(
      0, (sum, bar) => sum + (bar.remnantUsable ? bar.remainingMm : 0));

  double scrapMm() => bars.fold<double>(
      0, (sum, bar) => sum + (bar.remnantUsable ? 0 : bar.remainingMm));
}

/// Full optimizer result. All millimetre totals are finite.
class PipeCutOptimizerResult {
  final PipeCutOptimizerSettings settings;
  final List<PipeCutGroupPlan> groups;
  final List<String> skippedInvalid;

  const PipeCutOptimizerResult({
    required this.settings,
    required this.groups,
    this.skippedInvalid = const [],
  });

  int get totalBars => groups.fold<int>(0, (sum, g) => sum + g.barCount);

  double get stockUsedMm => totalBars * settings.stockLengthMm;

  double get netMm =>
      groups.fold<double>(0, (sum, g) => sum + g.netMm(settings.endAllowanceMm));

  double get remainingMm =>
      groups.fold<double>(0, (sum, g) => sum + g.remainingMm);

  double get kerfLossMm =>
      groups.fold<double>(0, (sum, g) => sum + g.kerfLossMm);

  double get usableRemnantMm =>
      groups.fold<double>(0, (sum, g) => sum + g.usableRemnantMm());

  double get scrapMm => groups.fold<double>(0, (sum, g) => sum + g.scrapMm());

  /// Unusable leftover: short offcuts plus saw kerf, as millimetres of stock.
  double get wasteMm {
    final waste = scrapMm + kerfLossMm;
    return waste.isFinite && waste > 0 ? waste : 0;
  }

  /// Waste as a percentage of purchased stock. 0 when no bars.
  double get wastePct {
    final stock = stockUsedMm;
    if (!(stock > 0) || !stock.isFinite) return 0;
    final pct = wasteMm / stock * 100;
    return pct.isFinite ? pct : 0;
  }
}

/// Maps a project's CUT list onto optimizer pieces. Material comes from the
/// project: a CUT list is one material group.
List<PipeCutPiece> pipeCutsFromCutList({
  required Project project,
  required List<Segment> segments,
}) {
  return [
    for (final s in segments)
      PipeCutPiece(
        lengthMm: s.cutMm,
        diameterMm: s.diameterMm,
        wallMm: s.wallThicknessMm,
        material: project.materialGroup,
        label: segmentLabel(s),
        sourceId: s.id,
      ),
  ];
}

String pipeCutGroupKey(double diameterMm, double wallMm, String material) =>
    '${cutGroupKey(diameterMm, wallMm)}|${material.trim()}';

/// Readable Polish / English message for [error].
String pipeCutOptimizerErrorText(
  PipeCutOptimizerException error, {
  required bool english,
  double? stockLengthMm,
}) {
  final stock = stockLengthMm != null && stockLengthMm.isFinite
      ? formatCutMm(stockLengthMm)
      : null;
  switch (error.code) {
    case PipeCutOptimizerErrorCode.invalidStock:
      return english
          ? 'Enter a stock length greater than 0 mm.'
          : 'Podaj długość sztangi większą od 0 mm.';
    case PipeCutOptimizerErrorCode.invalidKerf:
      return english
          ? 'Kerf must be 0 mm or more.'
          : 'Szerokość rzazu musi wynosić 0 mm lub więcej.';
    case PipeCutOptimizerErrorCode.invalidAllowance:
      return english
          ? 'End allowance must be 0 mm or more.'
          : 'Naddatek na czoło musi wynosić 0 mm lub więcej.';
    case PipeCutOptimizerErrorCode.invalidRemnantMin:
      return english
          ? 'Reusable remnant length must be 0 mm or more.'
          : 'Minimalna długość resztki musi wynosić 0 mm lub więcej.';
    case PipeCutOptimizerErrorCode.emptyCuts:
      return english
          ? 'The cut list has no pieces to nest.'
          : 'Lista cięć nie zawiera odcinków do rozkroju.';
    case PipeCutOptimizerErrorCode.invalidCuts:
      final list = error.details.join(', ');
      return english
          ? 'These cuts have a zero, negative or invalid length: $list.'
          : 'Te odcinki mają zerową, ujemną albo niepoprawną długość: $list.';
    case PipeCutOptimizerErrorCode.oversizeCuts:
      final list = error.details.join(', ');
      final stockBit = stock == null ? '' : (english ? ' ($stock mm)' : ' ($stock mm)');
      return english
          ? 'These cuts are longer than the stock bar$stockBit and cannot be nested: $list. Choose a longer bar or shorten the pieces.'
          : 'Te odcinki są dłuższe niż sztanga$stockBit i nie da się ich rozkroić: $list. Wybierz dłuższą sztangę albo skróć odcinki.';
    case PipeCutOptimizerErrorCode.tooManyPieces:
      return english
          ? 'The cut list exceeds $kMaxCutPlanPieces pieces. Split the project into smaller parts.'
          : 'Lista cięć przekracza $kMaxCutPlanPieces odcinków. Podziel projekt na mniejsze części.';
  }
}

/// Nests [pieces] onto stock bars.
///
/// Algorithm: best-fit decreasing (pieces longest first, each placed on the
/// feasible bar that leaves the least remainder), then a bounded improvement
/// pass that tries to empty the sparsest bars. Equal lengths keep input
/// order, so the same list always yields the same plan.
///
/// A cut longer than the bar (after the end allowance) is rejected — this
/// optimizer does not split pieces. Zero, negative and non-finite lengths
/// are rejected with the labels of the bad rows.
PipeCutOptimizerResult optimizePipeCuts({
  required List<PipeCutPiece> pieces,
  required PipeCutOptimizerSettings settings,
  int pieceLimit = kMaxCutPlanPieces,
}) {
  _validateSettings(settings);
  if (pieceLimit < 0 || pieceLimit > kMaxCutPlanPieces) {
    throw ArgumentError.value(pieceLimit, 'pieceLimit');
  }
  if (pieces.length > pieceLimit) {
    throw const PipeCutOptimizerException(PipeCutOptimizerErrorCode.tooManyPieces);
  }

  final invalid = <String>[];
  final oversize = <String>[];
  final valid = <_IndexedPiece>[];
  for (var i = 0; i < pieces.length; i++) {
    final piece = pieces[i];
    final tag = _pieceTag(piece, i);
    if (!piece.lengthMm.isFinite || piece.lengthMm <= 0) {
      invalid.add(tag);
      continue;
    }
    if (!piece.diameterMm.isFinite ||
        piece.diameterMm <= 0 ||
        !piece.wallMm.isFinite ||
        piece.wallMm <= 0) {
      invalid.add(tag);
      continue;
    }
    final packed = piece.lengthMm + settings.endAllowanceMm;
    if (!packed.isFinite || packed > settings.stockLengthMm + _kFitEps) {
      oversize.add(
          '$tag (${formatCutMm(piece.lengthMm)} mm)');
      continue;
    }
    valid.add(_IndexedPiece(i, piece, packed));
  }

  if (oversize.isNotEmpty) {
    throw PipeCutOptimizerException(
        PipeCutOptimizerErrorCode.oversizeCuts, List.unmodifiable(oversize));
  }
  if (valid.isEmpty) {
    throw PipeCutOptimizerException(
      invalid.isEmpty
          ? PipeCutOptimizerErrorCode.emptyCuts
          : PipeCutOptimizerErrorCode.invalidCuts,
      List.unmodifiable(invalid),
    );
  }

  final order = <String>[];
  final grouped = <String, List<_IndexedPiece>>{};
  final dims = <String, PipeCutPiece>{};
  for (final item in valid) {
    final key = pipeCutGroupKey(
        item.piece.diameterMm, item.piece.wallMm, item.piece.material);
    if (!grouped.containsKey(key)) {
      order.add(key);
      grouped[key] = <_IndexedPiece>[];
      dims[key] = item.piece;
    }
    grouped[key]!.add(item);
  }

  final groups = <PipeCutGroupPlan>[];
  for (final key in order) {
    final sample = dims[key]!;
    final bars = _nestGroup(grouped[key]!, settings);
    groups.add(PipeCutGroupPlan(
      diameterMm: sample.diameterMm,
      wallMm: sample.wallMm,
      material: sample.material,
      bars: List.unmodifiable(bars),
    ));
  }

  return PipeCutOptimizerResult(
    settings: settings,
    groups: List.unmodifiable(groups),
    skippedInvalid: List.unmodifiable(invalid),
  );
}

void _validateSettings(PipeCutOptimizerSettings s) {
  if (!s.stockLengthMm.isFinite || s.stockLengthMm <= 0) {
    throw const PipeCutOptimizerException(PipeCutOptimizerErrorCode.invalidStock);
  }
  if (!s.kerfMm.isFinite || s.kerfMm < 0) {
    throw const PipeCutOptimizerException(PipeCutOptimizerErrorCode.invalidKerf);
  }
  if (!s.endAllowanceMm.isFinite || s.endAllowanceMm < 0) {
    throw const PipeCutOptimizerException(
        PipeCutOptimizerErrorCode.invalidAllowance);
  }
  if (!s.remnantMinMm.isFinite || s.remnantMinMm < 0) {
    throw const PipeCutOptimizerException(
        PipeCutOptimizerErrorCode.invalidRemnantMin);
  }
}

String _pieceTag(PipeCutPiece piece, int index) {
  final label = piece.label?.trim();
  if (label != null && label.isNotEmpty) return label;
  return '#${index + 1}';
}

class _IndexedPiece {
  final int index;
  final PipeCutPiece piece;
  final double packedMm;
  const _IndexedPiece(this.index, this.piece, this.packedMm);
}

class _OpenBar {
  final List<_IndexedPiece> pieces = [];
  double packedSum = 0;

  bool canFit(double packedMm, PipeCutOptimizerSettings s) {
    final count = pieces.length + 1;
    final sum = packedSum + packedMm;
    final endsAtStockEnd =
        (s.stockLengthMm - sum - (count - 1) * s.kerfMm).abs() < _kFitEps;
    final fitsWithScrap = sum + count * s.kerfMm <= s.stockLengthMm + _kFitEps;
    return endsAtStockEnd || fitsWithScrap;
  }

  void add(_IndexedPiece piece) {
    pieces.add(piece);
    packedSum += piece.packedMm;
  }

  double remaining(PipeCutOptimizerSettings s) {
    if (pieces.isEmpty) return s.stockLengthMm;
    final fullyConsumed =
        (s.stockLengthMm - packedSum - (pieces.length - 1) * s.kerfMm).abs() <
            _kFitEps;
    final cuts = fullyConsumed
        ? (pieces.length <= 1 ? 0 : pieces.length - 1)
        : pieces.length;
    final left = s.stockLengthMm - packedSum - cuts * s.kerfMm;
    if (!left.isFinite || left < 0) return 0;
    return left;
  }
}

List<PackedPipeBar> _nestGroup(
    List<_IndexedPiece> items, PipeCutOptimizerSettings settings) {
  final sorted = List<_IndexedPiece>.from(items)
    ..sort((a, b) {
      final byLen = b.packedMm.compareTo(a.packedMm);
      return byLen != 0 ? byLen : a.index.compareTo(b.index);
    });

  var bars = _bestFitDecreasing(sorted, settings);
  bars = _improveByEmptying(bars, settings);
  return [for (final bar in bars) _freezeBar(bar, settings)];
}

List<_OpenBar> _bestFitDecreasing(
    List<_IndexedPiece> sorted, PipeCutOptimizerSettings settings) {
  final bars = <_OpenBar>[];
  for (final piece in sorted) {
    var best = -1;
    var bestRemain = double.infinity;
    for (var i = 0; i < bars.length; i++) {
      if (!bars[i].canFit(piece.packedMm, settings)) continue;
      // Remainder if this piece is placed here — used only to rank bars.
      final trial = _OpenBar()
        ..pieces.addAll(bars[i].pieces)
        ..packedSum = bars[i].packedSum
        ..add(piece);
      final remain = trial.remaining(settings);
      if (remain < bestRemain - _kFitEps ||
          ((remain - bestRemain).abs() <= _kFitEps && (best < 0 || i < best))) {
        best = i;
        bestRemain = remain;
      }
    }
    if (best < 0) {
      final opened = _OpenBar();
      if (!opened.canFit(piece.packedMm, settings)) {
        throw PipeCutOptimizerException(
          PipeCutOptimizerErrorCode.oversizeCuts,
          ['${_pieceTag(piece.piece, piece.index)} (${formatCutMm(piece.piece.lengthMm)} mm)'],
        );
      }
      opened.add(piece);
      bars.add(opened);
    } else {
      bars[best].add(piece);
    }
  }
  return bars;
}

/// Try to empty bars, sparsest first. Bounded: at most one successful pass
/// per bar, so a 10 000-piece list stays linear in the number of bars.
List<_OpenBar> _improveByEmptying(
    List<_OpenBar> bars, PipeCutOptimizerSettings settings) {
  if (bars.length < 2) return bars;
  var improved = true;
  var guard = 0;
  final maxRounds = bars.length;
  while (improved && guard < maxRounds) {
    improved = false;
    guard++;
    final order = [for (var i = 0; i < bars.length; i++) i]
      ..sort((a, b) {
        final byCount = bars[a].pieces.length.compareTo(bars[b].pieces.length);
        if (byCount != 0) return byCount;
        return bars[a].remaining(settings).compareTo(bars[b].remaining(settings));
      });
    for (final victim in order.reversed) {
      if (bars.length < 2) break;
      final relocated = _tryEmptyBar(bars, victim, settings);
      if (relocated != null) {
        bars = relocated;
        improved = true;
        break;
      }
    }
  }
  return bars;
}

List<_OpenBar>? _tryEmptyBar(
    List<_OpenBar> bars, int victim, PipeCutOptimizerSettings settings) {
  final moving = List<_IndexedPiece>.from(bars[victim].pieces)
    ..sort((a, b) {
      final byLen = b.packedMm.compareTo(a.packedMm);
      return byLen != 0 ? byLen : a.index.compareTo(b.index);
    });
  final next = <_OpenBar>[
    for (var i = 0; i < bars.length; i++)
      if (i != victim)
        _OpenBar()
          ..pieces.addAll(bars[i].pieces)
          ..packedSum = bars[i].packedSum,
  ];
  for (final piece in moving) {
    var best = -1;
    var bestRemain = double.infinity;
    for (var i = 0; i < next.length; i++) {
      if (!next[i].canFit(piece.packedMm, settings)) continue;
      final trial = _OpenBar()
        ..pieces.addAll(next[i].pieces)
        ..packedSum = next[i].packedSum
        ..add(piece);
      final remain = trial.remaining(settings);
      if (remain < bestRemain - _kFitEps ||
          ((remain - bestRemain).abs() <= _kFitEps && (best < 0 || i < best))) {
        best = i;
        bestRemain = remain;
      }
    }
    if (best < 0) return null;
    next[best].add(piece);
  }
  return next;
}

PackedPipeBar _freezeBar(_OpenBar bar, PipeCutOptimizerSettings settings) {
  final remaining = bar.remaining(settings);
  final fullyConsumed =
      (settings.stockLengthMm - bar.packedSum - (bar.pieces.length - 1) * settings.kerfMm)
              .abs() <
          _kFitEps;
  final cuts = bar.pieces.isEmpty
      ? 0
      : fullyConsumed
          ? (bar.pieces.length <= 1 ? 0 : bar.pieces.length - 1)
          : bar.pieces.length;
  var kerfLoss = cuts * settings.kerfMm;
  if (!kerfLoss.isFinite || kerfLoss < 0) kerfLoss = 0;
  return PackedPipeBar(
    pieces: List.unmodifiable([
      for (final p in bar.pieces)
        PackedPipeCut(
          cutMm: p.piece.lengthMm,
          packedMm: p.packedMm,
          label: p.piece.label,
          sourceId: p.piece.sourceId,
        ),
    ]),
    remainingMm: remaining,
    cutsCount: cuts,
    kerfLossMm: kerfLoss,
    remnantUsable: remaining + _kFitEps >= settings.remnantMinMm && remaining > _kFitEps,
  );
}
