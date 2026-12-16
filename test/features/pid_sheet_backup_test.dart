import 'dart:async';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:cut_list_app/features/pid_model/pid_sheet_backup.dart';
import 'package:cut_list_app/features/pid_model/pid_backup_dialog.dart';
import 'package:image/image.dart' as img;
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_schedule.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_verification.dart';

import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cut_list_app/features/pid_model/pid_work_log.dart';
import 'package:cut_list_app/services/data_backup.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late String oldPath;
  late Database guestDatabase;
  late LocalRecordOwner owner;
  late PidWorkLog log;
  late PidDrawing drawing;
  const left = PipeTrace(20, 50, 45, 50, TraceInk.symbol,
      PidInfo(kind: PidKind.valve, tag: 'V-27', source: PidSource.reviewed));
  const right = PipeTrace(170, 50, 195, 50, TraceInk.symbol,
      PidInfo(kind: PidKind.valve, tag: 'V-27', source: PidSource.reviewed));
  final leftId = PidWorkLog.partKey(left), rightId = PidWorkLog.partKey(right);
  late _Picker picker;
  setUp(() async {
    picker = _Picker();
    FilePicker.platform = picker;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final previous = AccountService.instance;
    final client = MockClient((_) async => http.Response(
        jsonEncode({
          'token': 'fixture',
          'account': {'id': 'other-account'}
        }),
        200));
    final guest = AccountService.forTesting(client);
    AccountService.instance = guest;
    await guest.load();
    addTearDown(() {
      AccountService.instance = previous;
      guest.dispose();
      client.close();
    });
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    oldPath = await databaseFactory.getDatabasesPath();
    folder = Directory.systemTemp.createTempSync('pid-log-test-');
    await databaseFactory.setDatabasesPath(folder.path);

    guestDatabase = await PidStore.db();
    final bytes = img.encodePng(img.Image(width: 300, height: 225));

    owner = await LocalRecordOwner.capture();
    drawing = PidDrawing(300, 225, bytes, [left, right]);
    await PidStore.put(
        PidProject('work', 'Arkusz próbny', drawing, [], 'photo'), owner);
    log = PidWorkLog('work', owner);
    await log.write(
        leftId, 'old tag', PidWorkState.done, 'Tylko do użytku własnego',
        expected: null);
    await log.write(rightId, 'old tag', PidWorkState.started, 'Zostawić osłonę',
        expected: null);
    addTearDown(() async {
      await guestDatabase.close();
      await databaseFactory.setDatabasesPath(oldPath);
      folder.deleteSync(recursive: true);
    });
  });
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    await tap(t, find.text('Arkusz próbny'));
    expect(find.byType(PidPhotoReader), findsOneWidget);
  }

  test(
      'ZIP contains only approved sheet, restores marks, closeups and notes once',
      () async {
    final pipe = const PipeTrace(
        20,
        70,
        180,
        70,
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.pipe,
            tag: 'CW-32',
            source: PidSource.reviewed,
            flowMark: PidPipeFlowMark(.4, false, PidFlowSource.user)));
    await PidStore.edit('work', [left, right, pipe], owner);
    await PidStore.put(
        PidProject('skip', 'Excluded drawing', drawing, [], 'image'), owner);
    await PidStore.savePhoto('work', null, drawing.preview, owner);
    await PidStore.savePhoto('work', left, drawing.preview, owner);
    await PidStore.addSourceRegion(
        'work', const Rect.fromLTRB(.1, .2, .3, .4), owner);
    final copy = await PidSheetBackup.capture('work', owner);
    expect(copy.photos, 2);
    expect(copy.hasLegend, isTrue);
    expect(copy.jobs, 2);
    final bytes = copy.encode();
    final source = BytesZipSource(bytes);
    final files = readZipDirectory(source);
    expect(files.length, 4);
    final text = utf8.decode(readZipEntryBytes(source, files.first));
    expect(text, isNot(contains('Excluded drawing')));
    final read = PidSheetBackup.decode(bytes, owner);
    expect(read.name, 'Arkusz próbny');
    await expectLater(read.restore(), throwsA(isA<PidSheetExists>()));
    for (final table in ['detail_photos', 'source_regions', 'drawings']) {
      await guestDatabase.delete(table);
    }
    await read.restore();
    final project = (await PidStore.get('work', owner))!;
    expect(
        project.drawing.traces.last.info.flowMark!.source, PidFlowSource.user);
    expect(project.drawing.preview, drawing.preview);
    expect((await log.read())[leftId]!.memo, 'Tylko do użytku własnego');
    expect((await PidStore.sourceRegions('work', owner)).single,
        const Rect.fromLTRB(.1, .2, .3, .4));
    expect((await PidStore.photo('work', null, owner))!.$1, drawing.preview);
    expect((await PidStore.photo('work', left, owner))!.$1, drawing.preview);
    expect(await PidStore.get('skip', owner), isNull);
    await expectLater(read.restore(), throwsA(isA<PidSheetExists>()));
    expect((await log.read()).length, 2);
  });
  test(
      'DEXPI, retained arrows, schedule, PDF geometry and notes survive an account transfer between devices',
      () async {
    await AccountService.instance.signIn('fixture@example.invalid', 'test');
    final signed = await LocalRecordOwner.capture();
    final db = await PidStore.db(signed);
    addTearDown(db.close);
    const id = 'xml-private';
    final notes = [
      PidNote(
          'Vorlauf', const Rect.fromLTRB(2, 3, 7, 9), {'pl': 'Zasilanie'}, 1)
    ];
    final project = PidProject(
        id,
        'P-33',
        drawing,
        notes,
        'dexpi',
        PidIndustry.refrigeration,
        (unplaced: 4, artworkSkipped: 1),
        ['line-key']);
    await PidStore.put(project, signed, xmlRevision: 7);
    await PidStore.attachPdfGeometry(project, drawing.preview, [], signed);
    await PidStore.saveSchedule(
        id,
        [
          const PidScheduleRow(
              'parts.csv', 'Sheet', 4, 'P-33', 'V-27', {'type': 'valve'})
        ],
        signed);
    final xml = Uint8List.fromList(utf8.encode('<PlantModel/>'));
    await PidStore.keepXmlFile(id, 'pid.xml', xml, signed);
    final copy = await PidSheetBackup.capture(id, signed);
    expect(copy.hasRegister, isTrue);
    expect(copy.schedules, 1);
    expect(copy.guest, isFalse);
    final bytes = await copy.pack();
    for (final table in [
      'drawings',
      'xml_register_files',
      'xml_coverage',
      'part_schedules',
      'pdf_symbol_geometry',
      'xml_import_versions'
    ]) {
      await db.delete(table);
    }
    await AccountService.instance.signOut();
    await expectLater(
        PidSheetBackup.open(bytes, await LocalRecordOwner.capture()),
        throwsA(isA<PidSheetOwnerMismatch>()));
    await AccountService.instance.signIn('fixture@example.invalid', 'test');
    final fresh = await LocalRecordOwner.capture();
    await (await PidSheetBackup.open(bytes, fresh)).restore();
    final recovered = (await PidStore.get(id, fresh))!;
    expect(recovered.notes.single.translations['pl'], 'Zasilanie');
    expect(recovered.notes.single.readingTurns, 1);
    expect(recovered.industry, PidIndustry.refrigeration);
    expect(recovered.coverage!.unplaced, 4);
    expect(recovered.retainedAnchors, ['line-key']);
    expect(await PidStore.xmlRevision(id, fresh), 7);
    expect((await PidStore.xmlFile(id, fresh))!.$2, xml);
    expect((await PidStore.schedules(id, fresh)).single.tag, 'V-27');
    expect(await PidStore.hasPdfGeometry(id, fresh), isTrue);
  });

  test(
      'orphaned entries stop the transaction without adding any sheet or photos',
      () async {
    await PidStore.savePhoto('work', left, drawing.preview, owner);
    final copy = await PidSheetBackup.capture('work', owner);
    await guestDatabase.delete('drawings');
    await guestDatabase.delete('detail_photos');
    await guestDatabase.insert('field_work', {
      'drawing': 'work',
      'anchor': 'saved',
      'label': 'kept',
      'state': 'started',
      'memo': 'existing',
      'revision': 3
    });
    await expectLater(copy.restore(), throwsA(isA<PidSheetExists>()));
    expect(await PidStore.get('work', owner), isNull);
    expect(await PidStore.photo('work', left, owner), isNull);
    expect((await log.read()).values.single.memo, 'existing');
  });

  test(
      'save and pick one real ZIP, preserve original if the picker is cancelled',
      () async {
    final path = '${folder.path}/private.zip';
    final snapshot = await PidSheetBackup.capture('work', owner);
    expect(snapshot.matches([left, right]), isTrue);
    expect(snapshot.matches([right, left]), isFalse);
    picker.answer = () async => path;
    expect(await savePidSheet(snapshot, 'Save', () => owner.isCurrent), isTrue);
    final file = File(path);
    final bytes = await file.readAsBytes();
    expect(bytes.take(4), [80, 75, 3, 4]);
    picker.answer = () async => null;
    expect(
        await savePidSheet(snapshot, 'Save', () => owner.isCurrent), isFalse);
    expect(await file.readAsBytes(), bytes);
    picker.picked = FilePickerResult(
        [PlatformFile(name: 'copy.zip', size: bytes.length, path: path)]);
    final fromDisk = await pickPidSheet(owner, 'Open');
    expect(fromDisk!.jobs, 2);
    expect(fromDisk.preview, drawing.preview);
    picker.picked = FilePickerResult(
        [PlatformFile(name: 'big.zip', size: PidSheetBackup.maxBytes + 1)]);
    await expectLater(
        pickPidSheet(owner, 'Open'), throwsA(isA<PidSheetTooLarge>()));
  });

  test(
      'correct CRC cannot mix invalid states, columns or other drawings into one ZIP',
      () async {
    final bytes = (await PidSheetBackup.capture('work', owner)).encode();
    final source = BytesZipSource(bytes);
    final entries = readZipDirectory(source);
    for (final field in ['drawing', 'unknown', 'state']) {
      final meta =
          jsonDecode(utf8.decode(readZipEntryBytes(source, entries.first)));
      meta['rows']['field_work'][0][field] = 'wrong';
      final data = BytesBuilder();
      final zip = ZipBuilder(data.add);
      zip.addFile(entries.first.name, utf8.encode(jsonEncode(meta)));
      for (final file in entries.skip(1)) {
        zip.addFile(file.name, readZipEntryBytes(source, file));
      }
      zip.finish();
      expect(() => PidSheetBackup.decode(data.takeBytes(), owner),
          throwsA(anything));
    }
    expect((await log.read()).length, 2);
  });

  for (final variable in ['PID_PUMP_FILE', 'PID_CLOSEUP_FILE']) {
    final path = Platform.environment[variable];
    test(
        'local scan, ZIP and reopen preserve geometry, detail and labels for $variable',
        () async {
      final original =
          await scanPid(await File(path!).readAsBytes(), 'field.jpg');
      final copy = await PidSheetBackup.capture(original.id, owner);
      expect(copy.matches(original.drawing.traces), isTrue);
      final bytes = await copy.pack();
      final loaded = await PidSheetBackup.open(bytes, owner);
      expect(loaded.parts, greaterThan(0));
      expect(loaded.labels, greaterThan(0));
      await guestDatabase
          .delete('drawings', where: 'id=?', whereArgs: [original.id]);
      await loaded.restore();
      final saved = (await PidStore.get(original.id, owner))!;
      expect(saved.drawing.width, original.drawing.width);
      expect(saved.drawing.height, original.drawing.height);
      expect(saved.drawing.preview, orderedEquals(original.drawing.preview));
      expect(saved.drawing.detail, original.drawing.detail);
      expect(loaded.matches(saved.drawing.traces), isTrue);
      expect(saved.notes.map((v) => v.json()),
          original.notes.map((v) => v.json()));
      expect((await PidStore.recent(owner)).length, 2);

      // Verify a single stroke on the restored sheet. These values are
      // synthetic checks for the local store, not claims about the photograph.
      final parts = saved.drawing.traces;
      final index =
          parts.indexWhere((p) => p.info.canVerifyPipe && p.length > 0);
      expect(index, greaterThanOrEqualTo(0));
      final line = parts[index];
      const arrow = PidPipeFlowMark(.32, false, PidFlowSource.user);
      final checked = verifyPhotoPipe(line.info, 'QA-TEST', '32', 'QA')!;
      final next = [...parts]..[index] = line.withInfo(PidInfo.read({
          ...checked.toJson(),
          'flowMark': arrow.json(),
        }));
      expect(
          await PidStore.applyReference(original.id, parts, next, owner,
              drawing: saved.drawing, checkLegend: true),
          isTrue);
      final checkedCopy = await PidSheetBackup.capture(original.id, owner);
      final archive =
          await PidSheetBackup.open(await checkedCopy.pack(), owner);
      await guestDatabase
          .delete('drawings', where: 'id=?', whereArgs: [original.id]);
      await archive.restore();
      final again =
          await scanPid(await File(path).readAsBytes(), 'renamed.jpg');
      final stroke = again.drawing.traces[index];
      expect(PidStore.photoAnchor(stroke), PidStore.photoAnchor(line));
      expect(stroke.info.route, 'QA-TEST');
      expect(stroke.info.dn, '32');
      expect(stroke.info.pipeFluidCode, 'QA');
      expect(stroke.info.flowMark!.json(), arrow.json());
      expect(archive.matches(again.drawing.traces), isTrue);
      expect(again.drawing.preview, orderedEquals(original.drawing.preview));
    }, skip: path == null);
  }
  test('foreign account cannot view or apply the private snapshot', () async {
    final copy = await PidSheetBackup.capture('work', owner);
    final bytes = copy.encode();
    await AccountService.instance.signIn('fixture@example.invalid', 'test');
    final other = await LocalRecordOwner.capture();
    expect(() => PidSheetBackup.decode(bytes, other),
        throwsA(isA<PidSheetOwnerMismatch>()));
    expect(copy.encode, throwsA(isA<AccountException>()));
    await expectLater(copy.restore(), throwsA(isA<AccountException>()));
    expect(await PidStore.recent(other), isEmpty);
    await (await PidStore.db(other)).close();
  });
  test('corrupt image or truncated ZIP cannot replace a local drawing',
      () async {
    final bytes = (await PidSheetBackup.capture('work', owner)).encode();
    final files = readZipDirectory(BytesZipSource(bytes));
    bytes[files.last.localHeaderOffset + 30 + files.last.name.length] ^= 1;
    expect(() => PidSheetBackup.decode(bytes, owner), throwsA(anything));
    expect(() => PidSheetBackup.decode(bytes.sublist(0, 100), owner),
        throwsA(anything));
    expect((await log.read()).length, 2);
  });

  testWidgets(
      'no export before approval, no file after account switch in picker',
      (t) async {
    await open(t);
    final save = find.byKey(const Key('pid-backup-save'));
    await tap(t, save);
    expect(find.textContaining('szyfrowany'), findsOneWidget);
    expect(picker.calls, 0);
    await tap(t, find.text('Anuluj'));
    expect(picker.calls, 0);
    await tap(t, save);
    final pending = Completer<String?>();
    picker.answer = () => pending.future;
    await t.ensureVisible(find.text('Zapisz ZIP'));
    await t.tap(find.text('Zapisz ZIP'));
    for (int i = 0; i < 80 && picker.calls == 0; i++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(picker.calls, 1);
    expect(picker.name, isNot(contains('Arkusz')));
    await t.runAsync(() => AccountService.instance.signIn('other', 'pass'));
    await t.pumpAndSettle();
    final path = '${folder.path}/secret.zip';
    pending.complete(path);
    await t.pumpAndSettle();
    expect(File(path).existsSync(), isFalse);
    expect(find.textContaining('Arkusz próbny'), findsNothing);
  });
  testWidgets(
      'a saved sheet opens at its drawing on a small phone, including after scrolling to the picker',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 640);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(1.5)),
                child: child!),
            home: const Scaffold(
                body: PidModelPage(),
                bottomNavigationBar: SizedBox(height: 64)))));
    await t.pumpAndSettle();
    final saved = find.text('Arkusz próbny');
    final initial = t.getRect(saved);
    await tap(t, saved);
    final image = find.byWidgetPredicate(
        (w) => w is Image && w.semanticLabel == 'Original process drawing');
    final box = t.getRect(image);
    expect(box.bottom, lessThanOrEqualTo(576),
        reason: 'the pipe drawing fits above navigation');
    expect(box.top, greaterThanOrEqualTo(kToolbarHeight));
    expect(initial.bottom, lessThanOrEqualTo(576),
        reason: 'returning fitters see the saved sheet without scrolling');
    expect(find.byKey(const ValueKey('pid-photo-search')).hitTestable(),
        findsOneWidget);
    expect(find.text('My work · 1/2').hitTestable(), findsOneWidget);
    await t.tapAt(Offset(
        box.left + box.width * 32 / 300, box.top + box.height * 50 / 225));
    await t.pumpAndSettle();
    expect(find.textContaining('V-27'), findsWidgets);
  });

  testWidgets(
      'restore from empty reader requires confirmation and reopens the drawing',
      (t) async {
    final bytes = (await PidSheetBackup.capture('work', owner)).encode();
    await guestDatabase.delete('drawings');
    picker.picked = FilePickerResult(
        [PlatformFile(name: 'backup.zip', size: bytes.length, bytes: bytes)]);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    Future<void> start() async {
      final button = find.byKey(const Key('pid-backup-read'));
      await Scrollable.ensureVisible(t.element(button), alignment: .45);
      await t.pumpAndSettle();
      await t.tap(button);
      for (int i = 0; i < 80 && find.text('Przywróć').evaluate().isEmpty; i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pumpAndSettle();
      expect(find.text('Przywróć'), findsOneWidget);
    }

    await start();
    await tap(t, find.text('Anuluj'));
    expect(await PidStore.recent(owner), isEmpty);
    await start();
    await tap(t, find.text('Przywróć'));
    expect(find.byType(PidPhotoReader), findsOneWidget);
    expect((await log.read()).length, 2);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await start();
    await tap(t, find.text('Przywróć'));
    expect(find.textContaining('Arkusz już istnieje'), findsOneWidget);
  });
}

class _Picker extends FilePicker {
  FilePickerResult? picked;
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
    return picked;
  }

  int calls = 0;
  String? name;
  Future<String?> Function() answer = () async => null;
  @override
  Future<String?> saveFile(
      {String? dialogTitle,
      String? fileName,
      String? initialDirectory,
      FileType type = FileType.any,
      List<String>? allowedExtensions,
      Uint8List? bytes,
      bool lockParentWindow = false}) {
    calls++;
    name = fileName;
    return answer();
  }
}
