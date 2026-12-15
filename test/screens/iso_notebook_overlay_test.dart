import 'dart:ui';

import 'package:cut_list_app/screens/iso_notebook_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Catalogue radius requires a consistent recorded elbow take-out', () {
    expect(isoMatchedElbowRadiusMm(50, 'lr90', 76), 76);
    expect(isoMatchedElbowRadiusMm(50, 'lr90', 100), isNull);
    expect(isoMatchedElbowRadiusMm(50, 'lr90', null), isNull);
    expect(isoMatchedElbowRadiusMm(50, 'sr45', 0), isNull);
    final cte45 = isoStandardElbowCteMm(100, 'lr45');
    expect(isoMatchedElbowRadiusMm(100, 'lr45', cte45), 152);
  });

  test('Elbow warning distinguishes a missing DN from a missing take-out', () {
    String? warning(int? dn, int? cte, {bool en = false}) =>
        isoElbowWarning(dn: dn, cteMm: cte, english: en);
    expect(warning(null, 100), 'Brak DN');
    expect(warning(null, 100, en: true), 'Missing DN');
    expect(warning(null, null), 'Brak DN i CTE');
    expect(warning(null, 0, en: true), 'Missing DN and CTE');
    expect(warning(50, null), 'Brak CTE');
    expect(warning(50, -1, en: true), 'Missing CTE');
    expect(warning(50, 76), isNull);
  });

  test('Keep pipe ends and crossings clear of fixed panels after pan and zoom', () {
    const panel = Rect.fromLTWH(0, 180, 184, 110);
    bool covered(Offset a, Offset b, {double scale = 1,
        Offset offset = Offset.zero, bool insulated = false}) =>
        isoOverlayObscuresPipe(panel, a, b, scale: scale, offset: offset,
            insulated: insulated);
    expect(covered(const Offset(140, 200), const Offset(224, 200)), isTrue);
    expect(covered(const Offset(210, 230), const Offset(-25, 230)), isTrue);
    expect(covered(const Offset(90, 150), const Offset(90, 320)), isTrue);
    expect(covered(const Offset(140, 100), const Offset(260, 200)), isFalse);
    expect(covered(const Offset(220, 207), const Offset(220, 207)), isFalse);
    expect(covered(const Offset(200, 200), const Offset(220, 200),
        scale: .5, offset: const Offset(5, 85)), isTrue);
    expect(covered(const Offset(193, 230), const Offset(254, 230)), isFalse);
    expect(covered(const Offset(193, 230), const Offset(254, 230), insulated:true), isTrue);
  });

  test('The ISO summary cannot cover the leading 1 of 1500', () {
    const panel = Rect.fromLTWH(0, 266, 184, 110);
    const label = Rect.fromLTWH(170, 278, 36, 18);
    expect(
        isoOverlayObscuresLabels(panel, [label], scale: 1, offset: Offset.zero),
        isTrue);
    expect(
        isoOverlayObscuresLabels(panel, [label],
            scale: 1, offset: const Offset(24, 0)),
        isFalse);
  });

  test('The legend follows painted labels through zoom and pan', () {
    const panel = Rect.fromLTWH(320, 288, 80, 88);
    const label = Rect.fromLTWH(108, 107, 38, 18);
    const shift = Offset(60, 75);
    expect(isoOverlayObscuresLabels(panel, [label], scale: 1, offset: shift),
        isFalse);
    expect(isoOverlayObscuresLabels(panel, [label], scale: 2, offset: shift),
        isTrue);
    expect(isoOverlayObscuresLabels(panel, [], scale: 2, offset: shift),
        isFalse);
  });
}
