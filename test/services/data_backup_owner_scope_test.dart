import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/services/scan_cut_edits.dart';
import 'package:cut_list_app/services/scan_to_project.dart';
import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/domain/quotes/quote_import.dart' show importWeldFromJournal, JournalImportFilter, planQuoteImport, quoteJointsFromImport;
import 'package:cut_list_app/domain/quotes/weld_geometry.dart';
import 'package:cut_list_app/services/cut_quote_import.dart';
import 'package:cut_list_app/domain/quotes/iso_issue.dart';
import 'package:cut_list_app/services/scan_quote_import.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/domain/iso_notebook/sketch_to_project.dart';
import 'package:cut_list_app/services/iso_cut_progress.dart';
import 'package:cut_list_app/services/iso_sketch_project_writer.dart';
import '../domain/iso_notebook/sketch_fakes.dart';
// Kopia zapasowa a konta: eksport niesie tylko dane BIEŻĄCEGO właściciela
// (certyfikaty, historię ich potwierdzeń i ich skany), a przywrócenie na
// innym koncie nigdy nie kasuje ani nie nadpisuje rejestrów innych kont.
//
// RED przed poprawką: `_ownedLocalTables` nie obejmowało welder_certificates,
// więc ZIP konta A zawierał certyfikaty gościa i konta B, katalog heat_photos
// leciał w całości, a restore na koncie B robił `DELETE FROM
// welder_certificates` — kasując rejestr konta A.

import 'dart:convert';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/domain/ferrite_pmi/ferrite_pmi_protocol.dart';
import 'package:cut_list_app/features/ferrite_pmi/ferrite_pmi_store.dart';

import 'package:cut_list_app/data/app_database.dart' as module_db;
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/component_heat_dao.dart';
import 'package:cut_list_app/database/component_library_dao.dart';
import 'package:cut_list_app/database/coupon_dao.dart';
import 'package:cut_list_app/database/cut_mark_dao.dart';
import 'package:cut_list_app/database/heat_photo_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/models/component_heat.dart';
import 'package:cut_list_app/models/library_component.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/models/scan_sheet.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/database/welder_certificate_dao.dart';
import 'package:cut_list_app/database/wps_dao.dart';
import 'package:cut_list_app/domain/weld_journal/coupon_entry.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/domain/wps/wps_record.dart';
import 'package:cut_list_app/domain/qualification/welder_certificate.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/data_backup.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/test_account.dart';
import '../support/weld_fixtures.dart';

const _pathProvider = MethodChannel('plugins.flutter.io/path_provider');

WelderCertificate _cert(String id, {String? photoPath}) => WelderCertificate(
    id: id,
    standard: QualificationStandard.iso9606_1,
    welderStamp: 'SAME',
    certNo: 'CERTNO-$id',
    photoPath: photoPath,
    createdAt: 1,
    updatedAt: 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sandbox;
  late Directory documents;
  late Directory heatPhotos;
  late AccountService account;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await seedGuestAccount();
    sandbox = await Directory.systemTemp.createTemp('fwp_backup_owner_');
    documents = Directory(p.join(sandbox.path, 'documents'));
    final temp = Directory(p.join(sandbox.path, 'tmp'));
    final databases = Directory(p.join(sandbox.path, 'databases'));
    heatPhotos = Directory(p.join(documents.path, 'heat_photos'));
    for (final d in [documents, temp, databases, heatPhotos]) {
      await d.create(recursive: true);
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, (call) async {
      switch (call.method) {
        case 'getApplicationDocumentsDirectory':
        case 'getApplicationSupportDirectory':
          return documents.path;
        case 'getTemporaryDirectory':
          return temp.path;
      }
      return null;
    });
    await AppDatabase.clearTestingConfiguration();
    await (await module_db.AppDatabase.instance.db).close();
    await databaseFactory.setDatabasesPath(databases.path);
    account = AccountService.forTesting(MockClient((r) async {
      final id = jsonDecode(r.body)['email'];
      return http.Response(
          jsonEncode({
            'token': 'fixture-$id',
            'account': {'id': id}
          }),
          200);
    }));
  });

  tearDown(() async {
    await AppDatabase.clearTestingConfiguration();
    await (await module_db.AppDatabase.instance.db).close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, null);
    try {
      await sandbox.delete(recursive: true);
    } catch (_) {
      // Windows potrafi zwolnić uchwyt pliku chwilę później.
    }
  });

  Future<String> photo(String name) async {
    final f = File(p.join(heatPhotos.path, name));
    await f.writeAsBytes(utf8.encode('PHOTO-$name'));
    return f.path;
  }

  for (final revised in [false, true]) {
    test('ZIP keeps scans of the same ISO independent (revised: $revised)', () async {
      AccountService.instance = account;
      await account.signIn('A', 'fixture-password');
      const number = 'ISO-N-241';
      const name = 'Zasilanie';
      String rev(String side) => revised && side == 'S' ? 'B' : 'A';
      double span(String side) => revised && side == 'S' ? 1100 : 1500;
      final sheets = <String, String>{};
      final scans = IsoScanDao();
      final projects = ProjectDao();
      final journal = WeldJournalDao();
      for (final side in ['N', 'S']) {
        final scan = IsoScanRecord(
            id: 'scan-$side',
            imagePath: await photo('iso-$side.png'),
            envelopeJson: jsonEncode({
              'result': {'titleBlock': {'sheet': side, 'revision': rev(side)}}
            }),
            createdAt: 12);
        sheets[side] = ScanNumberDraft.sheetFor(scan.projectRef)!;
        await scans.insert(scan);
        final project = Project(
            id: 'cut-$side',
            name: name,
            isoNo: number,
            isoRev: rev(side),
            scanRef: scan.projectRef,
            materialGroup: 'SS',
            diameterMm: 114.3,
            wallThicknessMm: 3.05,
            currentDiameterMm: 114.3,
            stockLengthMm: 6000,
            sawKerfMm: 1.5,
            gapMm: 0,
            createdAt: 12,
            updatedAt: 12);
        await projects.insertWithSegments(project, [
          {
            'id': 'seg-$side',
            'project_id': project.id,
            'seq_no': 1,
            'diameter_mm': 114.3,
            'wall_thickness_mm': 3.05,
            'start_kind': 'logical',
            'start_value_mm': 0.0,
            'end_kind': 'axial',
            'end_value_mm': 152.0,
            'iso_ref': 'OPEN|AXIS',
            'iso_expr': span(side).toStringAsFixed(0),
            'iso_mm': span(side),
            'cut_mm': span(side) - 152,
            'created_at': 12,
            'updated_at': 12,
          }
        ]);
        await journal.insert(weld('w-$side', weldNo: 'FW-01', project: name)
            .copyWith(projectId: project.id, jointType: 'BW', od: '114.3', t: '3.05'));
        await ComponentHeatDao().add(
            projectId: project.id,
            segmentId: 'seg-$side',
            side: TraceSide.pipe,
            heatNo: 'H-$side',
            imagePath: await photo('heat-$side.jpg'));
      }
      await CutMarkDao().mark(
          projectId: 'cut-N', segmentId: 'seg-N', part: 1, cutMm: 1348);
      final lists = await loadCutProjectsForImport();
      final pricing = await journal.pricingSources();
      expect(lists.map(cutQuoteRevision).toSet(), hasLength(revised ? 2 : 1));
      expect(sheets.values.toSet(), hasLength(2));
      for (final side in sheets.keys) {
        final id = 'cut-$side';
        final cut = lists.singleWhere((c) => c.project.id == id);
        final quote = WeldQuote(id: 'q-$side', title: 'Oferta $side', createdAt: 12, updatedAt: 12);
        final source = pricing.singleWhere((s) => s.projectId == id);
        final usage = ScanQuoteUsage.forJournal(source, quote)!;
        expect(usage.sheet, sheets[side]);
        final issue = IsoIssue.from(number, rev(side));
        await WeldQuoteDao().save(quote.copyWith(joints: [
          QuoteJoint(id: 'qj-$side', kind: JointKind.pipeButt,
              odMm: 114.3, wallMm: 3.05,
              cutOrigin: CutOrigin(id, cutQuoteRevision(cut), ['1:end'],
                  issue: issue, scanSheet: usage.sheet, page: source.page)),
        ]));
      }
      final updated = revised ? 'S2' : '';
      final south = (await projects.getById('cut-S'))!;
      await (await AppDatabase.get()).update('projects',
          {'scan_sheet': scanSheetSnapshot(south.scanRef!, null, correction: updated)},
          where: 'id=?', whereArgs: ['cut-S']);
      // A pre-v44 backup can include an exact scan but no label on its CUT.
      // Keep the other side as a normal v44 snapshot across remapping.
      await (await AppDatabase.get()).update('projects', {'scan_sheet': null},
          where: 'id=?', whereArgs: ['cut-N']);
      final archive = await (await DataBackup.createBackupFile())
          .copy(p.join(sandbox.path, 'two-sheets.zip'));
      await account.signIn('B', 'fixture-password');
      await DataBackup.restore(archive.path);
      final copies = await loadCutProjectsForImport();
      final quotes = await WeldQuoteDao().listAll();
      expect(copies, hasLength(2));
      expect(quotes, hasLength(2));
      for (final side in sheets.keys) {
        final saved = (await scans.listRecent()).singleWhere(
            (s) => ScanNumberDraft.sheetFor(s.projectRef) == sheets[side]);
        final history = await projects.scanHistory(saved.projectRef, number);
        expect(history.projects, hasLength(2));
        final row = history.projects.singleWhere((p) => p.sameScan);
        expect(row.id, isNot('cut-$side'));
        expect(row.sourceSheet, sheets[side]);
        final label = side == 'N' ? side : (revised ? updated : null);
        expect(row.printedSheet, label);
        expect(row.sheetEdited, side == 'S');
        final copyWithSheet = (await projects.listAll()).singleWhere((p) => p.id == row.id);
        expect(copyWithSheet.printedSheet, label);
        expect(copyWithSheet.sheetEdited, side == 'S');
        expect(row.runs.single.cut, revised && side == 'S' ? 948 : 1348);
        expect(row.revision, rev(side));
        expect(await File(saved.imagePath!).readAsString(), 'PHOTO-iso-$side.png');
        final copy = copies.singleWhere((c) => c.project.id == row.id);
        final other = copies.singleWhere((c) => c.project.id != row.id);
        final quote = quotes.singleWhere((q) => q.title == 'Oferta $side');
        final origin = quote.joints.single.cutOrigin!;
        expect(origin.projectId, row.id);
        expect(origin.issue!.revision, rev(side));
        expect(origin.scanSheet, sheets[side]);
        // Preserve the original priced revision even when the CUT changes later.
        expect(origin.page, (label: side, edited: false));
        expect(CutQuoteReview(copy, quote).changed, isFalse);
        expect(CutQuoteReview(copy, quote).used, {'1:end'});
        expect(CutQuoteReview(other, quote).used, isEmpty);
        final heat = (await ComponentHeatDao().listForProject(row.id)).single;
        expect(heat.segmentId, copy.segments.single.id);
        expect(heat.heatNo, 'H-$side');
        expect(await File(heat.imagePath!).readAsString(), 'PHOTO-heat-$side.jpg');
        final ticks = await CutMarkDao().forProject(row.id);
        expect(ticks.length, side == 'N' ? 1 : 0);
        final e = (await scans.quoteSources(scanId: saved.id))
            .single.journals.single.entries.single;
        expect(e.projectId, row.id);
        expect(e.weldNo, 'FW-01');
        await scans.deleteById(saved.id);
        final retained = (await projects.scanHistory(null, number)).projects
            .singleWhere((p) => p.id == row.id);
        expect(retained.printedSheet, label);
        expect(retained.sheetEdited, side == 'S');
      }
      await account.signIn('A', 'fixture-password');
      expect((await projects.listAll()).map((p) => p.id),
          unorderedEquals(['cut-N', 'cut-S']));
      expect((await WeldQuoteDao().listAll()).map((q) => q.id),
          unorderedEquals(['q-N', 'q-S']));
    });
  }

  test('ZIP preserves a corrected reducer chain and rechecks the old draft',
      () async {
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    final scans = IsoScanDao();
    String envelope(int version) => jsonEncode({
      'result': {
        'sizeNotation': 'DN',
        'titleBlock': {'schedule': '40', 'material': 'A106'},
        'segments': [
          {'id': 'a', 'dn': 100, 'toId': 'R1', 'refTo': 'EOP', 'dimensionMm': 1000,
            if (version == 2) 'confidence': 'high'},
          {'id': 'b', 'fromId': 'R1', 'toId': 'R2', 'refFrom': 'EOP',
            'refTo': 'EOP', 'dimensionMm': 320,
            if (version == 2) 'confidence': 'high'},
          {'id': 'c', 'dn': 50, 'fromId': 'R2', 'refFrom': 'EOP', 'dimensionMm': 600,
            if (version == 2) 'confidence': 'high'},
        ],
        'components': [
          {'id': 'R1', 'type': 'reducer', 'sizeLarge': 'DN100', 'sizeSmall': 'DN80'},
          {'id': 'R2', 'type': 'reducer', 'sizeLarge': 'DN65', 'sizeSmall': 'DN50'},
        ]
      }
    });
    final originals = <int, ScanCutDraft>{};
    for (final v in [1, 2]) {
      final row = IsoScanRecord(id: 'chain-$v', envelopeJson: envelope(v), createdAt: v);
      await scans.insert(row);
      originals[v] = await scans.saveCuts(await scans.readCuts(row.projectRef),
          jsonEncode({
            'version': v, 'pipe': ['114.3', '6.02', '0', 'CS'],
            for (final key in ['segments', 'fittings', 't', 'takeouts', 'spools',
              'weldSpools', 'sizes', 'headers', 'stops']) key: {},
            'dn': {if (v == 2) 'b': 80},
            if (v == 2) ...{
              'measuredSizes': {},
              'reducers': {'R2': [80, 50]}
            }
          }));
    }
    final archive = await (await DataBackup.createBackupFile())
        .copy(p.join(sandbox.path, 'reducers.zip'));
    await account.signIn('B', 'fixture-password');
    expect(await scans.listRecent(), isEmpty);
    await DataBackup.restore(archive.path);
    final copies = await scans.listRecent();
    expect(copies, hasLength(2));
    for (final row in copies) {
      final version = row.createdAt;
      expect(row.id, isNot('chain-$version'));
      expect(row.envelopeJson, envelope(version));
      await expectLater(scans.saveCuts(originals[version]!, null),
          throwsA(isA<ScanCutsChanged>()));
      final draft = await scans.readCuts(row.projectRef);
      expect(draft.inputs, originals[version]!.inputs);
      final reading = AiScanResult.fromEnvelope(row.envelope!);
      final inputs = ScanCutEdits.decode(draft.inputs!, reading,
          validFitting: (_, __) => false);
      final plan = planFromScan(withReducerSizes(inputs.scan, inputs.reducers),
          fitter: ScanFitterInput(segmentDn: inputs.dn));
      expect(plan.segments, hasLength(3));
      if (version == 1) {
        expect(plan.gaps.where((g) => g.blocking &&
            g.code == ScanIssueCode.lowConfidence), hasLength(3));
        expect(plan.segments.every((s) => s.cutMm == null), isTrue);
        expect(plan.segments.singleWhere((s) => s.sourceId == 'b')
            .dnConflict?.reducerHints, {'R1': 80, 'R2': 65});
      } else {
        expect(plan.segments.map((s) => (s.dn, s.cutMm)),
            unorderedEquals([(100, 1000), (80, 320), (50, 600)]));
      }
      await scans.saveCuts(draft, null);
    }
    await account.signIn('A', 'fixture-password');
    final unchanged = await scans.listRecent();
    expect(unchanged, hasLength(2));
    for (final row in unchanged) {
      expect((await scans.readCuts(row.projectRef)).inputs,
          originals[row.createdAt]!.inputs);
    }
  });

  test('site photo follows only its drawing across save, backup and replacement', () async {
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    const drawing = IsoDrawingRecord(id: 'site', name: 'R1', json: '{}', createdAt: 1, updatedAt: 1);
    final owner = await LocalRecordOwner.capture();
    final a = IsoDrawingDao(owner: () async => owner);
    await a.upsert(drawing);
    final original = await photo('site-A.jpg');
    await a.setSitePhoto(drawing, original);
    await a.upsert(drawing);
    await a.deleteById('site', onlyWithoutPhoto: true);
    final saved = (await a.getById('site'))!;
    expect(saved.sitePhotoPath, original);
    expect((await a.listAll()).single.hasSitePhoto, isTrue);
    expect(saved.json, '{}');
    await expectLater(a.setSitePhoto(drawing, null), throwsStateError);
    await account.signIn('B', 'fixture-password');
    await expectLater(a.setSitePhoto(saved, null), throwsA(isA<AccountException>()));
    final b = IsoDrawingDao();
    expect(await b.getById('site'), isNull);
    await b.upsert(const IsoDrawingRecord(id: 'b', name: 'B', json: '{}', createdAt: 1, updatedAt: 1));
    await b.setSitePhoto((await b.latest())!, await photo('site-B.jpg'));
    await expectLater(b.setSitePhoto(saved, null), throwsStateError);
    await account.signIn('A', 'fixture-password');
    final archive = await (await DataBackup.createBackupFile(now: DateTime(2026,12,15,12)))
        .copy(p.join(sandbox.path,'site.zip'));
    final names = readZipDirectory(BytesZipSource(await archive.readAsBytes()))
        .map((entry) => zipEntryBaseName(entry.name));
    expect(names, contains('site-A.jpg'));
    expect(names, isNot(contains('site-B.jpg')));
    await account.signIn('B', 'fixture-password');
    await DataBackup.restore(archive.path);
    final copy = (await b.latest())!;
    expect(copy.id, isNot('site'));
    expect(await File(copy.sitePhotoPath!).readAsString(), 'PHOTO-site-A.jpg');
    final next = await photo('replaced.png');
    await b.setSitePhoto(copy, next);
    expect(await File(original).exists(), isTrue);
    await b.deleteById(copy.id);
    expect(await File(next).exists(), isFalse);
    await expectLater(b.setSitePhoto(copy, next), throwsStateError);
    await account.signIn('A', 'fixture-password');
    expect((await b.getById('site'))!.sitePhotoPath, original);
    await b.setSitePhoto(saved, null);
    expect((await b.listAll()).single.hasSitePhoto, isFalse);
    expect(await File(original).exists(), isFalse);
  });

  test('ISO batch survives remapped drawing, project and pipe IDs without sharing ticks', () async {
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    const drawing = IsoDrawingRecord(id:'original', name:'R1', json:'{}', createdAt:1, updatedAt:1);
    await IsoDrawingDao().upsert(drawing);
    final captured = await LocalRecordOwner.capture();
    const source = IsoCutSource(drawing,['geometry']);
    SketchProjectPlan plan() => planProjectFromSketch(
      pipes:[Pipe(Offset.zero,const Offset(128,0),Dim('1304'))],
      components:[Comp(Offset.zero,'elbow90',dn:100,cteMm:152),
        Comp(const Offset(128,0),'elbow90',dn:100,cteMm:152)]);
    final original = await createProjectFromSketch(plan(), const SketchProjectSettings(
      name:'ISO', materialGroup:'SS', dn:100, schedule:'40', diameterMm:114.3,
      wallThicknessMm:6.02, stockLengthMm:6000, sawKerfMm:1), source:source);
    await WeldJournalDao().insert(WeldEntry.fromRow({
      'id': 'w-iso', 'project_name': 'ISO', 'project_id': original, 'weld_no': 'Q12',
    }));
    final seg = (await SegmentDao().listForProject(original)).single;
    await CutMarkDao().mark(projectId:original,segmentId:seg.id,part:1,cutMm:1000);
    final archive = await (await DataBackup.createBackupFile(now: DateTime(2026,12,15,12)))
        .copy(p.join(sandbox.path,'iso-link.zip'));
    await account.signIn('B', 'fixture-password');
    await expectLater(source.load(plan,owner:captured),throwsA(isA<AccountException>()));
    await DataBackup.restore(archive.path);
    final copy = (await IsoDrawingDao().latest())!;
    expect(copy.id,isNot(drawing.id));
    final owner = await LocalRecordOwner.capture();
    expect(await source.load(plan,owner:owner),isNull);
    final imported = IsoCutSource(copy,['geometry']);
    final linked = (await imported.load(plan,owner:owner))!;
    expect(linked.project.id,isNot(original));
    expect((await WeldJournalDao().listAll()).single.projectId, linked.project.id);
    expect(linked.pipes[0]!.complete,isTrue);
    final part = (await SegmentDao().listForProject(linked.project.id)).single;
    expect(part.id,isNot(seg.id));
    expect(part.isoFittings.map((f) => f.category), ['ELB90', 'ELB90']);
    expect(part.isoFittings.map((f) => f.index).toSet(), hasLength(2));
    await CutMarkDao().unmark(segmentId:part.id,part:1);
    expect((await imported.load(plan,owner:owner))!.pipes[0]!.complete,isFalse);
    await account.signIn('A', 'fixture-password');
    expect((await WeldJournalDao().listAll()).single.projectId, original);
    expect((await source.load(plan,owner:await LocalRecordOwner.capture()))!.pipes[0]!.complete,isTrue);
  });

  test(
      'PMI backup carries only its owner and restores only into the target owner',
      () async {
    const store = FerritePmiStore();
    const guest = FerritePmiProtocol(
        id: 'guest', date: '2026-10-31', title: 'GUEST_PRIVATE_PMI');
    await store.upsert(guest);
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    const a =
        FerritePmiProtocol(id: 'a', date: '2026-10-31', title: 'A_PRIVATE_PMI');
    await store.upsert(a);
    await account.signIn('B', 'fixture-password');
    const b =
        FerritePmiProtocol(id: 'b', date: '2026-10-31', title: 'B_PRIVATE_PMI');
    await store.upsert(b);
    await account.signIn('A', 'fixture-password');
    final archive = await DataBackup.createBackupFile();
    final bytes = latin1.decode(await archive.readAsBytes());
    expect(bytes, contains('A_PRIVATE_PMI'));
    expect(bytes, isNot(contains('B_PRIVATE_PMI')));
    expect(bytes, isNot(contains('GUEST_PRIVATE_PMI')));
    await account.signIn('B', 'fixture-password');
    await DataBackup.restore(archive.path);
    expect((await store.load()).map((p) => p.toJson()), [a.toJson()]);
    await account.signIn('A', 'fixture-password');
    expect((await store.load()).map((p) => p.toJson()), [a.toJson()]);
  });

  test('eksport konta A niesie tylko jego certyfikaty, potwierdzenia i skany',
      () async {
    final dao = WelderCertificateDao();
    await dao.upsert(_cert('guest', photoPath: await photo('scan-guest.jpg')));
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    await dao.upsert(_cert('a', photoPath: await photo('scan-a.jpg')));
    await dao.addConfirmation(CertificateConfirmation(
        id: 'conf-a',
        certificateId: 'a',
        date: DateTime(2026, 10, 1),
        notes: 'CONFNOTE-a',
        createdAt: 1));
    await account.signIn('B', 'fixture-password');
    await dao.upsert(_cert('b', photoPath: await photo('scan-b.jpg')));
    await dao.addConfirmation(CertificateConfirmation(
        id: 'conf-b',
        certificateId: 'b',
        date: DateTime(2026, 10, 2),
        notes: 'CONFNOTE-b',
        createdAt: 1));
    await account.signIn('A', 'fixture-password');

    final archive =
        await DataBackup.createBackupFile(now: DateTime(2026, 10, 22, 10));
    final bytes = latin1.decode(await archive.readAsBytes());
    expect(bytes.contains('CERTNO-a'), isTrue);
    expect(bytes.contains('CONFNOTE-a'), isTrue);
    expect(bytes.contains('scan-a.jpg'), isTrue);
    expect(bytes.contains('CERTNO-b'), isFalse, reason: 'cudzy certyfikat');
    expect(bytes.contains('CERTNO-guest'), isFalse, reason: 'rejestr gościa');
    expect(bytes.contains('CONFNOTE-b'), isFalse, reason: 'cudza historia');
    expect(bytes.contains('PHOTO-scan-b.jpg'), isFalse, reason: 'cudzy skan');
    expect(bytes.contains('PHOTO-scan-guest.jpg'), isFalse,
        reason: 'skan gościa');
  });

  test('przywrócenie na koncie B nie kasuje ani nie nadpisuje rejestru A',
      () async {
    final dao = WelderCertificateDao();
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    await dao.upsert(_cert('a', photoPath: await photo('scan-a.jpg')));
    await dao.addConfirmation(CertificateConfirmation(
        id: 'conf-a',
        certificateId: 'a',
        date: DateTime(2026, 10, 1),
        notes: 'CONFNOTE-a',
        createdAt: 1));
    final archive = await (await DataBackup.createBackupFile(
            now: DateTime(2026, 10, 22, 10)))
        .copy(p.join(sandbox.path, 'carried.zip'));

    await account.signIn('B', 'fixture-password');
    await dao.upsert(_cert('b'));
    await DataBackup.restore(archive.path);

    // Przywrócenie ZASTĘPUJE rejestr bieżącego konta zawartością kopii (jak
    // parametry spawania) — ale tylko jego, nigdy rejestru innego konta.
    final imported = await dao.listAll();
    expect(imported.map((c) => c.certNo).toList(), ['CERTNO-a'],
        reason: 'B ma zawartość kopii');
    final copy = imported.single;
    expect(copy.id, isNot('a'),
        reason: 'identyfikator A nie może przejąć wiersza konta A');
    expect((await dao.confirmationsOf(copy.id)).single.notes, 'CONFNOTE-a',
        reason: 'historia potwierdzeń idzie za skopiowanym certyfikatem');

    await account.signIn('A', 'fixture-password');
    final own = await dao.listAll();
    expect(own.map((c) => c.id), ['a'], reason: 'rejestr A nietknięty');
    expect((await dao.confirmationsOf('a')).single.id, 'conf-a');
  });

  test('stara kopia z rejestrami wszystkich kont: konto B bierze tylko swoje',
      () async {
    final dao = WelderCertificateDao();
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    await dao.upsert(_cert('live-a'));
    await account.signIn('B', 'fixture-password');

    Map<String, Object?> certRow(String id, String owner) => {
          ..._cert(id).toRow(),
          'owner_scope': owner,
        };
    // Kopia sprzed przycinania eksportu: certyfikaty i historia A, B, gościa.
    final tables = <String, List<Map<String, Object?>>>{
      'welder_certificates': [
        certRow('old-a', 'account:A'),
        certRow('old-b', 'account:B'),
        certRow('old-guest', 'guest'),
      ],
      'welder_cert_confirmations': [
        for (final c in ['old-a', 'old-b', 'old-guest'])
          {
            'id': 'conf-$c',
            'certificate_id': c,
            'date': '2026-10-01',
            'confirmed_by': '',
            'notes': 'NOTE-$c',
            'created_at': 1,
          },
      ],
    };
    final db = await AppDatabase.get();
    await restoreTablesInto(db, tables,
        heatPhotosDir: heatPhotos.path,
        restoredPhotoNames: <String>{},
        wipeTablesNotInBackup: false,
        weldParamsOwner: 'account:B',
        preserveWeldParamOwner: true);

    final own = await dao.listAll();
    expect(own.map((c) => c.id), ['old-b']);
    expect((await dao.confirmationsOf('old-b')).single.notes, 'NOTE-old-b');
    await account.signIn('A', 'fixture-password');
    expect((await dao.listAll()).map((c) => c.id), ['live-a'],
        reason: 'rejestr A nietknięty, cudze wiersze kopii pominięte');
    final all = await db.query('welder_cert_confirmations');
    expect(all.map((r) => r['id']), ['conf-old-b'],
        reason: 'historia certyfikatów innych kont nie wpada do bazy');
  });

  test(
      'kupony i WPS: eksport tylko właściciela, restore przemapowuje id '
      'i odwołania spoiny', () async {
    final coupons = CouponDao();
    final wpsDao = WpsDao();
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    await coupons.insert(const CouponEntry(
        id: 'c-a',
        date: '2026-10-22',
        welder: 'SAME',
        machine: 'M1',
        size: '60.3x2',
        result: CouponResult.ok,
        notes: 'COUPON-a'));
    await wpsDao.upsert(const WpsRecord(
        id: 'w-a',
        wpsNo: 'WPS-A',
        notes: 'WPSNOTE-a',
        createdAt: 1,
        updatedAt: 1));
    final welded = weld('s-a');
    await WeldJournalDao().insert(WeldEntry.fromRow({
      ...welded.toRow(),
      'coupon_id': 'c-a',
      'wps_id': 'w-a',
    }));
    await account.signIn('B', 'fixture-password');
    await coupons.insert(const CouponEntry(
        id: 'c-b',
        date: '2026-10-22',
        welder: 'SAME',
        machine: 'M1',
        size: '60.3x2',
        result: CouponResult.ok,
        notes: 'COUPON-b'));
    await wpsDao.upsert(const WpsRecord(
        id: 'w-b',
        wpsNo: 'WPS-B',
        notes: 'WPSNOTE-b',
        createdAt: 1,
        updatedAt: 1));
    await account.signIn('A', 'fixture-password');

    final archive = await (await DataBackup.createBackupFile(
            now: DateTime(2026, 10, 22, 11)))
        .copy(p.join(sandbox.path, 'carried-coupons.zip'));
    final bytes = latin1.decode(await archive.readAsBytes());
    expect(bytes.contains('COUPON-a'), isTrue);
    expect(bytes.contains('WPSNOTE-a'), isTrue);
    expect(bytes.contains('COUPON-b'), isFalse, reason: 'cudzy kupon');
    expect(bytes.contains('WPSNOTE-b'), isFalse, reason: 'cudza WPS');

    await account.signIn('B', 'fixture-password');
    await DataBackup.restore(archive.path);
    final copy = (await coupons.listAll()).single;
    expect(copy.notes, 'COUPON-a');
    expect(copy.id, isNot('c-a'), reason: 'id zajęte przez konto A');
    expect((await coupons.history(copy.id)), isNotEmpty,
        reason: 'historia kuponu idzie za nowym id');
    final wpsCopy = (await wpsDao.listAll()).single;
    expect(wpsCopy.id, isNot('w-a'));
    expect((await wpsDao.versionsOf(wpsCopy.id)), isNotEmpty);
    final restoredWeld = (await WeldJournalDao().listAll()).single;
    expect(restoredWeld.couponId, copy.id,
        reason: 'spoina wskazuje kopię kuponu, nie kupon konta A');
    expect(restoredWeld.wpsId, wpsCopy.id);

    await account.signIn('A', 'fixture-password');
    expect((await coupons.listAll()).single.id, 'c-a');
    expect((await wpsDao.listAll()).single.id, 'w-a');
    expect((await WeldJournalDao().listAll()).single.couponId, 'c-a');
  });

  test('ZIP follows manual journal rows even without any linked project', () async {
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    final dao = WeldJournalDao();
    await dao.insert(weld('manual-a', project: '', weldNo: 'W1', iso: 'ISO-3')
        .copyWith(jointType: 'BW', od: '114.3', t: '6.02'));
    final source = (await dao.pricingSources()).single;
    final plan = planQuoteImport(journalPricingWelds(source, const JournalImportFilter()),
        defaultPosition: WeldPosition.pa);
    final items = quoteJointsFromImport(plan,
        selected: {plan.groups.single.key}, newId: () => 'joint');
    final first = items.single.journalRows.single;
    await WeldQuoteDao().save(WeldQuote(id: 'q', createdAt: 1, updatedAt: 1, joints: items));
    final archive = await (await DataBackup.createBackupFile())
        .copy(p.join(sandbox.path, 'manual-journal.zip'));

    await account.signIn('B', 'fixture-password');
    expect(await readJournalRevisions({first.key}), isEmpty);
    await DataBackup.restore(archive.path);
    final copy = (await WeldQuoteDao().listAll()).single;
    final second = copy.joints.single.journalRows.single;
    expect(second.key, isNot(first.key));
    expect(second.revision, first.revision);
    expect(second.issue?.number, 'ISO-3');
    expect(second.weldMark, 'W1');
    final restored = (await dao.listAll()).single;
    expect(restored.id, isNot('manual-a'));
    final rows = journalPricingWelds((await dao.pricingSources()).single,
        const JournalImportFilter());
    expect(JournalReview(rows, copy).remaining, isEmpty);
    expect(await readJournalRevisions({first.key, second.key}), {second.key: second.revision});
    await dao.update(restored.copyWith(t: '9.5'));
    expect((await readJournalRevisions({second.key}))[second.key], isNot(first.revision));

    await account.signIn('A', 'fixture-password');
    expect(await readJournalRevisions({first.key, second.key}), {first.key: first.revision});
    expect((await dao.listAll()).single.t, '6.02');
  });

  test(
      'projekty listy cięć: kopia A przywrócona na B dostaje nowe id, '
      'odwołania idą za nią, A nietknięte', () async {
    AccountService.instance = account;
    await account.signIn('A', 'fixture-password');
    await ComponentLibraryDao().insert(LibraryComponent(
        id: 'el-a',
        materialGroup: 'SS',
        type: 'ELB90',
        diameterMm: 114.3,
        wallThicknessMm: 3.05,
        axisMm: 152.4,
        lengthMm: null,
        measurementMode: null,
        diameterOutMm: null,
        createdAt: 1,
        updatedAt: 1));
    final scan = IsoScanRecord(
        id: 'scan-a',
        imagePath: await photo('source-a.png'),
        envelopeJson: '{"result":{"titleBlock":{"revision":"B"}}}',
        createdAt: 12);
    await IsoScanDao().insert(scan);
    final originalDraft = await IsoScanDao().readNumbers(scan.projectRef);
    const marks = {'group': ['FW-017', null, 'W-018']};
    await IsoScanDao().saveNumbers(originalDraft, marks);
    const corrections = '{"version":1,"pipe":["114.3","3.05","2,5","SS"]}';
    final cutVersion = await IsoScanDao().saveCuts(
        await IsoScanDao().readCuts(scan.projectRef), corrections);
    // This file only appears *after* export. A restored project may never
    // adopt another account's later photo with the same name.
    await IsoScanDao().insert(IsoScanRecord(
        id: 'without-file',
        imagePath: p.join(heatPhotos.path, 'later-a.png'),
        envelopeJson: '{"result":{}}',
        createdAt: 4));
    Project project(String id) => Project(
        id: id,
        scanRef: id == 'pa' ? scan.projectRef : null,
        name: 'Rack $id',
        materialGroup: 'SS',
        diameterMm: 114.3,
        wallThicknessMm: 3.05,
        currentDiameterMm: 114.3,
        stockLengthMm: 6000,
        sawKerfMm: 1,
        gapMm: 0,
        createdAt: 1,
        updatedAt: 1);
    Map<String, Object?> segment(String id, String projectId) => {
          'id': id,
          'project_id': projectId,
          'seq_no': 1,
          'diameter_mm': 114.3,
          'wall_thickness_mm': 3.05,
          'start_kind': 'logical',
          'start_library_id': null,
          'start_value_mm': 0.0,
          'end_kind': 'axial',
          'end_library_id': 'el-a',
          'end_value_mm': 152.4,
          'iso_ref': 'OPEN|AXIS',
          'iso_expr': '1000',
          'iso_mm': 1000.0,
          'cut_mm': 847.6,
          'created_at': 1,
          'updated_at': 1,
        };
    await ProjectDao().insert(project('pa'));
    await SegmentDao().insert(segment('sa', 'pa'));
    final journal = WeldJournalDao();
    final branch = weld('branch-a',weldNo:'BR-21',project:'Rack pa')
        .copyWith(projectId:'pa',jointType:'BR',od:'60,3',t:'3,91',headerOd:'114.3');
    await journal.insert(branch);
    await journal.update(branch.copyWith(headerOd:'168,3'));
    final source = (await loadCutProjectsForImport()).single;
    final hash = cutQuoteRevision(source);
    final quote = WeldQuote(id: 'qa-link', createdAt: 1, updatedAt: 1);
    final pricingA = (await journal.pricingSources()).single;
    final usage = ScanQuoteUsage.forJournal(pricingA, quote)!;
    await WeldQuoteDao().save(quote.copyWith(joints: [
      QuoteJoint(id: 'j1', kind: JointKind.pipeButt,
          odMm: 114.3, wallMm: 6.02, cutOrigin: CutOrigin('pa',hash,['1:end'],
              issue: IsoIssue.from('ISO-12', 'C'), scanSheet: usage.sheet)),
      QuoteJoint(id: 'j2', kind: JointKind.branch,
          odMm: 60.3, wallMm: 3.91, headerOdMm: 168.3,
          scanOrigin: ScanOrigin(usage.sheet, usage.revision, ['BR-21'],
              issue: IsoIssue.from('ISO-12', 'C'))),
    ]));
    await ComponentHeatDao().add(
        projectId: 'pa', segmentId: 'sa', side: TraceSide.end, heatNo: 'H-A');
    await CutMarkDao()
        .mark(projectId: 'pa', segmentId: 'sa', part: 1, cutMm: 847.6);
    await HeatPhotoDao().insert({
      'id': 'ph-a',
      'project_id': 'pa',
      'library_component_id': 'el-a',
      'image_path': await photo('heat-a.jpg'),
      'note': null,
      'created_at': 1,
    });
    final archive = await (await DataBackup.createBackupFile(
            now: DateTime(2026, 10, 23, 10)))
        .copy(p.join(sandbox.path, 'carried-projects.zip'));

    await account.signIn('B', 'fixture-password');
    await File(scan.imagePath!).writeAsString('NEW-A');
    await photo('later-a.png');
    await ProjectDao().insert(project('pb'));
    await DataBackup.restore(archive.path);

    final copy = (await ProjectDao().listAll()).single;
    expect(copy.name, 'Rack pa');
    final scans = IsoScanDao();
    final readings = await scans.listRecent();
    expect(readings, hasLength(2));
    final imported = readings.first;
    expect(readings.last.imagePath, isNull);
    expect(imported.id, isNot(scan.id));
    expect(copy.scanRef, imported.projectRef);
    final edits = await scans.readCuts(imported.projectRef);
    expect(edits.inputs, corrections);
    await expectLater(scans.saveCuts(cutVersion, null),
        throwsA(isA<ScanCutsChanged>()));
    await scans.saveCuts(edits, null);
    expect((await scans.readCuts(imported.projectRef)).inputs, isNull);
    final draft = await scans.readNumbers(imported.projectRef);
    expect(draft.choices, marks);
    await scans.saveNumbers(draft, {});
    expect((await scans.readNumbers(imported.projectRef)).choices, isEmpty);
    expect(await scans.forProject('pa', scan.projectRef), isNull);
    final sheet = await scans.forProject(copy.id, copy.scanRef!);
    expect(await File(sheet!.imagePath!).readAsString(), 'PHOTO-source-a.png');
    expect(sheet.imagePath, isNot(scan.imagePath));
    final linked = (await scans.quoteSources(scanId:imported.id))
        .single.journals.single.entries.single;
    expect(linked.id,isNot(branch.id));
    expect(linked.projectId,copy.id);
    final pricing=importWeldFromJournal(linked);
    expect((pricing.odMm,pricing.wallMm,pricing.headerOdMm),(60.3,3.91,168.3));
    final b= WeldJournalDao();
    final change=(await b.history(linked.id)).singleWhere((h)=>h.field=='header_od');
    expect((change.oldValue,change.newValue),('114.3','168,3'));
    final restored = (await b.listAll()).single;
    final restoredQuote = (await WeldQuoteDao().listAll()).single;
    final projectB = (await b.pricingSources()).single;
    final pricingB = ScanQuoteUsage.forJournal(projectB, restoredQuote)!;
    expect(pricingB.sheet, usage.sheet);
    expect(pricingB.revision, usage.revision);
    expect(pricingB.conflict, isFalse);
    expect(pricingB.remaining(journalPricingWelds(
        projectB, const JournalImportFilter())), isEmpty);
    final stamp = (usage.sheet, usage.revision);
    expect(await readScanPricingRevisions({usage.sheet}), contains(stamp));
    await scans.deleteById(imported.id);
    expect(await readScanPricingRevisions({usage.sheet}), contains(stamp));
    await b.update(restored.copyWith(headerOd:'219.1'));
    expect(await readScanPricingRevisions({usage.sheet}), isNot(contains(stamp)));
    expect(await scans.forProject(copy.id, copy.scanRef!), isNull);
    expect(copy.id, isNot('pa'), reason: 'id A nie może przejąć projektu A');
    final seg = (await SegmentDao().listForProject(copy.id)).single;
    expect(seg.id, isNot('sa'));
    expect(restoredQuote.joints.first.cutOrigin!.projectId,copy.id);
    expect(restoredQuote.joints.first.cutOrigin!.issue?.revision, 'C');
    expect(restoredQuote.joints.first.cutOrigin!.scanSheet, usage.sheet);
    expect(restoredQuote.joints.last.scanOrigin!.issue?.number, 'ISO-12');
    final restoredCut = (await loadCutProjectsForImport()).single;
    final review = CutQuoteReview(restoredCut,restoredQuote);
    expect(review.changed,isFalse);
    expect(review.used,{'1:end'});
    final lib = (await ComponentLibraryDao().listAll()).single;
    expect(lib.id, isNot('el-a'));
    expect(seg.endLibraryId, lib.id,
        reason: 'segment wskazuje kopię kształtki');
    final heat = (await ComponentHeatDao().listForProject(copy.id)).single;
    expect(heat.heatNo, 'H-A');
    expect(heat.segmentId, seg.id);
    expect(heat.componentKey, startsWith('${seg.id}_'));
    expect((await CutMarkDao().forProject(copy.id)).keys,
        [CutMarkDao.keyOf(seg.id, 1)]);
    final ph = (await HeatPhotoDao().listForProject(copy.id)).single;
    expect(ph.id, isNot('ph-a'));
    expect(ph.libraryComponentId, lib.id);

    await account.signIn('A', 'fixture-password');
    expect((await ProjectDao().listAll()).map((x) => x.id), ['pa']);
    final originalWeld = (await WeldJournalDao().listAll()).single;
    expect((originalWeld.id,originalWeld.projectId,originalWeld.headerOd),
        ('branch-a','pa','168,3'));
    final ownSeg = (await SegmentDao().listForProject('pa')).single;
    expect(ownSeg.id, 'sa');
    expect(ownSeg.endLibraryId, 'el-a');
    expect(
        (await ComponentHeatDao().listForProject('pa')).single.segmentId, 'sa');
    expect(await CutMarkDao().forProject('pa'), hasLength(1));
    expect((await HeatPhotoDao().listForProject('pa')).single.id, 'ph-a');
    expect((await ComponentLibraryDao().listAll()).single.id, 'el-a');
    final original = await scans.forProject('pa', scan.projectRef);
    expect(original!.imagePath, scan.imagePath);
    expect((await scans.readNumbers(scan.projectRef)).choices, marks);
    expect(await File(original.imagePath!).readAsString(), 'NEW-A');
  });
}
