// Runda 4: trwałość offline, uszkodzone wiersze, eksport CSV i pozostałe
// kalkulatory. Świadome reguły (fromRow rzuca przy złym typie odcinka,
// parser ISO, DN) zostają; tu są tylko awarie i ciche złe liczby.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/hydrotest_dao.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/domain/confined_space/confined_space_gas.dart';
import 'package:cut_list_app/domain/fume/fume_inputs.dart';
import 'package:cut_list_app/domain/grinding/grinding_check.dart';
import 'package:cut_list_app/domain/hot_work/hot_work_permit.dart';
import 'package:cut_list_app/domain/instruments/instrument.dart';
import 'package:cut_list_app/domain/pwht/pwht_plan.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/models/segment.dart';
import 'package:cut_list_app/services/cut_handover.dart';
import 'package:cut_list_app/services/cut_list_csv.dart';
import 'package:cut_list_app/services/cut_list_summary.dart';
import 'package:cut_list_app/services/cut_quote_import.dart';
import 'package:cut_list_app/services/flange_catalog.dart';
import 'package:cut_list_app/services/heat_traceability.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/material_catalog.dart';
import 'package:cut_list_app/services/orbital_tig.dart';
import 'package:cut_list_app/services/piece_marks.dart';
import 'package:cut_list_app/services/quote_settings.dart';
import 'package:cut_list_app/services/scan_cut_edits.dart';
import 'package:cut_list_app/services/scan_quote_import.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:cut_list_app/services/tandem_tig_estimate.dart';

import '../support/test_account.dart';
import '../support/test_database.dart';

Segment _seg({
  String id = 's1',
  String projectId = 'p-ok',
  double diameterMm = 60.3,
  double wallMm = 2.0,
  double cutMm = 1200,
}) =>
    Segment(
      id: id,
      projectId: projectId,
      seqNo: 1,
      diameterMm: diameterMm,
      wallThicknessMm: wallMm,
      startKind: 'logical',
      startLibraryId: null,
      startValueMm: 0,
      endKind: 'logical',
      endLibraryId: null,
      endValueMm: 0,
      isoRef: 'FACE',
      isoExpr: '1200',
      isoMm: 1200,
      cutMm: cutMm,
      createdAt: 1,
      updatedAt: 1,
    );

Project _project(String id, String name) => Project(
      id: id,
      name: name,
      materialGroup: 'SS',
      diameterMm: 60.3,
      wallThicknessMm: 2.0,
      currentDiameterMm: 60.3,
      stockLengthMm: 6000,
      sawKerfMm: 1.2,
      gapMm: 0,
      createdAt: 1,
      updatedAt: 1,
    );

AiScanResult _scan() => AiScanResult(
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(material: 'A106'),
      segments: [
        AiSegment(id: 'main', toId: 'red', dn: 100, dimensionMm: 1100),
      ],
      components: [
        AiComponent(
            id: 'red', type: 'reducer', sizeLarge: 'DN100', sizeSmall: 'DN50')
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('kopie, historia i szkice skanu', () {
    test('ScanCutEdits.decode: lista, obcięty JSON i brak pól dają FormatException',
        () {
      final scan = _scan();
      for (final raw in ['[]', '{', '{"version":2}', '{"version":2,"pipe":[1,2]}']) {
        expect(
          () => ScanCutEdits.decode(raw, scan, validFitting: (_, __) => true),
          throwsFormatException,
        );
      }
    });

    test('measuredPipe odrzuca Infinity z 1e400', () {
      final measured =
          ScanPlan.measuredPipe('[1,2,3,{"s1":[50,1e400,2.0,"x"]}]', 's1');
      expect(measured, isNotNull);
      expect(measured!.dn, 50);
      expect(measured.od, isNull);
      expect(measured.wall, 2.0);
    });
  });

  group('CSV i zestawienie cięć', () {
    test('Infinity w średnicy i ściance nie wywala eksportu', () {
      final csv = buildCutListCsv(
        projectName: 'Linia',
        materialGroup: 'SS',
        stockLengthMm: 6000,
        sawKerfMm: 1.2,
        segments: [_seg(diameterMm: double.infinity)],
      );
      expect(csv, contains('—'));
      expect(csv, isNot(contains('Infinity')));
    });

    test('nieskończona sztanga nie wywala zestawienia ani tekstu', () {
      final summary = summarizeCutList(
        segments: [_seg()],
        stockLengthMm: double.nan,
        sawKerfMm: 1.2,
      );
      expect(summary.groups, isEmpty);
      expect(
        () => buildCutListText(
          projectName: 'P',
          materialGroup: 'SS',
          stockLengthMm: double.infinity,
          sawKerfMm: 1.2,
          summary: summary,
          english: false,
        ),
        returnsNormally,
      );
    });

    test('nazwa z tabulatorem i formułą nie wchodzi do Excela jako wzór', () {
      final csv = buildCutListCsv(
        projectName: '\t=HYPERLINK("x")',
        materialGroup: 'SS',
        stockLengthMm: 6000,
        sawKerfMm: 1.2,
        segments: [_seg()],
      );
      final row = csv.trimRight().split('\n').last;
      expect(row.startsWith('"\'\t=HYPERLINK'), isTrue);
    });

    test('zwykła nazwa i ISO -80+3000 zostają przy dotychczasowym cytowaniu', () {
      expect(csvQuote('CS'), 'CS');
      final csv = buildCutListCsv(
        projectName: 'Hala "B"',
        materialGroup: 'CS',
        stockLengthMm: 6000,
        sawKerfMm: 3,
        segments: [_seg()],
      );
      expect(csv, contains('"Hala ""B"""'));
    });
  });

  group('ustawienia wyceny', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await seedGuestAccount();
    });

    test('validity 1e400 nie wywala fromJson ani load', () async {
      expect(
        QuoteSettings.fromJson(jsonDecode('{"validity":1e400}')).validityDays,
        30,
      );
      SharedPreferences.setMockInitialValues({
        'quote_settings_v1': '{"validity":1e400}',
      });
      final loaded = await const QuoteSettingsStore().load();
      expect(loaded.validityDays, 30);
    });

    test('uszkodzony JSON stawek wraca do szablonu domyślnego', () async {
      SharedPreferences.setMockInitialValues({
        'quote_settings_v1': '{',
      });
      final loaded = await const QuoteSettingsStore().load();
      expect(loaded.validityDays, 30);
    });
  });

  group('baza i przepływy CUT', () {
    useTestDatabase();
    useGuestAccount();

    test('jeden uszkodzony projekt nie chowa pozostałych', () async {
      await ProjectDao().insert(_project('p-ok', 'Dobry'));
      final db = await AppDatabase.get();
      await db.insert('projects', {
        'id': 'p-bad',
        'owner_scope': 'guest',
        'name': 'Zły',
        'material_group': 'SS',
        'diameter_mm': 'sixty',
        'wall_thickness_mm': 2.0,
        'current_diameter_mm': 60.3,
        'stock_length_mm': 6000,
        'saw_kerf_mm': 1.2,
        'gap_mm': 0,
        'created_at': 2,
        'updated_at': 2,
      });
      final list = await ProjectDao().listAll();
      expect(list.map((p) => p.id), ['p-ok']);
      expect(await ProjectDao().getById('p-bad'), isNull);
      expect((await ProjectDao().getById('p-ok'))!.name, 'Dobry');
      final imported = await loadCutProjectsForImport();
      expect(imported.map((p) => p.project.id), ['p-ok']);
    });

    test('handover uszkodzonego odcinka kończy się kontrolowanym błędem',
        () async {
      await ProjectDao().insert(_project('p-cut', 'Cięcie'));
      final db = await AppDatabase.get();
      await db.insert('segments', {
        'id': 's-bad',
        'project_id': 'p-cut',
        'seq_no': 1,
        'diameter_mm': 60.3,
        'wall_thickness_mm': 2.0,
        'start_kind': 'logical',
        'start_value_mm': 0,
        'end_kind': 'logical',
        'end_value_mm': 0,
        'iso_expr': '100',
        'iso_mm': 100,
        'cut_mm': 'bad',
        'created_at': 1,
        'updated_at': 1,
      });
      final owner = await LocalRecordOwner.capture();
      await expectLater(
        CutHandover.load('p-cut', owner),
        throwsA(isA<StateError>()),
      );
    });

    test('hydrotest z tekstem w polu REAL czyta się jako brak wartości', () {
      final row = HydrotestRecord.fromRow({
        'id': 'h1',
        'pressure_start_bar': 'n/a',
        'hold_minutes': double.infinity,
        'created_at': 1,
      });
      expect(row.pressureStartBar, isNull);
      expect(row.holdMinutes, isNull);
    });

    test('uszkodzony cut_review nie wywala listy odczytów', () async {
      await IsoScanDao().insert(const IsoScanRecord(
        id: 'scan-1',
        envelopeJson: '{"result":{}}',
        createdAt: 10,
      ));
      final db = await AppDatabase.get();
      await db.update(
        'iso_scans',
        {'cut_review': '{', 'weld_numbers': '{'},
        where: 'id = ?',
        whereArgs: ['scan-1'],
      );
      final recent = await IsoScanDao().listWithReviews();
      expect(recent, hasLength(1));
      expect(() => recent.single.$2!.inputs, throwsFormatException);
      expect(recent.single.$2!.sheetCorrection, isNull);
      final sources = await IsoScanDao().quoteSources();
      expect(sources, hasLength(1));
      expect(() => sources.single.numbers.choices, throwsFormatException);
      final sheet = ScanNumberDraft.sheetFor(recent.single.$1.projectRef)!;
      final revisions = await readScanPricingRevisions({sheet});
      expect(revisions, isNotEmpty);
    });

    test('tandem z NaN grubości nie zgaduje prądu', () async {
      final estimate = await estimateTandemFromApproved(
        t1: double.nan,
        t2: 3,
        position: 'HORIZONTAL',
        jointType: 'BUTT',
        landMm: null,
        gapMm: 0,
      );
      expect(estimate.outsideA, isNull);
    });
  });

  group('kalkulatory, katalogi i moduły bezpieczeństwa', () {
    test('orbital TIG: Ø60,3 × 1,65 mm ma skończony czas i prąd', () {
      final e = estimateOrbital(odMm: 60.3, wallMm: 1.65, arcVolts: 10);
      expect(e.circumferenceMm, closeTo(3.141592653589793 * 60.3, 1e-9));
      expect(e.levelCurrentA.first.isFinite, isTrue);
      expect(e.weldTimeSec.isFinite, isTrue);
      expect(
        checkOrbitalRange(odMm: 60.3, wallMm: double.nan),
        OrbitalRange.invalidGeometry,
      );
    });

    test('katalog kołnierzy: DN100 Class 150 to 8 × 5/8, DN999 brak', () {
      expect(FlangeCatalog.lookup(100, 150)!.boltCount, 8);
      expect(FlangeCatalog.lookup(100, 150)!.boltSize, '5/8');
      expect(FlangeCatalog.lookup(999, 150), isNull);
      expect(FlangeCatalog.dnLabel(100), contains('4"'));
    });

    test('katalog materiałów: A106 B zostaje P-No 1, P91 to 15E', () {
      expect(MaterialCatalog.findByKey('A106 B')!.pNo, '1');
      expect(MaterialCatalog.findByKey('P91 / T91')!.pNo, '15E');
      expect(MaterialCatalog.findByKey('P91 / T91')!.pNoBase, 15);
    });

    test('oznaczenia sztuk: SP02-03 → SP02-04, bez cyfr brak sugestii', () {
      expect(nextPieceLabel('SP02-03'), 'SP02-04');
      expect(nextPieceLabel('ABC'), isNull);
    });

    test('PWHT odrzuca NaN grubości; P-No 1 przy 20 mm ma plan albo zwolnienie',
        () {
      expect(
        planPwht(const PwhtInput(
          code: PwhtCode.asmeB313,
          material: PwhtMaterial.p1,
          thicknessMm: double.nan,
        )),
        isNull,
      );
      final plan = planPwht(const PwhtInput(
        code: PwhtCode.asmeB313,
        material: PwhtMaterial.p1,
        thicknessMm: 20,
      ));
      expect(plan, isNotNull);
      expect(plan!.verdict, isNotNull);
    });

    test('ślady ciepła z Infinity CUT nie rzucają przy dzieleniu sztangi', () {
      final points = traceabilityPoints(
        [_seg(cutMm: double.infinity)],
        project: _project('p-ok', 'P'),
      );
      expect(points, isNotEmpty);
    });

    test('dymy: uszkodzony JSON wraca z flagą corrupt', () {
      final decoded = decodeFumeInputs('{');
      expect(decoded.corrupt, isTrue);
    });

    test('szlifowanie: NaN średnicy nie daje zielonego werdyktu', () {
      final evaluation = evaluateGrinding(
        const GrindingInput(discDiameterMm: double.nan, grinderRpm: 11000),
        now: DateTime(2026, 12, 19),
      );
      expect(evaluation.verdict, isNot(GrindingVerdict.ok));
    });

    test('przyrząd z Infinity w interwale nie dostaje fałszywego terminu', () {
      final instrument = Instrument.fromRow({
        'id': 'i1',
        'interval_months': double.infinity,
        'created_at': 1,
        'updated_at': 1,
      });
      expect(instrument.intervalMonths, 0);
      expect(instrument.dueDate, isNull);
    });

    test('prace pożarowe: NaN DGW jest odrzucany przy odczycie', () {
      expect(
        HotWorkMeasurement.fromJson({'dgw': double.nan, 'time': '10:00'}),
        isNull,
      );
    });

    test('przestrzeń zamknięta: Infinity O2 nie wchodzi do pomiaru', () {
      expect(
        CsQty.fromJson({'v': double.infinity, 'u': 'pctVol'}, CsGas.o2),
        isNull,
      );
    });
  });
}
