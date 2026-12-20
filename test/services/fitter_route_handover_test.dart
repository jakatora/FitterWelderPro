import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/models/library_component.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/models/segment.dart';
import 'package:cut_list_app/services/cut_quote_import.dart';
import 'package:cut_list_app/services/fitter_route_handover.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/quote_settings.dart';

import '../support/test_account.dart';

Project _project({
  String id = 'p1',
  String name = 'Skid 27',
  String material = 'CS',
  double gap = 3,
  String? line = 'L-101',
  String? iso = 'ISO-42',
}) =>
    Project(
      id: id,
      name: name,
      materialGroup: material,
      diameterMm: 114.3,
      wallThicknessMm: 6.02,
      currentDiameterMm: 114.3,
      stockLengthMm: 6000,
      sawKerfMm: 1,
      gapMm: gap,
      createdAt: 1,
      updatedAt: 1,
      lineNo: line,
      isoNo: iso,
      isoRev: 'B',
    );

LibraryComponent _elbow(String id) => LibraryComponent(
      id: id,
      materialGroup: 'CS',
      type: 'ELB90',
      diameterMm: 114.3,
      wallThicknessMm: 6.02,
      axisMm: 152.4,
      lengthMm: null,
      measurementMode: null,
      diameterOutMm: null,
      createdAt: 0,
      updatedAt: 0,
    );

Map<String, Object?> _seg({
  required String id,
  required String projectId,
  int seq = 1,
  double od = 114.3,
  double wall = 6.02,
  double cut = 1690,
  String start = 'e1',
  String end = 'e2',
}) =>
    {
      'id': id,
      'project_id': projectId,
      'seq_no': seq,
      'diameter_mm': od,
      'wall_thickness_mm': wall,
      'start_kind': 'axial',
      'start_library_id': start,
      'start_value_mm': 0.0,
      'end_kind': 'axial',
      'end_library_id': end,
      'end_value_mm': 0.0,
      'iso_ref': 'AXIS|AXIS',
      'iso_expr': '$cut',
      'iso_mm': cut,
      'cut_mm': cut,
      'created_at': 1,
      'updated_at': 1,
    };

Future<CutImportProject> _seedCut() async {
  await ProjectDao().insert(_project());
  await ComponentLibraryDao().insert(_elbow('e1'));
  await ComponentLibraryDao().insert(_elbow('e2'));
  await SegmentDao().insert(_seg(id: 's1', projectId: 'p1'));
  return (await loadCutProjectForHandover('p1'))!;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    await AppDatabase.configureForTesting(inMemoryDatabasePath);
    final db = await AppDatabase.get();
    for (final table in [
      'weld_quotes',
      'weld_journal',
      'segments',
      'projects',
      'component_library',
    ]) {
      await db.delete(table);
    }
  });
  tearDown(AppDatabase.clearTestingConfiguration);

  test('DN z OD katalogu, bez zgadywania sąsiedniego rozmiaru', () {
    expect(dnFromOdMm(114.3), 100);
    expect(dnFromOdMm(114.32), 100);
    expect(dnFromOdMm(double.nan), isNull);
    expect(dnFromOdMm(double.infinity), isNull);
    expect(dnFromOdMm(99), isNull);
    expect(formatJournalMm(6.02), '6.02');
    expect(formatJournalMm(double.nan), '');
    expect(formatJournalMm(null), '');
  });

  test('CUT → wycena: spoiny, pozycje i policzalny wynik bez NaN', () async {
    final data = await _seedCut();
    final draft = quoteHandoverFromCut(
      data,
      settings: const QuoteSettings(),
      english: false,
      nowMs: 10,
      number: 'WYC/2026/001',
    )!;
    expect(draft.weldCount, greaterThan(0));
    expect(draft.jointCount, greaterThan(0));
    expect(draft.quote.title, 'Skid 27');
    expect(draft.quote.joints, isNotEmpty);
    final totals = computeQuote(draft.quote);
    expect(totals.weldCount, draft.weldCount);
    expect(totals.netGrosze, isNot(isNaN));
    expect(totals.grossGrosze.isFinite, isTrue);
  });

  test('pusta lista i niefinitywne wymiary nie tworzą wyceny', () async {
    await ProjectDao().insert(_project());
    final empty = (await loadCutProjectForHandover('p1'))!;
    expect(
        quoteHandoverFromCut(empty,
            settings: const QuoteSettings(), english: false),
        isNull);

    final broken = CutImportProject(
      project: _project(),
      segments: [
        Segment(
          id: 's1',
          projectId: 'p1',
          seqNo: 1,
          diameterMm: double.nan,
          wallThicknessMm: 6.02,
          startKind: 'axial',
          startLibraryId: 'e1',
          startValueMm: 0,
          endKind: 'axial',
          endLibraryId: 'e2',
          endValueMm: 0,
          isoRef: 'AXIS|AXIS',
          isoExpr: '1690',
          isoMm: 1690,
          cutMm: 1690,
          createdAt: 1,
          updatedAt: 1,
        ),
      ],
      library: {'e1': _elbow('e1'), 'e2': _elbow('e2')},
    );
    expect(
        quoteHandoverFromCut(broken,
            settings: const QuoteSettings(), english: false),
        isNull);
    expect(
        planJournalFromCut(broken, existing: const [], newId: () => 'x').added,
        0);
  });

  test('ponowne przekazanie CUT do wyceny otwiera tę samą ofertę', () async {
    final data = await _seedCut();
    final first = quoteHandoverFromCut(
      data,
      settings: const QuoteSettings(),
      english: false,
      number: 'WYC/2026/002',
    )!;
    final saved = (await persistQuoteHandover(first))!;
    final again = quoteHandoverFromCut(
      data,
      settings: const QuoteSettings(),
      english: false,
      existingQuotes: await WeldQuoteDao().listAll(),
    )!;
    expect(again.reused, isTrue);
    expect(again.quote.id, saved.quote.id);
    expect((await WeldQuoteDao().listAll()).length, 1);
  });

  test('CUT → dziennik: W-001…, DN, ścianka, linia i ochrona przed duplikatem',
      () async {
    final data = await _seedCut();
    var n = 0;
    final plan = planJournalFromCut(
      data,
      existing: const [],
      newId: () => 'j${++n}',
    );
    expect(plan.added, greaterThan(0));
    expect(plan.toInsert.first.weldNo, 'W-001');
    expect(plan.toInsert.map((e) => e.weldNo).toSet().length, plan.added);
    expect(plan.toInsert.first.od, '114.3');
    expect(plan.toInsert.first.t, '6.02');
    expect(plan.toInsert.first.pipeName, 'L-101');
    expect(plan.toInsert.first.isoDrawing, 'ISO-42');
    expect(plan.toInsert.first.projectName, 'Skid 27');
    expect(plan.toInsert.first.notes, contains('DN100'));
    expect(plan.toInsert.first.status, WeldStatus.pending);
    await persistJournalPlan(plan);

    final second = planJournalFromCut(
      data,
      existing: await WeldJournalDao().listAll(),
      newId: () => 'dup${++n}',
    );
    expect(second.added, 0);
    expect(second.skippedDuplicates, plan.added);
    expect((await WeldJournalDao().listAll()).where((e) => !e.isDeleted),
        hasLength(plan.added));
  });

  test('dziennik pomija projekt ze spoinami ze skanu ISO', () async {
    final data = await _seedCut();
    await WeldJournalDao().insert(const WeldEntry(
      id: 'scan-1',
      weldNo: 'W-001',
      projectName: 'Skid 27',
      projectId: 'p1',
      pipeName: 'L-101',
      material: 'CS',
      od: '114.3',
      t: '6.02',
      method: '',
      welder: '',
      date: '',
      notes: 'Ze skanu ISO · DN100',
      status: WeldStatus.pending,
    ));
    final plan = planJournalFromCut(
      data,
      existing: await WeldJournalDao().listAll(),
      newId: () => 'x',
    );
    expect(plan.added, 0);
    expect(plan.skippedDuplicates, greaterThan(0));
  });

  test('skan bez spoin daje pustą wycenę, nie wyjątek', () {
    final scan = AiScanResult(
      titleBlock: AiTitleBlock(lineNumber: 'L-1'),
      segments: const [],
      components: const [],
    );
    final draft = quoteHandoverFromScan(
      scan,
      settings: const QuoteSettings(),
      fallbackName: 'Skan',
    )!;
    expect(draft.isEmpty, isTrue);
    expect(draft.weldCount, 0);
  });

  test('skan z trasą DN100 daje wycenę ze spoinami', () {
    final scan = AiScanResult(
      sizeNotation: 'DN',
      titleBlock: AiTitleBlock(
        lineNumber: 'DN100-CWS-1234',
        drawingNumber: 'ISO-9',
        material: 'P235GH',
        schedule: '40',
      ),
      segments: [
        AiSegment(
          id: 's1',
          dimensionMm: 1000,
          rawDimension: '1000',
          fromId: 'e1',
          toId: 'e2',
          refFrom: 'CL',
          refTo: 'CL',
          confidence: AiConfidence.high,
        ),
      ],
      components: [
        AiComponent(id: 'e1', type: 'elbow90', confidence: AiConfidence.high),
        AiComponent(id: 'e2', type: 'elbow90', confidence: AiConfidence.high),
      ],
    );
    final draft = quoteHandoverFromScan(
      scan,
      settings: const QuoteSettings(),
      fallbackName: 'Skan',
    )!;
    expect(draft.weldCount, greaterThan(0));
    expect(computeQuote(draft.quote).weldCount, draft.weldCount);
  });
}
