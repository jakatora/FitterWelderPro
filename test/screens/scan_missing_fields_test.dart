import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_database.dart';
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_archive_cuts_test.dart' show openDraft, reviewFixture;

AiScanResult incompleteScan({int? dn = 100}) => AiScanResult(
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(lineNumber: 'QA-LINE-100', pipeClass: 'CL150'),
        segments: [
          AiSegment(
              id: 's1',
              dimensionMm: 1200,
              rawDimension: '1200',
              dn: dn,
              fromId: 'E1',
              toId: 'E2',
              confidence: AiConfidence.high)
        ],
        components: [
          for (final id in ['E1', 'E2'])
            AiComponent(id: id, type: 'elbow90', confidence: AiConfidence.high)
        ]);
final missingField = find.byKey(const Key('scan-next-field'));
Future<void> goMissing(WidgetTester t) async {
  expect(missingField.hitTestable(), findsOneWidget);
  await t.tap(missingField);
  await settleStorage(t);
  await t.pumpAndSettle();
}

void main() {
  useTestDatabase();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const row =
      IsoScanRecord(id: 'A-27-incomplete', envelopeJson: '{}', createdAt: 27);
  Future<void> start(WidgetTester t, AiScanResult scan) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 690);
    addTearDown(t.view.reset);
    final record = scan.titleBlock.schedule != null
        ? const IsoScanRecord(
            id: 'A-27-clear', envelopeJson: '{}', createdAt: 28)
        : scan.segments.first.dn == null
            ? const IsoScanRecord(
                id: 'A-27-od', envelopeJson: '{}', createdAt: 29)
            : row;
    await t.runAsync(() => IsoScanDao().insert(record));
    await openDraft(t, record, scan: scan);
  }

  testWidgets(
      'wall and material are actionable in order on a narrow phone, even after reopening',
      (t) async {
    final scan = incompleteScan();
    await start(t, scan);
    await goMissing(t);
    final wall = find.widgetWithText(TextField, 'Ścianka (mm)');
    expect(wall.hitTestable(), findsOneWidget);
    expect(t.testTextInput.isVisible, isTrue);
    expect(t.widget<TextField>(wall).controller!.text, isEmpty);
    t.view.viewInsets = const FakeViewPadding(bottom: 245);
    await t.pumpAndSettle();
    expect(wall.hitTestable(), findsOneWidget);
    t.testTextInput.enterText('3,6');
    await settleStorage(t);
    t.view.resetViewInsets();
    await openDraft(t, row, scan: scan);
    expect(t.widget<TextField>(wall).controller!.text, '3,6');
    await goMissing(t);
    expect(t.testTextInput.isVisible, isFalse);
    final ss = find.text('SS — nierdzewna');
    expect(ss.hitTestable(), findsOneWidget);
    expect(
        t
            .widget<ChoiceChip>(
                find.widgetWithText(ChoiceChip, 'SS — nierdzewna'))
            .selected,
        isFalse);
    await t.tap(ss);
    await settleStorage(t);
    await openDraft(t, row, scan: scan);
    expect(missingField, findsNothing);
    expect(find.text('Suma CUT: 896.0 mm'), findsOneWidget);
    expect(find.text('Gotowe do zapisu'), findsOneWidget);
  });
  testWidgets(
      'a cleared schedule value and blank weld gap do not look ready across tabs',
      (t) async {
    await start(t, reviewFixture());
    final wall = find.widgetWithText(TextField, 'Ścianka (mm)');
    await t.enterText(wall, '');
    await settleStorage(t);
    expect(find.text('Gotowe do zapisu'), findsNothing);
    await goMissing(t);
    expect(wall.hitTestable(), findsOneWidget);
    t.testTextInput.enterText('3,6');
    await settleStorage(t);
    final gap = find.widgetWithText(TextField, 'Gap (mm na spoinę)');
    await t.enterText(gap, '');
    await settleStorage(t);
    await t.tap(find.textContaining('Spoiny (').first);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('scan-return-to-gap')), findsOneWidget);
    await goMissing(t);
    expect(gap.hitTestable(), findsOneWidget);
    expect(t.testTextInput.isVisible, isTrue);
    expect(t.widget<TextField>(gap).controller!.text, isEmpty);
    t.testTextInput.enterText('2');
    await settleStorage(t);
    expect(missingField, findsNothing);
    expect(t.widget<TextField>(gap).controller!.text, '2');
    // Entering a gap cannot confirm the flange reference.
    expect(find.text('Żadne cięcie nie jest gotowe'), findsOneWidget);
    expect(find.text('Gotowe do zapisu'), findsNothing);
  });
  testWidgets('return from the bottom of a long scan with the editor offscreen',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 720);
    addTearDown(t.view.reset);
    const long =
        IsoScanRecord(id: 'A-27-long', envelopeJson: '{}', createdAt: 30);
    await t.runAsync(() => IsoScanDao().insert(long));
    await openDraft(t, long,
        scan: AiScanResult(
          sizeNotation: 'DN',
          titleBlock: AiTitleBlock(lineNumber: 'QA-80'),
          segments: [
            for (final n in List.generate(18, (i) => i))
              AiSegment(
                  id: 's$n',
                  dn: 100,
                  dimensionMm: 1200,
                  confidence: AiConfidence.high)
          ],
        ));
    final list = t.widget<ListView>(find.byType(ListView).first).controller!;
    list.jumpTo(list.position.maxScrollExtent);
    await t.pumpAndSettle();
    final wall = find.widgetWithText(TextField, 'Ścianka (mm)');
    expect(wall, findsNothing);
    await goMissing(t);
    expect(wall.hitTestable(), findsOneWidget);
    expect(t.testTextInput.isVisible, isTrue);
    expect(
        t
            .widget<TextField>(
                find.widgetWithText(TextField, 'Średnica OD (mm)'))
            .controller!
            .text,
        '114.3');
  });
  testWidgets('no diameter inferred from a missing DN or a jump', (t) async {
    await start(t, incompleteScan(dn: null));
    await goMissing(t);
    final od = find.widgetWithText(TextField, 'Średnica OD (mm)');
    expect(od.hitTestable(), findsOneWidget);
    expect(t.widget<TextField>(od).controller!.text, isEmpty);
    expect(t.testTextInput.isVisible, isTrue);
  });
}
