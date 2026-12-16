import '../../utils/decimal_parse.dart';

/// Wymiar wpisany w dzienniku: liczba (przecinek albo kropka), dopuszczalne
/// „Ø" z przodu i „mm" na końcu. Wszystko inne (np. „DN100" — DN nie jest
/// średnicą, a DN100 rury higienicznej to Ø104, nie Ø114,3) = brak.
double? parseJournalDimensionMm(String raw) {
  var t = raw.trim().toLowerCase();
  t = t.replaceFirst(RegExp(r'^(ø|⌀|φ|fi)\s*'), '');
  t = t.replaceFirst(RegExp(r'\s*mm$'), '');
  final mm = parseDecimal(t);
  return mm != null && mm > 0 ? mm : null;
}

enum BranchIssue { branch, header, wall, smallerHeader, thickWall }

/// A journal can be incomplete. Never replace a missing header with the
/// branch size or accept a known impossible pair. Only the branch counts
/// towards weld diameter inches.
BranchIssue? checkBranchDimensions({
  required String od,
  required String headerOd,
  required String wall,
  bool requireBranch = false,
}) {
  final branch = parseJournalDimensionMm(od);
  final main = parseJournalDimensionMm(headerOd);
  final t = parseJournalDimensionMm(wall);
  if (branch == null && (requireBranch || od.trim().isNotEmpty)) {
    return BranchIssue.branch;
  }
  if (main == null && headerOd.trim().isNotEmpty) return BranchIssue.header;
  if (t == null && wall.trim().isNotEmpty) return BranchIssue.wall;
  if (branch == null) return null;
  if (main != null && main < branch) return BranchIssue.smallerHeader;
  if (t != null && t * 2 >= branch) return BranchIssue.thickWall;
  return null;
}
