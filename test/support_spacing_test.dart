import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/data/support_spacing.dart';

void main() {
  group('Długość i rozkład podpór', () {
    test('długość w metrach, mm, ze spacjami i jednostką', () {
      for (final v in [
        '12,501',
        '12.5010 m',
        '12501mm',
        '12 501 mm',
        '12\u00a0501,0 MM'
      ]) {
        expect(parseSupportLength(v).mm, 12501, reason: v);
      }
      expect(parseSupportLength('500').mm, 500000);
      expect(parseSupportLength('0,001').mm, 1);
      expect(parseSupportLength(',5').mm, 500);
      expect(parseSupportLength(''), (mm: null, error: null));
    });
    test('odrzuca przekroczenie 500 m i części mm przed zaokrągleniem', () {
      for (final v in ['500,0004', '500001 mm', '9' * 306, '9' * 309]) {
        expect(parseSupportLength(v).error, SupportLengthError.tooLong,
            reason: v);
      }
      expect(runLengthMm('9' * 306), isNull);
      for (final v in [
        '3.0004',
        '5,5 mm',
        '0.000001',
        '3.00000000000000000001'
      ]) {
        expect(parseSupportLength(v).error, SupportLengthError.fraction,
            reason: v);
      }
      for (final v in [
        '-1',
        '1 2',
        '10cm',
        '0',
        'NaN',
        '1.2.3',
        '1e2',
        '−2',
        '-0.1 m'
      ]) {
        expect(parseSupportLength(v).error, SupportLengthError.invalid,
            reason: v);
      }
    });
    test('oba końce, przęsła i brak skumulowanego błędu zaokrąglenia', () {
      expect(SupportLayout.calculate(6000, 3000)!.positions, [0, 3000, 6000]);
      expect(SupportLayout.calculate(6001, 3000)!.positions,
          [0, 2000, 4001, 6001]);
      expect(SupportLayout.calculate(12501, 3000)!.positions,
          [0, 2500, 5000, 7501, 10001, 12501]);
      expect(SupportLayout.calculate(1, 3000)!.positions, [0, 1]);
      expect(SupportLayout.calculate(0, 3000), isNull);
      expect(SupportLayout.calculate(10, 0), isNull);
      expect(SupportLayout.calculate(500001, 3000), isNull);
    });
    test('wszystkie średnice, media i zapas po obu stronach granicy przęsła',
        () {
      for (final s in kSupportSpans) {
        for (final water in [true, false]) {
          for (final margin in [0.0, 10.0]) {
            final limit = maxSupportSpacingMm(s.dn,
                liquidFilled: water, ownMarginPct: margin);
            for (final n in [1, 2, 9, 23]) {
              for (final delta in [-1, 0, 1]) {
                final mm = limit * n + delta;
                final layout = SupportLayout.calculate(mm, limit)!;
                final p = layout.positions;
                expect(layout.spans, n + (delta > 0 ? 1 : 0));
                expect(layout.intermediate, p.length - 2);
                expect(p.first, 0);
                expect(p.last, mm);
                expect(layout.longestMm, lessThanOrEqualTo(limit));
                expect(
                    layout.longestMm - layout.shortestMm, lessThanOrEqualTo(1));
                for (var i = 1; i < p.length; i++) {
                  expect(p[i] - p[i - 1],
                      inInclusiveRange(layout.shortestMm, layout.longestMm));
                }
              }
            }
          }
        }
      }
    });
  });

  group('support spacing table', () {
    test('covers DN15 through DN600', () {
      expect(kSupportSpans.first.dn, 15);
      expect(kSupportSpans.last.dn, 600);
    });

    test('DN strictly increases', () {
      for (var i = 1; i < kSupportSpans.length; i++) {
        expect(kSupportSpans[i].dn > kSupportSpans[i - 1].dn, isTrue);
      }
    });

    test('vapor spacing is always ≥ water spacing (empty pipe lighter)', () {
      for (final s in kSupportSpans) {
        expect(s.vaporMm >= s.waterMm, isTrue,
            reason: 'DN${s.dn}: vapor ${s.vaporMm} < water ${s.waterMm}');
      }
    });

    test('every spacing is positive and within real-world bounds', () {
      for (final s in kSupportSpans) {
        expect(s.vaporMm > 1000 && s.vaporMm <= 12800, isTrue);
        expect(s.waterMm > 1000 && s.waterMm <= 12800, isTrue);
      }
    });
  });

  group('closestSpanByDn', () {
    test('exact match returns that row', () {
      expect(closestSpanByDn(50).dn, 50);
      expect(closestSpanByDn(150).dn, 150);
    });

    test('rounds to the nearest tabulated DN', () {
      expect(closestSpanByDn(70).dn, 65);
      expect(closestSpanByDn(110).dn, 100);
      // DN125 jest w tabeli MSS SP-58 (NPS 5).
      expect(closestSpanByDn(120).dn, 125);
    });

    test('clamps to bounds', () {
      expect(closestSpanByDn(5).dn, 15);
      expect(closestSpanByDn(1000).dn, 600);
    });
  });

  group('reference data integrity', () {
    test('every support type carries description and placement note', () {
      for (final t in kSupportTypes) {
        expect(t.namePl.isNotEmpty, isTrue);
        expect(t.nameEn.isNotEmpty, isTrue);
        expect(t.descPl.isNotEmpty, isTrue);
        expect(t.descEn.isNotEmpty, isTrue);
        expect(t.wherePl.isNotEmpty, isTrue);
        expect(t.whereEn.isNotEmpty, isTrue);
      }
    });

    test('placement rules are bilingual', () {
      for (final r in kPlacementRules) {
        expect(r.pl.isNotEmpty, isTrue);
        expect(r.en.isNotEmpty, isTrue);
      }
    });
  });
}
