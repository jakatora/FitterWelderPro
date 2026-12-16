import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/quote_rounding.dart';
import 'package:cut_list_app/domain/quotes/weld_geometry.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_database.dart';

void main() {
  useTestDatabase();
  const pipe =
      QuoteJoint(id: 'a', kind: JointKind.pipeButt, odMm: 114.3, wallMm: 3.05);
  const quote = WeldQuote(
      id: 'q',
      createdAt: 1,
      updatedAt: 1,
      material: QuoteMaterial.stainless,
      joints: [
        pipe,
        QuoteJoint(id: 'b', kind: JointKind.pipeButt, odMm: 114.3, wallMm: 3.05)
      ]);
  int prep(WeldQuote q) => computeQuote(q).costOf(QuoteCostKind.prepLabour);

  test(
      'two ISO sheets and one batch give the same total at exactly half a cent',
      () {
    // 2 × (10 + 0.15 × 114.3 + 0.5 × 3.05) minutes × 75 / 60 = 71.675.
    for (final q in [
      quote,
      quote.copyWith(joints: [pipe.copyWith(count: 2)])
    ]) {
      final result = computeQuote(q);
      expect(prep(q), 7168);
      expect([result.netGrosze, result.vatGrosze, result.grossGrosze],
          [15322, 3524, 18846]);
      expect(
          prep(
              WeldQuote.fromRow(q.toRow(netGrosze: 15322, grossGrosze: 18846))),
          7168);
    }
  });

  test('older decimal documents keep the originally saved amount on reopen',
      () {
    final old = quote.copyWith(rounding: QuoteRounding.decimal);
    final loaded =
        WeldQuote.fromRow(old.toRow(netGrosze: 15321, grossGrosze: 18845));
    expect(prep(loaded), 7167);
    expect(computeQuote(loaded).grossGrosze, 18845);
  });

  test('a new copy uses exact minutes and leaves the saved original alone',
      () async {
    final dao = WeldQuoteDao();
    final old = await dao.save(quote.copyWith(rounding: QuoteRounding.decimal));
    final copy = await dao.duplicate(old, titleSuffix: '(kopia)');
    expect(prep((await dao.byId(copy.id))!), 7168);
    expect(prep((await dao.byId(old.id))!), 7167);
  });

  test('all preparation rules, quantities, metres and difficult access', () {
    final rows = [
      pipe.copyWith(
          kind: JointKind.pipeFillet, throatMm: 3, odMm: 100, count: 2),
      pipe.copyWith(
          id: 'c',
          kind: JointKind.branch,
          odMm: 40,
          wallMm: 4,
          headerOdMm: 114.3),
      pipe.copyWith(
          id: 'd', kind: JointKind.plateButt, lengthM: 1.25, wallMm: 5),
      pipe.copyWith(
          id: 'e', kind: JointKind.plateFillet, lengthM: 1.1125, throatMm: 3),
    ];
    // (13 × 2 + 27 + 25 × 1.25 + 6 × 1.1125) × 1.6 × 75 / 60 = 181.85.
    for (final joints in [rows, rows.reversed.toList()]) {
      final q = quote.copyWith(site: QuoteSite.difficult, joints: joints);
      expect(prep(q), 18185);
      expect(computeQuote(q).prepHours, closeTo(181.85 / 75, 1e-12));
    }
  });

  test('manual minutes on site, tiny differences around a tie and invalid rows',
      () {
    int value(double minutes) =>
        prep(quote.copyWith(site: QuoteSite.field, joints: [
          pipe.copyWith(prepMinutes: () => minutes),
          pipe.copyWith(id: 'invalid', wallMm: 0, prepMinutes: () => 10),
        ]));
    // 0.04 × 1.3 × 75 / 60 = 0.065
    expect(value(0.039999999999999994), 6);
    expect(value(0.04), 7);
    expect(value(0.04000000000000001), 7);
    expect(value(0), 0);
  });
}
