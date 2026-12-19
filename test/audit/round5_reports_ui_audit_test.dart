// Runda 5: generatory PDF/CSV, raporty i stabilność pozostałych ekranów.
// Każdy test dokumentuje potwierdzony błąd — bez zmian kosmetycznych.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:cut_list_app/database/hydrotest_dao.dart';
import 'package:cut_list_app/domain/instruments/instrument.dart';
import 'package:cut_list_app/domain/passivation/passivation_record.dart';
import 'package:cut_list_app/domain/qualification/certificate_status.dart';
import 'package:cut_list_app/domain/qualification/welder_certificate.dart';
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/domain/weld_journal/coupon_entry.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/models/segment.dart';
import 'package:cut_list_app/screens/hydrotest_screen.dart';
import 'package:cut_list_app/services/coupon_log_export.dart';
import 'package:cut_list_app/services/hydrotest_export.dart';
import 'package:cut_list_app/services/instrument_export.dart';
import 'package:cut_list_app/services/material_list_builder.dart';
import 'package:cut_list_app/services/passivation_export.dart';
import 'package:cut_list_app/services/pdf_export_service.dart';
import 'package:cut_list_app/services/qualification_export.dart';
import 'package:cut_list_app/services/quote_export.dart';
import 'package:cut_list_app/services/quote_settings.dart';
import 'package:cut_list_app/services/weld_journal_export.dart';
import 'package:cut_list_app/services/wrap_template_pdf.dart';
import 'package:cut_list_app/utils/decimal_input_text.dart';
import 'package:cut_list_app/utils/decimal_parse.dart';

import '../support/test_account.dart';
import '../support/test_database.dart';

pw.Font _font([String name = 'Roboto-Regular.ttf']) => pw.Font.ttf(
    ByteData.sublistView(File('assets/fonts/$name').readAsBytesSync()));

Project _project({
  String name = 'Łącznik żółć',
  double stock = 6000,
  double kerf = 3,
  double gap = 0,
  double od = 114.3,
  double wall = 6.02,
}) =>
    Project(
      id: 'p-r5',
      name: name,
      materialGroup: 'SS',
      diameterMm: od,
      wallThicknessMm: wall,
      currentDiameterMm: od,
      stockLengthMm: stock,
      sawKerfMm: kerf,
      gapMm: gap,
      createdAt: 0,
      updatedAt: 0,
    );

Segment _seg({
  double cut = 1200,
  double od = 114.3,
  double wall = 6.02,
}) =>
    Segment(
      id: 's-r5',
      projectId: 'p-r5',
      seqNo: 1,
      diameterMm: od,
      wallThicknessMm: wall,
      startKind: 'logical',
      startLibraryId: null,
      startValueMm: 0,
      endKind: 'logical',
      endLibraryId: null,
      endValueMm: 0,
      isoRef: 'FACE',
      isoExpr: '1200',
      isoMm: cut,
      cutMm: cut,
      createdAt: 0,
      updatedAt: 0,
    );

WeldJournalRecord _weld({String notes = '', String weldNo = 'W-001'}) =>
    WeldJournalRecord(weldNo: weldNo, notes: notes, status: 'PENDING');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CSV — wstrzykiwanie formuł i puste listy', () {
    test('escapeCsvField oznacza komórki zaczynające się od = + - @', () {
      expect(escapeCsvField('=1+1'), "'=1+1");
      expect(escapeCsvField('+CMD'), "'+CMD");
      expect(escapeCsvField('-80+3000'), "'-80+3000");
      expect(escapeCsvField('@SUM(A1)'), "'@SUM(A1)");
      expect(escapeCsvField('W-001'), 'W-001');
      expect(escapeCsvField('60,3'), '60,3');
      expect(escapeCsvField(''), '');
    });

    test('dziennik spoin nie oddaje formuły z uwag do Excela', () {
      final csv = buildWeldJournalCsv([_weld(notes: '=1+1')]);
      expect(csv, contains("'=1+1"));
      expect(csv.contains(';=1+1;') || csv.contains(';=1+1\r'), isFalse);
    });

    test('pusta lista dziennika nadal daje BOM i nagłówek', () {
      final csv = buildWeldJournalCsv(const []);
      expect(csv.startsWith(kUtf8Bom), isTrue);
      expect(csv, contains(weldJournalCsvHeaders.first));
    });

    test('rejestry uprawnień, przyrządów, pasywacji i kuponów też chronią CSV',
        () {
      final cert = WelderCertificate(
        id: 'c1',
        standard: QualificationStandard.iso9606_1,
        welderStamp: '=HYPERLINK("http://x")',
        certNo: 'PL-001',
        examiner: 'UDT',
        testDate: DateTime(2026, 1, 10),
        processes: '141',
        thicknessMinMm: double.nan,
        thicknessMaxMm: 6,
        createdAt: 0,
        updatedAt: 0,
      );
      final evaluation = evaluateCertificate(cert,
          asOf: DateTime(2026, 9, 26), journalWelds: const []);
      final qual = buildQualificationCsv([evaluation]);
      expect(qual, contains("'=HYPERLINK"));
      expect(qual.contains('NaN'), isFalse);

      final instruments = buildInstrumentCsv([
        const Instrument(
          id: 'i1',
          name: '@SUM(A1)',
          createdAt: 0,
          updatedAt: 0,
        ),
      ], DateTime(2026, 9, 26));
      expect(instruments, contains("'@SUM(A1)"));

      const passivation = PassivationRecord(
        id: 'p1',
        date: '2026-01-01',
        line: 'L1',
        notes: '+1+1',
        dwellMin: double.nan,
        tempC: 18.5,
        rinseUsCm: double.infinity,
        createdAt: 0,
        updatedAt: 0,
      );
      final passCsv = buildPassivationCsv([passivation]);
      expect(passCsv, contains("'+1+1"));
      expect(passCsv.contains('NaN'), isFalse);
      expect(passCsv.contains('Infinity'), isFalse);

      final coupons = buildCouponLogCsv([
        const CouponEntry(
          id: 'c1',
          date: '2026-09-20',
          welder: 'JK-12',
          machine: 'M-3',
          size: '2"',
          result: 'OK',
          notes: '=1+1',
          o2Ppm: double.nan,
        ),
      ]);
      expect(coupons, contains("'=1+1"));
      expect(coupons.contains('NaN'), isFalse);
    });

    test('polskie znaki w CSV dziennika zostają bez zmian', () {
      final csv = buildWeldJournalCsv([
        _weld(notes: 'grań OK, Ścieżka żółć'),
      ]);
      expect(csv, contains('grań OK, Ścieżka żółć'));
    });
  });

  group('PDF i raporty — puste listy, NaN, uszkodzone pola', () {
    test('lista cięć PDF buduje się dla pustej listy i dla NaN w sztandze',
        () async {
      final theme = pw.ThemeData.withFont(base: _font(), bold: _font());
      final empty = await PdfExportService.buildCutListPdf(
        project: _project(),
        segments: const [],
        generatedAt: DateTime(2026, 1, 1),
        theme: theme,
      );
      expect(empty.length, greaterThan(100));

      final nanStock = await PdfExportService.buildCutListPdf(
        project: _project(stock: double.nan, kerf: double.infinity),
        segments: [_seg(od: double.nan, wall: double.nan)],
        generatedAt: DateTime(2026, 1, 1),
        theme: theme,
      );
      expect(nanStock.length, greaterThan(100));
    });

    test('lista materiałowa nie rzuca przy NaN średnicy i ścianki', () {
      final items = MaterialListBuilder.pipeItems(
        [_seg(od: double.nan, wall: double.nan)],
        project: _project(stock: double.nan),
      );
      expect(items, isNotEmpty);
      expect(items.first.description, contains('—'));
    });

    test('protokół hydrotestu drukuje kreskę zamiast NaN', () async {
      expect(formatHydrotestValue(double.nan), '—');
      expect(formatHydrotestPressure(double.infinity), '—');
      expect(formatHydrotestHold(double.nan), '—');
      expect(formatHydrotestLength(double.nan), '—');
      expect(formatHydrotestMagnitude(double.nan), '—');

      final bytes = await HydrotestExport.buildPdf(
        record: HydrotestRecord(
          id: 'r-nan',
          systemName: 'WFI-101',
          date: '2026-01-01',
          gauge: 'M-12',
          pressureStartBar: double.nan,
          pressureEndBar: double.infinity,
          temperatureC: double.nan,
          holdMinutes: double.nan,
          result: kHydrotestPass,
          witness: 'JK',
          odMm: double.nan,
          wallMm: 3.91,
          lineLengthMm: double.nan,
          designBar: 10,
          factor: 1.5,
          testPressureBar: 15,
          volumeL: double.nan,
          notes: '',
          createdAt: 0,
        ),
        font: _font(),
        generatedAt: DateTime(2026, 1, 1),
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    });

    test('PDF pasywacji nie pada na niefinitywnej liczbie', () async {
      const rec = PassivationRecord(
        id: 'p-nan',
        date: '2026-01-01',
        line: 'L1',
        dwellMin: double.nan,
        tempC: double.infinity,
        rinseUsCm: 1.2,
        createdAt: 0,
        updatedAt: 0,
      );
      final doc = await PassivationExport.buildPdfDocument(
        records: [rec],
        font: _font(),
        boldFont: _font('Roboto-Bold.ttf'),
        generatedAt: DateTime(2026, 1, 1),
      );
      expect(String.fromCharCodes((await doc.save()).take(5)), '%PDF-');
    });

    test('szablon owijany odrzuca NaN bez UnsupportedError', () {
      expect(WrapTileLayout.sheetCount(double.nan, 100), 1);
      expect(
        () => WrapTileLayout(double.nan, 10),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => WrapTileLayout(100, double.infinity),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('pusta oferta PDF renderuje się z polskimi znakami', () async {
      const quote = WeldQuote(
        id: 'q-empty',
        number: 'WYC/2026/099',
        title: 'Kolektor żółć',
        client: 'Ścieżka Sp. z o.o.',
        createdAt: 1,
        updatedAt: 1,
      );
      final doc = QuoteExport.buildPdfDocument(
        quote: quote,
        result: computeQuote(quote),
        settings: const QuoteSettings(
            company: QuoteCompany(name: 'Spaw-Mont Łódź')),
        internal: false,
        en: false,
        font: _font(),
        boldFont: _font('Roboto-Bold.ttf'),
        generatedAt: DateTime(2026, 1, 2),
      );
      expect(String.fromCharCodes((await doc.save()).take(5)), '%PDF-');
    });

    test('decimalDisplayText i parseDecimal obsługują NaN i polski przecinek',
        () {
      expect(decimalDisplayText(double.nan), '—');
      expect(decimalDisplayText(60.3, stripTrailingZero: true), '60.3');
      expect(finiteOr(double.nan, 6000), 6000);
      expect(parseDecimal('60,3'), 60.3);
      expect(parseDecimal('114,3'), 114.3);
      expect(parseDecimal(''), isNull);
      expect(parseDecimal('NaN'), isNull);
    });
  });

  group('UI — uszkodzone wymiary i mounted po pickerze daty', () {
    useTestDatabase();
    useGuestAccount();

    testWidgets(
        'arkusz zapisu hydrotestu nie woła setState po dispose pickera daty',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 5000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: const MaterialApp(home: HydrotestScreen()),
      ));
      for (var i = 0; i < 3; i++) {
        await flushTestDatabase(tester);
        await tester.pump();
      }
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byWidgetPredicate((w) =>
              w is TextField && w.decoration?.labelText == 'Design pressure (bar)'),
          '10');
      await tester.pump();
      await tester.ensureVisible(find.text('Save test'));
      await tester.tap(find.text('Save test'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Pick date').first);
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);

      // Zdejmij ekran spod otwartego pickera i dopiero potem zatwierdź datę.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      final ok = find.text('OK');
      if (ok.evaluate().isNotEmpty) {
        await tester.tap(ok);
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
    });
  });
}
