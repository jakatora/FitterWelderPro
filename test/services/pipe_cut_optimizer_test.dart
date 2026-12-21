import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/services/pipe_cut_optimizer.dart';
import 'package:cut_list_app/services/pipe_cut_optimizer_export.dart';

PipeCutPiece _p(double mm,
        {double d = 114.3,
        double w = 6.02,
        String mat = 'SS',
        String? label}) =>
    PipeCutPiece(
      lengthMm: mm,
      diameterMm: d,
      wallMm: w,
      material: mat,
      label: label,
    );

PipeCutOptimizerSettings _s({
  double stock = 6000,
  double kerf = 3,
  double allowance = 0,
  double remnant = 300,
}) =>
    PipeCutOptimizerSettings(
      stockLengthMm: stock,
      kerfMm: kerf,
      endAllowanceMm: allowance,
      remnantMinMm: remnant,
    );

void main() {
  test('3293 + 2500 mieszczą się na jednej sztandze 6000 przy rzazie 3', () {
    // 3293 + 2500 = 5793; dwa cięcia z resztą: 5793 + 6 = 5799; zostaje 201.
    final result = optimizePipeCuts(
      pieces: [_p(3293, label: 'S01'), _p(2500, label: 'S02'), _p(1200, label: 'S03')],
      settings: _s(),
    );
    expect(result.totalBars, 2);
    expect(result.groups, hasLength(1));
    expect(result.groups.first.bars.first.pieces.map((p) => p.cutMm),
        containsAll([3293, 2500]));
    expect(result.groups.first.bars.first.remainingMm, closeTo(201, 1e-6));
    expect(result.groups.first.bars.last.remainingMm, closeTo(4797, 1e-6));
  });

  test('best-fit kładzie 900 obok 3000+2100 i zamyka sztangę 6000', () {
    final result = optimizePipeCuts(
      pieces: [
        _p(3000),
        _p(2100),
        _p(2000),
        _p(1900),
        _p(1500),
        _p(1100),
        _p(900),
        _p(600),
      ],
      settings: _s(kerf: 0),
    );
    expect(result.groups.first.bars.first.pieces.map((p) => p.cutMm).toList(),
        containsAll([3000, 2100, 900]));
    expect(result.groups.first.bars.first.remainingMm, closeTo(0, 1e-6));
    final packed = result.groups.first.bars
        .expand((b) => b.pieces.map((p) => p.cutMm))
        .toList()
      ..sort();
    expect(packed, [600, 900, 1100, 1500, 1900, 2000, 2100, 3000]);
  });

  test('grupuje osobno średnicę, ściankę i materiał', () {
    final result = optimizePipeCuts(
      pieces: [
        _p(2000, d: 114.3, w: 6.02, mat: 'SS'),
        _p(2000, d: 60.3, w: 3.91, mat: 'SS'),
        _p(2000, d: 114.3, w: 6.02, mat: 'CS'),
      ],
      settings: _s(),
    );
    expect(result.groups, hasLength(3));
    expect(result.totalBars, 3);
  });

  test('naddatek na czoło może wypchnąć odcinek na osobną sztangę', () {
    // 2990 + 10 naddatku = 3000; dwa takie + rzaz nie mieszczą się na 6000.
    final tight = optimizePipeCuts(
      pieces: [_p(2990), _p(2990)],
      settings: _s(allowance: 10, kerf: 3),
    );
    expect(tight.totalBars, 2);
    final loose = optimizePipeCuts(
      pieces: [_p(2990), _p(2990)],
      settings: _s(allowance: 0, kerf: 3),
    );
    expect(loose.totalBars, 1);
  });

  test('sztanga 12 m mieści odcinki, które na 6 m wymagają dwóch sztang', () {
    final pieces = [_p(4000), _p(4000), _p(3500)];
    final six = optimizePipeCuts(pieces: pieces, settings: _s(stock: 6000));
    final twelve = optimizePipeCuts(pieces: pieces, settings: _s(stock: 12000));
    expect(six.totalBars, 3);
    expect(twelve.totalBars, 1);
  });

  test('odcinek dłuższy niż sztanga daje czytelny błąd, bez dzielenia', () {
    expect(
      () => optimizePipeCuts(
        pieces: [_p(7000, label: 'S01'), _p(1200, label: 'S02')],
        settings: _s(),
      ),
      throwsA(isA<PipeCutOptimizerException>().having(
        (e) => e.code,
        'code',
        PipeCutOptimizerErrorCode.oversizeCuts,
      )),
    );
    try {
      optimizePipeCuts(
        pieces: [_p(7000, label: 'S01')],
        settings: _s(),
      );
    } on PipeCutOptimizerException catch (e) {
      final pl = pipeCutOptimizerErrorText(e, english: false, stockLengthMm: 6000);
      expect(pl, contains('dłuższe niż sztanga'));
      expect(pl, contains('S01'));
      expect(pl, contains('7000'));
    }
  });

  test('5998 mm przy sztandze 6000 i rzazie 3 nie mieści się', () {
    expect(
      () => optimizePipeCuts(pieces: [_p(5998)], settings: _s()),
      throwsA(isA<PipeCutOptimizerException>().having(
        (e) => e.code,
        'code',
        PipeCutOptimizerErrorCode.oversizeCuts,
      )),
    );
  });

  test('same zera i wartości ujemne kończą się błędem długości', () {
    expect(
      () => optimizePipeCuts(
        pieces: [_p(0, label: 'S01'), _p(-10, label: 'S02')],
        settings: _s(),
      ),
      throwsA(isA<PipeCutOptimizerException>().having(
        (e) => e.code,
        'code',
        PipeCutOptimizerErrorCode.invalidCuts,
      )),
    );
  });

  test('NaN i Infinity w długości są odrzucane jak zła długość', () {
    expect(
      () => optimizePipeCuts(
        pieces: [_p(double.nan, label: 'S01'), _p(double.infinity, label: 'S02')],
        settings: _s(),
      ),
      throwsA(isA<PipeCutOptimizerException>().having(
        (e) => e.code,
        'code',
        PipeCutOptimizerErrorCode.invalidCuts,
      )),
    );
  });

  test('niepoprawna sztanga, rzaz i naddatek są odrzucane', () {
    expect(
      () => optimizePipeCuts(pieces: [_p(1000)], settings: _s(stock: 0)),
      throwsA(isA<PipeCutOptimizerException>().having(
          (e) => e.code, 'code', PipeCutOptimizerErrorCode.invalidStock)),
    );
    expect(
      () => optimizePipeCuts(
          pieces: [_p(1000)], settings: _s(kerf: double.nan)),
      throwsA(isA<PipeCutOptimizerException>().having(
          (e) => e.code, 'code', PipeCutOptimizerErrorCode.invalidKerf)),
    );
    expect(
      () => optimizePipeCuts(
          pieces: [_p(1000)], settings: _s(allowance: -1)),
      throwsA(isA<PipeCutOptimizerException>().having(
          (e) => e.code, 'code', PipeCutOptimizerErrorCode.invalidAllowance)),
    );
  });

  test('pusta lista nie daje planu', () {
    expect(
      () => optimizePipeCuts(pieces: const [], settings: _s()),
      throwsA(isA<PipeCutOptimizerException>().having(
          (e) => e.code, 'code', PipeCutOptimizerErrorCode.emptyCuts)),
    );
  });

  test('limit odcinków zatrzymuje zbyt dużą listę', () {
    expect(
      () => optimizePipeCuts(
        pieces: [for (var i = 0; i < 5; i++) _p(100)],
        settings: _s(),
        pieceLimit: 4,
      ),
      throwsA(isA<PipeCutOptimizerException>().having(
          (e) => e.code, 'code', PipeCutOptimizerErrorCode.tooManyPieces)),
    );
  });

  test('ten sam zestaw daje ten sam plan (determinizm)', () {
    final pieces = [
      _p(1800, label: 'A'),
      _p(1800, label: 'B'),
      _p(900, label: 'C'),
      _p(2400, label: 'D'),
      _p(700, label: 'E'),
    ];
    String fingerprint(PipeCutOptimizerResult r) => r.groups
        .map((g) => g.bars
            .map((b) => b.pieces.map((p) => p.label).join('+'))
            .join('|'))
        .join('/');
    final a = optimizePipeCuts(pieces: pieces, settings: _s());
    final b = optimizePipeCuts(pieces: pieces, settings: _s());
    expect(fingerprint(a), fingerprint(b));
    expect(a.totalBars, b.totalBars);
  });

  test('reszta ≥ progu jest użyteczna, krótsza jest ścinkiem', () {
    final result = optimizePipeCuts(
      pieces: [_p(1200)],
      settings: _s(remnant: 300),
    );
    // 6000 − 1200 − 3 = 4797 ≥ 300 → użyteczna.
    expect(result.groups.first.bars.single.remainingMm, closeTo(4797, 1e-6));
    expect(result.groups.first.bars.single.remnantUsable, isTrue);
    expect(result.usableRemnantMm, closeTo(4797, 1e-6));
    expect(result.scrapMm, 0);

    final short = optimizePipeCuts(
      pieces: [_p(5800)],
      settings: _s(remnant: 300),
    );
    // 6000 − 5800 − 3 = 197 < 300 → ścinek.
    expect(short.groups.first.bars.single.remnantUsable, isFalse);
    expect(short.scrapMm, closeTo(197, 1e-6));
  });

  test('odpad procentowy jest skończony i nie dzieli przez zero', () {
    final result = optimizePipeCuts(pieces: [_p(1000)], settings: _s());
    expect(result.wastePct.isFinite, isTrue);
    expect(result.wasteMm.isFinite, isTrue);
    expect(result.wastePct, greaterThan(0));
  });

  test('duża lista 800 odcinków kończy się w jednym przebiegu', () {
    final pieces = [for (var i = 0; i < 800; i++) _p(400 + (i % 17) * 10)];
    final result = optimizePipeCuts(pieces: pieces, settings: _s());
    expect(result.totalBars, greaterThan(0));
    final placed =
        result.groups.fold<int>(0, (n, g) => n + g.bars.fold<int>(0, (m, b) => m + b.pieces.length));
    expect(placed, 800);
  });

  test('CSV zabezpiecza formuły i nie wypuszcza NaN', () {
    final result = optimizePipeCuts(
      pieces: [_p(1200, label: 'S01')],
      settings: _s(),
    );
    final csv = buildPipeCutOptimizerCsv(
      projectName: '=HYPERLINK("x")',
      result: result,
    );
    expect(csv, contains("'=HYPERLINK"));
    expect(csv, isNot(contains('NaN')));
    expect(csv, isNot(contains('Infinity')));
    expect(pipeCutCsvMm(double.nan), '—');
    expect(pipeCutCsvPct(double.infinity), '—');
    expect(pipeCutCsvText('-80+3000'), startsWith("'-"));
    expect(pipeCutCsvText('@cmd'), startsWith("'@"));
  });

  test('PDF planu zaczyna się od %PDF', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final result = optimizePipeCuts(
      pieces: [_p(1200, label: 'S01'), _p(800, label: 'S02')],
      settings: _s(),
    );
    final bytes = await buildPipeCutOptimizerPdf(
      projectName: 'Próba żółć',
      result: result,
    );
    expect(bytes.length, greaterThan(100));
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });
}
