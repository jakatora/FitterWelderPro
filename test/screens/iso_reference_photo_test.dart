import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_scanner_screen.dart';
import 'package:cut_list_app/services/heat_photo_storage.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/widgets/iso_reference_photo.dart';
import '../support/test_database.dart';
import '../support/test_account.dart';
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
  });
  tearDown(() async {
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
    await hit(t, keyOf('scan-open-review'));
    await hit(t, keyOf('scan-iso-s2'));
    await waitForImage(t);
    await t.enterText(keyOf('scan-dimension-value'), '60"');
    await hit(t, keyOf('scan-save-dimension'));
    expect(find.text('CUT 1220.0 mm'), findsOneWidget);
    expect(find.text('Suma CUT: 3116.0 mm'), findsOneWidget);
    await asyncHit(t, find.text('Zapisz projekt'));
    final parts = await t.runAsync(() async {
      final project = (await ProjectDao().listAll())
          .singleWhere((p) => p.name == 'ISO • 01');
      return SegmentDao().listForProject(project.id);
    });
    expect(parts!.map((s) => s.isoMm), [1500, 1524, 700]);
    expect(parts.map((s) => s.cutMm), [1348, 1220, 548]);
    expect((await SharedPreferences.getInstance()).getInt('iso_scan_count_v1'),
        isNull);
    await settleReference(t);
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
