import 'package:flutter/material.dart';
import 'package:cut_list_app/domain/fitter/fitter_calcs.dart' show PipeMaterial;
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/home_screen.dart';
import 'package:cut_list_app/services/calculation_history.dart';
import 'package:cut_list_app/services/workshop_search.dart';
import 'package:cut_list_app/widgets/fitter_measurement_diagram.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:cut_list_app/widgets/tool_registry.dart';
import '../support/test_database.dart';
import '../test_prefs.dart';

void main() {
  useTestDatabase();
  for (final lang in [AppLanguage.pl, AppLanguage.en]) {
    test('explicit OD × t, length, quantity and steel in $lang', () {
      for (final q in [
        'masa rury CS 114,3 × 6,3 mm 2 m 3 szt',
        'pipe weight 114.3mm x 6.3mm length 200 cm carbon steel 3 pcs',
        'Ile waży rura OD 114,3x6,3 mm L=2000 mm stal węglowa 3 szt.?'
      ]) {
        final h = searchTools(q, lang).single;
        expect(h.tool.id, 'pipe_weight', reason: q);
        expect(
            h.fields,
            {
              'od': '114.3',
              'wall': '6.3',
              'length': '2000',
              'qty': '3',
              'material': 'cs'
            },
            reason: q);
        expect(searchCalculation(h.tool, h.fields)!.en, endsWith('100.68 kg'));
      }
      final x =
          searchTools('Ile waży rura SS 316L 60,3 x 3,91 mm 1,001 m?', lang)
              .single;
      expect(x.fields['length'], '1001');
      expect(x.fields['material'], 'ss316');
      final y = searchTools('pipe weight 60.3 x 3.91 mm', lang).single;
      expect(needsPipeMaterial(y.tool, y.fields), isTrue);
      expect(searchCalculation(y.tool, y.fields), isNull);
    });
    test('pressure destination and slope direction survive search in $lang',
        () {
      for (final q in [
        '0,25 MPa na psi',
        'convert 0.25 MPa to psi',
        'ile to 0,25 MPa w PSI?'
      ]) {
        final h = searchTools(q, lang).single;
        expect(h.fields,
            {'tab': 'pressure', 'from': 'MPa', 'to': 'psi', 'value': '0.25'});
        expect(
            searchCalculation(h.tool, h.fields)!.en, endsWith('36.2594 psi'));
      }
      for (final q in ['spadek 1:150 na 6 m', 'fall 1 : 150 over 6000mm']) {
        final h = searchTools(q, lang).single;
        expect(h.tool.id, 'pipe_slope');
        expect(
            searchCalculation(h.tool, h.fields)!.en, endsWith('40.0 mm down'));
      }
      final h = searchTools('wznios 1,5% na 200 cm', lang).single;
      expect(searchCalculation(h.tool, h.fields)!.en, endsWith('30.0 mm up'));
    });
  }
  test(
      'reject nominal diameters, extra dimensions, incomplete units, inverted walls and pressure ranges',
      () {
    for (final q in [
      'masa rury DN50 x 3 mm',
      'waga rury 6 x 3 mm',
      'pipe weight 2 x 0.5 in',
      'pipe weight 60 x 2',
      'pipe weight 60 x 2 mm 3',
      'pipe weight 60 x 2 mm 2 pcs',
      'pipe weight 60 x 2 mm 1 m 0 pcs',
      'waga rury CS 60 x 2 mm al',
      'masa rury 60 x 2 mm 1 m 2 m',
      'waga rury 60x2mm 0m',
      'waga rury 60 x 2 mm DN50',
      'waga rury 60 x 2 mm 2-3 m',
      '6-8 bar to psi',
      '-2 bar to psi',
      '6 bar to psig',
      '1 mPa to bar',
      '6 bar to bar',
      '5 psi(g) to bar',
      'fall 1:0 over 6 m',
      'spadek 1:150 na 6',
      'spadek 1:150 na 0 m',
      'fall 2% over 3 ft',
      'spadek 1:150 na 6 m lub 7 m'
    ]) {
      expect(parseWorkshopInput(q), isNull, reason: q);
      for (final h in searchTools(q, AppLanguage.pl)) {
        expect(h.fields, isEmpty, reason: q);
      }
    }
  });
  Future<void> settle(WidgetTester t) async {
    for (int i = 0; i < 5; i++) {
      await flushTestDatabase(t);
      await t.pump(const Duration(milliseconds: 120));
    }
    await t.pumpAndSettle();
  }

  Future<void> mount(WidgetTester t, String query) async {
    seedFreshInstall();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 1900);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: HomeScreen())));
    await settle(t);
    await t.enterText(find.byType(TextField).first, query);
    await t.pumpAndSettle();
  }

  final preview = find.byKey(const ValueKey('tool-query-preview'));
  Finder field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label);
  testWidgets(
      'weight question opens an editable cross-section and only records corrected values',
      (t) async {
    await mount(t, 'masa rury CS 114,3 × 6,3 mm 2 m 3 szt');
    expect(find.textContaining('100,68\u00a0kg'), findsOneWidget);
    await t.tap(preview);
    await settle(t);
    expect(find.text('100.68 kg'), findsOneWidget);
    expect(find.textContaining('101,7\u00a0mm'), findsOneWidget);
    final diagram = find.byWidgetPredicate((w) =>
        w is FitterMeasurementDiagram &&
        w.measurement == FitterMeasurement.pipeMass);
    expect(t.widget<FitterMeasurementDiagram>(diagram).pipeWallRatio,
        closeTo(6.3 / 114.3, 1e-10));
    await t.enterText(field('Gr. ścianki t (mm)'), '60');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pipe-inside-diameter')), findsNothing);
    expect(find.text('100.68 kg'), findsNothing);
    await t.enterText(field('Gr. ścianki t (mm)'), '5');
    await t.pumpAndSettle();
    expect(t.widget<FitterMeasurementDiagram>(diagram).pipeWallRatio,
        closeTo(5 / 114.3, 1e-10));
    await t.pageBack();
    await settle(t);
    final saved = await CalculationHistory.read(LocalRecordSession.capture());
    expect(saved.single.fields['wall'], '5');
    expect(saved.single.fields['material'], 'cs');
    expect(saved.single.fields['qty'], '3');
  });
  testWidgets('missing material cannot silently choose the preset alloy',
      (t) async {
    await mount(t, 'pipe weight 60.3 x 3.91 mm 2 m');
    expect(find.textContaining('Wybierz materiał'), findsOneWidget);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await settle(t);
    expect(find.textContaining('Wybierz materiał, aby'), findsOneWidget);
    expect(find.text('11.083 kg'), findsNothing);
    await t.tap(find.byType(DropdownButtonFormField<PipeMaterial>));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('SS 316/316L ·').last);
    await t.pumpAndSettle();
    expect(find.text('11.083 kg'), findsOneWidget);
    await t.pageBack();
    await settle(t);
    expect(
        (await CalculationHistory.read(LocalRecordSession.capture()))
            .single
            .fields['material'],
        'ss316');
  });
  testWidgets(
      'pressure preview and result keep requested unit across edits and restore',
      (t) async {
    await mount(t, '0,25 MPa na psi');
    expect(find.textContaining('36,2594\u00a0psi'), findsOneWidget);
    await t.tap(preview);
    await settle(t);
    expect(t.getTopLeft(find.text('36,2594')).dy,
        lessThan(t.getTopLeft(find.text('2,5000')).dy));
    await t.enterText(field('Wartość'), '0,5');
    await t.pumpAndSettle();
    expect(find.text('72,5189'), findsOneWidget);
    await t.pageBack();
    await settle(t);
    expect(
        (await CalculationHistory.read(LocalRecordSession.capture()))
            .single
            .fields['to'],
        'psi');
  });
}
