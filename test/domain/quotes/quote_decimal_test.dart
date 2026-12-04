import 'dart:convert';

import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('kwoty po obu stronach pół grosza i połowa przy rabacie', () {
    expect(toGrosze(1.005), 101);
    expect(toGrosze(-1.005), -101);
    expect(toGrosze(1.004999999999), 100);
    expect(costGrosze(0.125, 8.04), 101);
    expect(costGrosze(0.125, -8.04), -101);
    expect(costGrosze(0.125, 8.039999999999), 100);
    expect(percentOf(10000, 1.005), 101);
    expect(toGrosze(double.nan), 0);
  });

  const q = WeldQuote(id: 'q', createdAt: 1, updatedAt: 1, extras: [
    QuoteExtra(
        id: 'e',
        description: 'Praca',
        quantity: 0.125,
        unit: 'h',
        unitPrice: 8.04,
        withMarkup: false),
  ]);

  test('stawka i ułamek godziny dają 1,01 netto i 1,24 brutto', () {
    final r = computeQuote(q);
    expect([r.passThroughGrosze, r.netGrosze, r.vatGrosze, r.grossGrosze],
        [101, 101, 23, 124]);
    expect(
        computeQuote(
                WeldQuote.fromRow(q.toRow(netGrosze: 101, grossGrosze: 124)))
            .netGrosze,
        101);
  });

  test('otwarcie i ponowny zapis wcześniejszej oferty zachowuje kwotę', () {
    for (final status in QuoteStatus.values) {
      final row =
          q.copyWith(status: status).toRow(netGrosze: 100, grossGrosze: 123);
      final data =
          jsonDecode(row['data_json'] as String) as Map<String, dynamic>;
      data.remove('rounding');
      row['data_json'] = jsonEncode(data);
      final saved = WeldQuote.fromRow(row);
      expect(computeQuote(saved).netGrosze, 100);
      final reopened = WeldQuote.fromRow(saved
          .copyWith(title: 'Zmiana opisu')
          .toRow(netGrosze: 100, grossGrosze: 123));
      expect(computeQuote(reopened).grossGrosze, 123);
    }
  });
}
