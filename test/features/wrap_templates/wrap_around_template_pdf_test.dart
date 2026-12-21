import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:cut_list_app/features/wrap_templates/wrap_around_template_math.dart';
import 'package:cut_list_app/features/wrap_templates/wrap_around_template_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(pw.Font, pw.Font)> fonts() async {
    final regular =
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    final bold =
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    return (regular, bold);
  }

  WrapTemplate dn(double od) => computeWrapTemplate(WrapTemplateInput(
        mode: WrapMode.miter,
        odMm: od,
        cutAngleDeg: 45,
        divisions: 16,
      ));

  test('PDF zaczyna się od %PDF i ma poprawne bajty', () async {
    final (font, bold) = await fonts();
    final bytes = await buildWrapAroundPdf(
      dn(60.3),
      font: font,
      bold: bold,
      en: false,
      generatedAt: DateTime.utc(2026, 12, 21, 12),
      dn: 50,
    );
    expect(bytes.length, greaterThan(500));
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(String.fromCharCodes(bytes.skip(bytes.length - 6)), contains('EOF'));
  });

  test('małe DN50 mieści owijkę na jednym kaflu A4, DN200 dzieli na arkusze',
      () async {
    final small = dn(60.3);
    final large = dn(219.1);
    expect(small.circumferenceMm, lessThan(WrapPaperSpec.a4.plotWidthMm));
    expect(large.circumferenceMm, greaterThan(WrapPaperSpec.a4.plotWidthMm));

    final smallSheets = WrapPdfLayout.sheetCount(small);
    final largeSheets = WrapPdfLayout.sheetCount(large);
    expect(smallSheets, 1);
    expect(largeSheets, greaterThanOrEqualTo(3));

    final (font, bold) = await fonts();
    final smallPdf = await buildWrapAroundPdf(
      small,
      font: font,
      bold: bold,
      en: false,
      generatedAt: DateTime.utc(2026, 12, 21),
    );
    final largePdf = await buildWrapAroundPdf(
      large,
      font: font,
      bold: bold,
      en: true,
      generatedAt: DateTime.utc(2026, 12, 21),
    );
    expect(countPdfPages(smallPdf), greaterThanOrEqualTo(1 + smallSheets));
    expect(countPdfPages(largePdf), greaterThanOrEqualTo(1 + largeSheets));
    expect(countPdfPages(largePdf), greaterThan(countPdfPages(smallPdf)));
  });

  test('A3 mieści DN200 na mniejszej liczbie kafli niż A4', () {
    final large = dn(219.1);
    expect(
      WrapPdfLayout.sheetCount(large, paper: WrapPaper.a3),
      lessThan(WrapPdfLayout.sheetCount(large, paper: WrapPaper.a4)),
    );
  });
}
