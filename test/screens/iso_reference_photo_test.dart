import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cut_list_app/widgets/drawing_photo.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_scanner_screen.dart';
import 'package:cut_list_app/screens/cut_list_summary_screen.dart';
import 'package:cut_list_app/services/heat_photo_storage.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/widgets/iso_reference_photo.dart';
import '../support/test_database.dart';
import '../support/test_account.dart';
import 'iso_revision_search_test.dart' show storeRevision;
import 'scan_photo_comparison_test.dart' show keyOf, hit, waitForImage;

Map<String, dynamic> _envelope() => <String, dynamic>{
      'result': <String, dynamic>{
        'drawingStandard': 'ISO',
        'sizeNotation': 'DN',
        'titleBlock': <String, dynamic>{
          'lineNumber': 'DN100-P-1001-A1A',
          'drawingNumber': 'ISO-01',
          'sheet': '2/3',
          'revision': 'B',
          'pipeClass': 'CL150',
          'material': 'A312 TP316L',
          'schedule': 'Sch 40',
        },
        'segments': [
          {
            'id': 's1',
            'fromId': null,
            'toId': 'E1',
            'dimensionMm': 1500,
            'rawDimension': '1500',
            'confidence': 'high'
          },
          {
            'id': 's2',
            'fromId': 'E1',
            'toId': 'E2',
            'dimensionMm': 1200,
            'rawDimension': '1200',
            'confidence': 'high'
          },
          {
            'id': 's3',
            'fromId': 'E2',
            'toId': null,
            'dimensionMm': 700,
            'rawDimension': '700',
            'confidence': 'high'
          },
        ],
        'components': [
          {
            'id': 'E1',
            'type': 'elbow90',
            'label': '90° LR',
            'confidence': 'high'
          },
          {
            'id': 'E2',
            'type': 'elbow90',
            'label': '90° LR',
            'confidence': 'high'
          },
        ],
      },
      'tookMs': 30000,
      'model': 'claude-sonnet-5',
    };

class ReferenceGallery extends ImagePicker {
  ReferenceGallery(this.selection);
  final ReferencePicker selection;
  bool? metadata;
  ImageSource? source;
  List<String>? marker;

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async {
    metadata = requestFullMetadata;
    this.source = source;
    marker = (await SharedPreferences.getInstance())
        .getStringList('pending_heat_photo_project_v1');
    return selection.path == null ? null : XFile(selection.path!);
  }
}

class ReferencePicker extends FilePicker {
  ReferencePicker(this.path);
  String? path;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    if (path == null) return null;
    return FilePickerResult(
        [PlatformFile(name: 'ref.png', path: path, size: 1)]);
  }
}

Future<IsoScanRecord> seedReference({String? missing}) async {
  final db = await AppDatabase.get();
  await db.delete(IsoScanDao.table);
  final record = IsoScanRecord(
      id: 'restore',
      createdAt: 100,
      name: 'ISO • 01',
      imagePath: missing,
      envelopeJson: jsonEncode(_envelope()));
  await IsoScanDao().insert(record);
  return record;
}

Future<void> settleReference(WidgetTester t) async {
  for (int n = 0; n < 6; n++) {
    await flushTestDatabase(t);
    await t.pump(const Duration(milliseconds: 110));
  }
  await t.pumpAndSettle();
}

Future<void> openReference(WidgetTester t) async {
  await settleReference(t);
  await hit(t, find.text('ISO • 01'));
  await settleReference(t);
}

Future<void> asyncHit(WidgetTester t, Finder button) async {
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  await t.runAsync(() async {
    await t.tap(button);
    await Future<void>.delayed(const Duration(milliseconds: 125));
  });
  await settleReference(t);
}

Future<Project> seedCutSource(IsoScanRecord source,
    {String rev = 'B',
    String suffix = '',
    String iso = 'ISO-01',
    String line = 'DN100-P-1001-A1A'}) async {
  final project = Project(
      id: 'sheet-${source.id}-$rev$suffix',
      name: 'ISO • 01 / $rev',
      materialGroup: 'SS',
      diameterMm: 114.3,
      wallThicknessMm: 6.02,
      currentDiameterMm: 114.3,
      stockLengthMm: 6000,
      sawKerfMm: 1,
      gapMm: 0,
      createdAt: 100,
      updatedAt: 100,
      isoNo: iso,
      isoRev: rev,
      lineNo: line,
      scanRef: source.projectRef);
  await ProjectDao().insertWithSegments(project, [
    for (final n in [1, 2, 3])
      {
        'id': '${project.id}-$n',
        'project_id': project.id,
        'seq_no': n,
        'diameter_mm': 114.3,
        'wall_thickness_mm': 6.02,
        'start_kind': 'NONE',
        'end_kind': 'NONE',
        'start_value_mm': n == 1 ? 0 : 152,
        'end_value_mm': n == 3 ? 0 : 152,
        'iso_ref': 'AXIS|AXIS',
        'iso_expr': ['1500', '1524', '700'][n - 1],
        'iso_mm': [1500, 1524, 700][n - 1],
        'cut_mm': [1348, 1220, 548][n - 1],
        'label': 'P-0$n',
        'spool_id': 'SP-01',
        'created_at': 100,
        'updated_at': 100
      }
  ]);
  return project;
}

void main() {
  useTestDatabase();
  late Directory folder;
  late File file;
  late ReferencePicker picker;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    folder = await Directory.systemTemp.createTemp('reference-iso-');
    debugHeatPhotosDirectoryOverride = Directory('${folder.path}/archive');
    file = File('${folder.path}/ref.png')
      ..writeAsBytesSync(img.encodePng(img.Image(width: 70, height: 40)));
    FilePicker.platform = picker = ReferencePicker(file.path);
    DrawingPhoto.debugPicker = ReferenceGallery(picker);
  });
  tearDown(() async {
    DrawingPhoto.debugPicker = null;
    debugHeatPhotosDirectoryOverride = null;
    await folder.delete(recursive: true);
  });

  test('Reject an empty or oversized file before creating any copy', () async {
    final input = file.openSync(mode: FileMode.write);
    input.closeSync();
    await expectLater(IsoReferencePhoto.read(file.path), throwsFormatException);
    final large = file.openSync(mode: FileMode.write);
    large.truncateSync(IsoReferencePhoto.maxBytes + 1);
    large.closeSync();
    await expectLater(
        IsoReferencePhoto.read(file.path),
        throwsA(
            isA<FormatException>().having((e) => e.message, 'limit', 'size')));
    expect(debugHeatPhotosDirectoryOverride!.existsSync(), isFalse);
  });

  test('A different reading imported with the same id cannot inherit the photo',
      () async {
    final original = await seedReference();
    final scans = IsoScanDao();
    await scans.deleteById(original.id);
    await scans.insert(IsoScanRecord(
        id: original.id,
        createdAt: original.createdAt,
        envelopeJson: original.envelopeJson.replaceFirst('ISO-01', 'ISO-02')));
    expect(await scans.restorePhoto(original, file.path), isFalse);
    expect((await scans.latest())!.imagePath, isNull);
  });

  test(
      'Link survives rename and restoration but rejects a substituted reading and a different owner',
      () async {
    final original = await seedReference();
    final project = await seedCutSource(original, rev: 'C');
    final scans = IsoScanDao();
    final ref = project.scanRef!;
    expect(await scans.forProject(project.id, 'invalid'), isNull);
    expect(await scans.forProject('other', ref), isNull);
    await scans.rename(original.id, 'New name');
    expect((await scans.forProject(project.id, ref))!.name, 'New name');
    await scans.restorePhoto(original, file.path);
    expect((await scans.forProject(project.id, ref))!.imagePath, file.path);
    await seedSignedInAccount();
    addTearDown(seedGuestAccount);
    expect(await scans.forProject(project.id, ref), isNull);
    await seedGuestAccount();
    await scans.deleteById(original.id);
    await scans.insert(IsoScanRecord(
        id: original.id,
        createdAt: original.createdAt,
        envelopeJson: original.envelopeJson.replaceFirst('ISO-01', 'ISO-03')));
    expect(await scans.forProject(project.id, ref), isNull);
    expect((await ProjectDao().getById(project.id))!.scanRef, ref);
  });

  testWidgets(
      'A sheet outside storage is refused, a conflicting revision is flagged and signing out closes the photo',
      (t) async {
    await t.runAsync(seedSignedInAccount);
    addTearDown(seedGuestAccount);
    final project = await t.runAsync(() async =>
        seedCutSource(await seedReference(missing: file.path), rev: 'D'));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child:
            MaterialApp(home: CutListSummaryScreen(projectId: project!.id))));
    await settleReference(t);
    await asyncHit(t, keyOf('cut-iso-source'));
    expect(find.textContaining('Restore the photo'), findsOneWidget);
    expect(keyOf('iso-source-viewport'), findsNothing);
    await t.runAsync(() async {
      final owned = await persistPickedHeatPhoto(file.path);
      final scans = IsoScanDao();
      expect(await scans.restorePhoto((await scans.latest())!, owned), isTrue);
    });
    await asyncHit(t, keyOf('cut-iso-source'));
    await waitForImage(t);
    expect(find.textContaining('Project details differ'), findsOneWidget);
    expect(find.textContaining('Rev. D'), findsOneWidget);
    expect(find.textContaining('Rev. B'), findsOneWidget);
    await hit(t, keyOf('iso-full'));
    expect(keyOf('cut-iso-next'), findsNothing);
    await hit(t, keyOf('iso-full'));
    await hit(t, keyOf('cut-iso-choose'));
    expect(keyOf('cut-iso-piece-0'), findsOneWidget);
    await t.runAsync(() => AccountService.instance.signOut());
    await settleReference(t);
    expect(keyOf('cut-iso-piece-0'), findsNothing);
    await settleReference(t);
    expect(keyOf('iso-source-viewport'), findsNothing);
    expect(keyOf('cut-iso-source'), findsNothing);
    expect(await t.runAsync(() => ProjectDao().getById(project.id)), isNull);
  });

  for (final sheet in ['2/2', '']) {
    testWidgets('changed sheet "$sheet" warns on a saved CUT with the same revision', (t) async {
      final project = await t.runAsync(() async {
        final row = await storeRevision('changed-page-${sheet.length}', 'B', sheet: sheet);
        final copy = await persistPickedHeatPhoto(file.path);
        expect(await IsoScanDao().restorePhoto(row, copy), isTrue);
        return seedCutSource(row, iso: 'ISO-14', line: 'CW-42');
      });
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child: MaterialApp(home: CutListSummaryScreen(projectId: project!.id))));
      await settleReference(t);
      await asyncHit(t, keyOf('cut-iso-source'));
      await waitForImage(t);
      expect(find.textContaining('Sheet 1/2'), findsWidgets);
      expect(find.textContaining(sheet.isEmpty ? 'Sheet number cleared' : 'Sheet 2/2'), findsOneWidget);
      expect(find.textContaining('Project details differ'), findsOneWidget);
    });
  }

  for (final (revision, broken) in [
    ('B', false),
    ('C', false),
    ('', false),
    ('B', true)
  ]) {
    testWidgets(
        'compare corrected sheet (revision "$revision", invalid $broken) with saved project B',
        (t) async {
      final project = await t.runAsync(() async {
        final row = await storeRevision('changed-$revision-$broken', revision,
            corrupt: broken);
        final copy = await persistPickedHeatPhoto(file.path);
        expect(await IsoScanDao().restorePhoto(row, copy), isTrue);
        return seedCutSource(row, iso: 'ISO-14', line: 'CW-42');
      });
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child:
              MaterialApp(home: CutListSummaryScreen(projectId: project!.id))));
      await settleReference(t);
      await asyncHit(t, keyOf('cut-iso-source'));
      await waitForImage(t);
      expect(find.textContaining('ISO-04'), findsWidgets);
      expect(find.textContaining('Original reading'), findsOneWidget);
      if (broken) {
        expect(find.textContaining('edits could not be read'), findsOneWidget);
      } else {
        expect(find.textContaining('Corrected sheet'), findsOneWidget);
        expect(find.textContaining('ISO-14'), findsWidgets);
        if (revision == 'C') {
          expect(find.textContaining('Rev. C'), findsOneWidget);
        }
        if (revision.isEmpty) {
          expect(find.textContaining('Revision cleared'), findsOneWidget);
        }
      }
      expect(find.textContaining('Project details differ'),
          !broken && revision == 'B' ? findsNothing : findsOneWidget);
      expect(find.textContaining('CUT '), findsWidgets);
    });
  }

  Future<void> start(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 2400);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: IsoScannerScreen())));
    await openReference(t);
  }

  testWidgets(
      'Lost photo → compare revision → reopen offline → 60 inches between elbows → save cutting lengths',
      (t) async {
    final record = await t
        .runAsync(() => seedReference(missing: '${folder.path}/gone.jpg'));
    await start(t);
    final bytes = file.readAsBytesSync();
    await asyncHit(t, keyOf('iso-restore-photo'));
    final gallery = DrawingPhoto.debugPicker as ReferenceGallery;
    expect(gallery.source, ImageSource.gallery);
    expect(gallery.metadata, isFalse);
    expect(gallery.marker, isNull);
    expect(find.textContaining('Rew. B'), findsOneWidget);
    expect(t.widget<FilledButton>(keyOf('iso-link-photo')).onPressed, isNull);
    expect(debugHeatPhotosDirectoryOverride!.existsSync(), isFalse);
    await hit(t, keyOf('iso-sheet-match'));
    file.writeAsBytesSync([5, 1, 7]);
    await asyncHit(t, keyOf('iso-link-photo'));
    final saved = await t.runAsync(() => IsoScanDao().latest());
    expect(saved!.envelopeJson, record!.envelopeJson);
    expect(saved.name, record.name);
    expect(File(saved.imagePath!).readAsBytesSync(), bytes);
    expect(file.readAsBytesSync(), [5, 1, 7]);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await start(t);
    await waitForImage(t);
    expect(find.byKey(const Key('iso-restore-photo')), findsNothing);
    // Opening review restores draft decisions from SQLite.
    await asyncHit(t, keyOf('scan-open-review'));
    await hit(t, keyOf('scan-iso-s2'));
    await waitForImage(t);
    await t.enterText(keyOf('scan-dimension-value'), '60"');
    await hit(t, keyOf('scan-save-dimension'));
    // The project action stays disabled until the cut draft is durable.
    await settleReference(t);
    final save = find.ancestor(
        of: find.text('Zapisz projekt'),
        matching: find.byWidgetPredicate((w) => w is FilledButton));
    expect(t.widget<FilledButton>(save).onPressed, isNotNull);
    expect(find.text('CUT 1220.0 mm'), findsOneWidget);
    expect(find.text('Suma CUT: 3116.0 mm'), findsOneWidget);
    // A previous list can survive the loss and later restoration of the
    // photo. Seed it here so this case also works when run on its own.
    final previous = (await t.runAsync(
        () => seedCutSource(saved, rev: 'A', suffix: '-offline')))!;
    await asyncHit(t, find.text('Zapisz projekt'));
    expect(find.byKey(const Key('iso-prior-projects')), findsOneWidget);
    expect(find.text('ISO • 01 / A'), findsOneWidget);
    await asyncHit(t, find.byKey(const Key('iso-prior-save')));
    final parts = await t.runAsync(() async {
      final project = (await ProjectDao().listAll())
          .singleWhere((p) => p.name == 'ISO • 01');
      expect(project.id, isNot(previous.id));
      expect((await ProjectDao().getById(previous.id))!.isoRev, 'A');
      return SegmentDao().listForProject(project.id);
    });
    expect(parts!.map((s) => s.isoMm), [1500, 1524, 700]);
    expect(parts.map((s) => s.cutMm), [1348, 1220, 548]);
    expect((await SharedPreferences.getInstance()).getInt('iso_scan_count_v1'),
        isNull);
    await settleReference(t);
    expect(keyOf('cut-iso-source'), findsOneWidget);
    await asyncHit(t, keyOf('cut-iso-source'));
    await waitForImage(t);
    await hit(t, keyOf('cut-iso-next'));
    expect(find.textContaining('Arkusz 2/3'), findsOneWidget);
    expect(find.textContaining('Rew. B'), findsOneWidget);
    expect(find.textContaining('DN100-P-1001-A1A'), findsOneWidget);
    expect(find.text('CUT 1220.0 mm'), findsOneWidget);
    expect(find.textContaining('1524.0 − 304.0'), findsOneWidget);
    expect(find.textContaining('152 + 152 mm'), findsOneWidget);
    expect(find.text('S02'), findsOneWidget);
    expect(find.text('Ø114.3 × 6.02 mm'), findsOneWidget);
    await hit(t, keyOf('cut-iso-choose'));
    await hit(t, keyOf('cut-iso-piece-2'));
    expect(find.text('CUT 548.0 mm'), findsOneWidget);
    await hit(t, keyOf('cut-iso-prev'));
    await hit(t, keyOf('iso-full'));
    expect(find.text('CUT 1220.0 mm'), findsNothing);
    await hit(t, keyOf('iso-full'));
    await hit(t, keyOf('cut-iso-prev'));
    expect(find.text('CUT 1348.0 mm'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: CutListSummaryScreen(projectId: parts.first.projectId))));
    await settleReference(t);
    await asyncHit(t, keyOf('cut-iso-source'));
    await waitForImage(t);
    await hit(t, keyOf('cut-iso-next'));
    expect(find.text('CUT 1220.0 mm'), findsOneWidget);
    await t.pageBack();
    await settleReference(t);
    File(saved.imagePath!).deleteSync();
    await asyncHit(t, keyOf('cut-iso-source'));
    expect(find.textContaining('Przywróć zdjęcie'), findsOneWidget);
    await t.runAsync(() => IsoScanDao().deleteById(record.id));
    await asyncHit(t, keyOf('cut-iso-source'));
    expect(find.textContaining('Brak odczytu'), findsOneWidget);
    expect(
        (await t.runAsync(
                () => SegmentDao().listForProject(parts.first.projectId)))!
            .map((s) => s.cutMm),
        [1348, 1220, 548]);
  });

  testWidgets(
      'Failed or cancelled choice leaves no attachment and does not replace the scan',
      (t) async {
    await t.runAsync(() => seedReference());
    await start(t);
    picker.path = null;
    await asyncHit(t, keyOf('iso-restore-photo'));
    picker.path =
        (File('${folder.path}/bad.png')..writeAsBytesSync([1, 2, 3])).path;
    await asyncHit(t, keyOf('iso-restore-photo'));
    expect(find.textContaining('Nie można otworzyć zdjęcia'), findsOneWidget);
    await hit(t, find.text('Zamknij'));
    picker.path = file.path;
    await asyncHit(t, keyOf('iso-restore-photo'));
    await hit(t, find.text('Anuluj'));
    expect(debugHeatPhotosDirectoryOverride!.existsSync(), isFalse);
    expect((await t.runAsync(() => IsoScanDao().latest()))!.imagePath, isNull);
    expect(find.text('1200'), findsOneWidget);
  });

  testWidgets('Another restoration while comparing wins, stale copy cleaned up',
      (t) async {
    final record = await t.runAsync(() => seedReference());
    await start(t);
    await asyncHit(t, keyOf('iso-restore-photo'));
    await hit(t, keyOf('iso-sheet-match'));
    expect(
        await t.runAsync(() => IsoScanDao().restorePhoto(record!, file.path)),
        isTrue);
    await asyncHit(t, keyOf('iso-link-photo'));
    expect(
        (await t.runAsync(() => IsoScanDao().latest()))!.imagePath, file.path);
    // Cleanup runs after the stale write and the archive refresh.
    for (var n = 0;
        n < 100 && debugHeatPhotosDirectoryOverride!.listSync().isNotEmpty;
        n++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 60));
    }
    expect(debugHeatPhotosDirectoryOverride!.listSync(), isEmpty);
    expect(file.existsSync(), isTrue);
  });

  testWidgets(
      'Sign out during preview closes the sheet and cannot modify either account',
      (t) async {
    await t.runAsync(seedSignedInAccount);
    addTearDown(seedGuestAccount);
    await t.runAsync(() => seedReference());
    await start(t);
    await asyncHit(t, keyOf('iso-restore-photo'));
    await hit(t, keyOf('iso-sheet-match'));
    await t.runAsync(() => AccountService.instance.signOut());
    await settleReference(t);
    expect(keyOf('iso-link-photo'), findsNothing);
    expect(debugHeatPhotosDirectoryOverride!.existsSync(), isFalse);
    expect(await t.runAsync(() => IsoScanDao().listRecent()), isEmpty);
    await t.runAsync(seedSignedInAccount);
    expect((await t.runAsync(() => IsoScanDao().latest()))!.imagePath, isNull);
  });
}
