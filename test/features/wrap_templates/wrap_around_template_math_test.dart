import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/features/wrap_templates/wrap_around_template_math.dart';

void main() {
  WrapTemplate miter({
    double od = 60.3,
    double angle = 45,
    int divisions = 16,
    double margin = 0,
  }) =>
      computeWrapTemplate(WrapTemplateInput(
        mode: WrapMode.miter,
        odMm: od,
        cutAngleDeg: angle,
        divisions: divisions,
        marginMm: margin,
      ));

  test('obwód to π·OD', () {
    final t = miter(od: 219.1);
    expect(t.isValid, isTrue);
    expect(t.circumferenceMm, closeTo(math.pi * 219.1, 1e-9));
  });

  test('cięcie skośne: y(0°)=0, y(180°)=OD·tg α, symetria 0/180 i 90/270', () {
    const od = 114.3;
    const angle = 45.0;
    final t = miter(od: od, angle: angle, divisions: 24);
    expect(t.isValid, isTrue);
    expect(t.yAtPhi(0), closeTo(0, 1e-9));
    expect(t.yAtPhi(180), closeTo(od * math.tan(angle * math.pi / 180), 1e-9));
    expect(t.yAtPhi(90), closeTo(t.yAtPhi(270), 1e-9));
    expect(t.yAtPhi(45), closeTo(t.yAtPhi(315), 1e-9));
    expect(t.minYMm, closeTo(0, 1e-6));
    expect(t.maxYMm, closeTo(od * math.tan(angle * math.pi / 180), 1e-4));
  });

  test('naddatek przesuwa całą krzywą o stałą', () {
    final a = miter(margin: 0);
    final b = miter(margin: 8);
    expect(b.yAtPhi(0), closeTo(a.yAtPhi(0) + 8, 1e-9));
    expect(b.yAtPhi(180), closeTo(a.yAtPhi(180) + 8, 1e-9));
  });

  test('siodło 1:1 przy 90°: y=0 na bokach, maksimum w płaszczyźnie osi', () {
    const d = 88.9;
    final t = computeWrapTemplate(const WrapTemplateInput(
      mode: WrapMode.saddle,
      odMm: d,
      headerOdMm: d,
      saddleAngleDeg: 90,
      divisions: 16,
    ));
    expect(t.isValid, isTrue);
    expect(t.yAtPhi(90), closeTo(0, 0.05));
    expect(t.yAtPhi(270), closeTo(0, 0.05));
    expect(t.yAtPhi(0), closeTo(d / 2, 0.2));
    expect(t.yAtPhi(0), closeTo(t.yAtPhi(180), 1e-6));
    expect(t.yAtPhi(90), closeTo(t.yAtPhi(270), 1e-6));
  });

  test('siodło 45° jest skończone i dodatnie', () {
    final t = computeWrapTemplate(const WrapTemplateInput(
      mode: WrapMode.saddle,
      odMm: 60.3,
      headerOdMm: 114.3,
      saddleAngleDeg: 45,
      divisions: 16,
    ));
    expect(t.isValid, isTrue);
    expect(t.maxYMm, greaterThan(t.minYMm));
    for (final p in t.samples) {
      expect(p.yMm.isFinite, isTrue);
      expect(p.yMm, greaterThanOrEqualTo(-1e-9));
    }
  });

  test('siodło ID daje inną krzywą niż OD przy tej samej ściance', () {
    const inputOd = WrapTemplateInput(
      mode: WrapMode.saddle,
      odMm: 60.3,
      wallMm: 3.91,
      headerOdMm: 114.3,
      saddleAngleDeg: 90,
      cutDiameter: WrapCutDiameter.outside,
    );
    const inputId = WrapTemplateInput(
      mode: WrapMode.saddle,
      odMm: 60.3,
      wallMm: 3.91,
      headerOdMm: 114.3,
      saddleAngleDeg: 90,
      cutDiameter: WrapCutDiameter.inside,
    );
    final od = computeWrapTemplate(inputOd);
    final id = computeWrapTemplate(inputId);
    expect(od.isValid && id.isValid, isTrue);
    expect(id.cutOdMm, closeTo(60.3 - 2 * 3.91, 1e-9));
    expect(id.maxYMm, lessThan(od.maxYMm));
    expect(id.circumferenceMm, closeTo(od.circumferenceMm, 1e-9));
  });

  test('kolano 90° / 3 spoiny: kąt cięcia 15°, szablon jak miter 15°', () {
    const od = 168.3;
    final t = computeWrapTemplate(const WrapTemplateInput(
      mode: WrapMode.segmentedBend,
      odMm: od,
      bendAngleDeg: 90,
      welds: 3,
      radiusMm: 1.5 * od,
      divisions: 16,
    ));
    expect(t.isValid, isTrue);
    expect(t.cutAngleDeg, closeTo(15, 1e-9));
    expect(t.bend!.jointDeflectionDeg, closeTo(30, 1e-9));
    expect(t.yAtPhi(180), closeTo(od * math.tan(15 * math.pi / 180), 1e-6));
    expect(t.bend!.midCount, 2);
    expect(t.bend!.halfThroatMm, greaterThan(0));
    expect(t.yAtPhi(0), closeTo(t.yAtPhi(360), 1e-9));
  });

  test('walidacja: gałąź większa od kolektora, zły kąt, za grubą ściankę', () {
    expect(
      computeWrapTemplate(const WrapTemplateInput(
        mode: WrapMode.saddle,
        odMm: 114.3,
        headerOdMm: 60.3,
        saddleAngleDeg: 90,
      )).issues,
      contains(WrapIssue.branchExceedsHeader),
    );
    expect(
      computeWrapTemplate(const WrapTemplateInput(
        mode: WrapMode.miter,
        odMm: 60.3,
        cutAngleDeg: 75,
      )).issues,
      contains(WrapIssue.cutAngle),
    );
    expect(
      computeWrapTemplate(const WrapTemplateInput(
        mode: WrapMode.saddle,
        odMm: 60.3,
        wallMm: 40,
        headerOdMm: 114.3,
      )).issues,
      contains(WrapIssue.wall),
    );
    expect(
      computeWrapTemplate(WrapTemplateInput(
        mode: WrapMode.miter,
        odMm: double.nan,
        cutAngleDeg: 45,
      )).issues,
      contains(WrapIssue.nonFinite),
    );
    expect(
      computeWrapTemplate(const WrapTemplateInput(
        mode: WrapMode.segmentedBend,
        odMm: 60.3,
        bendAngleDeg: 90,
        welds: 3,
        radiusMm: 20,
      )).issues,
      contains(WrapIssue.radiusTooSmall),
    );
  });

  test('krok co X mm daje stacje od 0 do 360', () {
    final t = computeWrapTemplate(const WrapTemplateInput(
      mode: WrapMode.miter,
      odMm: 60.3,
      cutAngleDeg: 30,
      divisions: 0,
      stepMm: 20,
    ));
    expect(t.isValid, isTrue);
    expect(t.stations.first.phiDeg, 0);
    expect(t.stations.last.phiDeg, closeTo(360, 1e-9));
    expect(t.stations.length, greaterThan(4));
  });
}
