import 'dart:async';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:cut_list_app/features/pid_model/pid_work_export.dart';
import 'package:image/image.dart' as img;
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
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
import 'pid_repeated_scan_test.dart' show xmlLine;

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

  Finder key(String id) => find.byKey(ValueKey('pid-work-$id'));
  Future<void> open(WidgetTester t) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    await tap(t, find.text('Arkusz próbny'));
    expect(find.byType(PidPhotoReader), findsOneWidget);
  }

  test('printed labels verify separately and match only their location',
      () async {
    final a = PidNote('P', const Rect.fromLTWH(20, 30, 10, 10));
    final b = PidNote('P', const Rect.fromLTWH(120, 30, 10, 10));
    final drawingId = 'printed';
    await PidStore.put(
        PidProject(drawingId, 'other', drawing, [a, b], 'photo'), owner);
    final notes = PidWorkLog(drawingId, owner);
    final id = PidWorkLog.labelKey(a);
    final saved =
        await notes.write(id, 'P', PidWorkState.done, 'hello', expected: null);
    final expected = {id: (revision: saved!.revision, signature: 'P')};
    await notes.checkExport(expected, 300, 225);
    await expectLater(
        notes.checkExport(expected, 225, 300), throwsA(isA<PidWorkConflict>()));
    await guestDatabase.update(
        'drawings',
        {
          'notes': jsonEncode([b.json()])
        },
        where: 'id=?',
        whereArgs: [drawingId]);
    await expectLater(
        notes.checkExport(expected, 300, 225), throwsA(isA<PidWorkConflict>()));
  });

  final next = find.byKey(const ValueKey('pid-export-next'));
  Finder row(String id) => find.byKey(ValueKey(('pid-export-row', id)));
  Finder note(String id) => find.byKey(ValueKey(('pid-export-note', id)));
  Future<void> choose(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(580, 1060);
    addTearDown(t.view.reset);
    await open(t);
    await tap(t, key('list'));
    await tap(t, key('export'));
  }

  for (final registered in [true, false]) {
    testWidgets(
        'a saved DEXPI warning follows the correct CSV rows, registered=$registered',
        (t) async {
      final id = 'export-dexpi-$registered';
      final pipe = xmlLine('A', 20, 180, mark: PidFlowSource.user);
      final other = xmlLine('B', 20, 180, y: 185);
      final marked = PidWorkLog.partKey(pipe);
      final unchanged = PidWorkLog.partKey(other);
      PidProject sample(bool shifted) => PidProject(
          id,
          'DEXPI-test',
          PidDrawing(300, 225, drawing.preview,
              [shifted ? xmlLine('A', 21, 180) : pipe, other]),
          [],
          registered ? 'photo' : 'dexpi',
          PidIndustry.general,
          (unplaced: 0, artworkSkipped: 0));
      await PidStore.put(sample(false), owner, xmlRevision: 1);
      final entries = PidWorkLog(id, owner);
      for (final a in [marked, unchanged]) {
        await entries.write(a, 'label', PidWorkState.started, 'private test',
            expected: null);
      }
      await PidStore.refreshXml(sample(true), 2, owner,
          registeredPhoto: registered);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(720, 1200);
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: const MaterialApp(home: PidModelPage())));
      await t.pumpAndSettle();
      await tap(t, find.text('DEXPI-test'));
      await tap(t, key('list'));
      await tap(t, key('export'));
      await tap(t, find.text('Zaznacz wszystko'));
      await tap(t, next);
      const flag = 'Poprzedni odczyt DEXPI';
      expect(find.textContaining(flag), findsNWidgets(registered ? 1 : 2));
      final file = File('${folder.path}/previous.csv');
      picker.answer = () async => file.path;
      await t.runAsync(() async {
        await t.tap(next);
      });
      for (var i = 0; i < 50 && !file.existsSync(); i++) {
        await t.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pumpAndSettle();
      final csv = file.readAsStringSync();
      expect(flag.allMatches(csv), hasLength(registered ? 1 : 2));
      expect(csv, contains('w lewo'));
      expect(csv, isNot(contains('private')));
      expect(csv, isNot(contains('DEXPI-test')));
    });
  }

  test(
      'a database snapshot keeps the DEXPI warning, legend and log for their owner',
      () async {
    const sheet = 'xml-history';
    final pipe = xmlLine('A', 20, 180, mark: PidFlowSource.user);
    PidProject data(bool updated) => PidProject(
        sheet,
        'DEXPI-test',
        PidDrawing(300, 225, drawing.preview,
            [pipe, if (updated) xmlLine('B', 160, 35)]),
        [],
        'dexpi',
        PidIndustry.general,
        (unplaced: 0, artworkSkipped: 0));
    await PidStore.put(data(false), owner, xmlRevision: 1);
    final key = PidWorkLog.partKey(pipe);
    final entry = await PidWorkLog(sheet, owner)
        .write(key, 'CW', PidWorkState.started, 'private test', expected: null);
    await PidStore.savePhoto(sheet, null, drawing.preview, owner);
    await PidStore.refreshXml(data(true), 2, owner);
    final original = (await PidStore.get(sheet, owner))!;
    expect(original.retainedAnchors, [PidStore.retainedKey(pipe)]);
    await PidStore.put(
        PidProject(
            'copy',
            'copy',
            original.drawing,
            original.notes,
            original.origin,
            original.industry,
            original.coverage,
            original.retainedAnchors),
        owner,
        xmlRevision: 1);
    final dest = await Directory('${folder.path}/copy').create();
    final fileName = File(guestDatabase.path).uri.pathSegments.last;
    await guestDatabase.execute('VACUUM INTO ?', ['${dest.path}/$fileName']);
    await guestDatabase.close();
    await databaseFactory.setDatabasesPath(dest.path);
    await AccountService.instance.signIn('fixture@example.invalid', 'test');
    final other = await LocalRecordOwner.capture();
    final db2 = await PidStore.db(other);
    try {
      expect(await PidStore.get(sheet, other), isNull);
      expect(await PidWorkLog(sheet, other).read(), isEmpty);
      await expectLater(
          PidStore.get(sheet, owner), throwsA(isA<AccountException>()));
    } finally {
      await db2.close();
    }
    await AccountService.instance.signOut();
    final guest = await LocalRecordOwner.capture();
    guestDatabase = await PidStore.db(guest);
    final recovered = (await PidStore.get(sheet, guest))!;
    expect(recovered.retainedAnchors, original.retainedAnchors);
    expect((await PidStore.get('copy', guest))!.retainedAnchors,
        original.retainedAnchors);
    expect(await PidStore.xmlRevision(sheet, guest), 1);
    expect((await PidStore.photo(sheet, null, guest))!.$1, drawing.preview);
    final entries = PidWorkLog.forProject(recovered, guest);
    expect((await entries.read())[key]!.memo, 'private test');
    expect(entries.previousReading(pipe), isTrue);
    final expected = {
      key: (
        revision: entry!.revision,
        signature: PidWorkLog.partSignature(pipe)
      )
    };
    await entries.checkExport(expected, 300, 225);
    await PidStore.refreshXml(data(false), 3, guest);
    expect((await PidStore.get(sheet, guest))!.retainedAnchors, isEmpty);
    expect(await PidStore.xmlRevision(sheet, guest), 3);
    await expectLater(entries.checkExport(expected, 300, 225),
        throwsA(isA<PidWorkConflict>()));
  });

  test(
      'a new retained-arrow warning invalidates a preview without a geometry edit',
      () async {
    final expected = {
      leftId: (
        revision: (await log.read())[leftId]!.revision,
        signature: PidWorkLog.partSignature(left)
      )
    };
    await log.checkExport(expected, 300, 225);
    await guestDatabase.insert('xml_import_versions', {
      'drawing': 'work',
      'revision': 1,
      'retainedAnchors': jsonEncode([PidStore.retainedKey(left)])
    });
    await expectLater(
        log.checkExport(expected, 300, 225), throwsA(isA<PidWorkConflict>()));
  });

  for (final (source, turn) in [
    (PidFlowSource.user, false),
    (PidFlowSource.user, true),
    (PidFlowSource.unreadable, false),
    (PidFlowSource.unreadable, true),
  ]) {
    testWidgets(
        'a verified line keeps its work item and reports fluid and direction · $source · turn=$turn',
        (t) async {
      const pipe =
          PipeTrace(30, 95, 155, 95, TraceInk.red, PidInfo(route: 'A-10'));
      final id = PidWorkLog.partKey(pipe);
      final original = [left, right, pipe];
      expect(
          await PidStore.applyReference(
              'work', drawing.traces, original, owner),
          isTrue);
      await log.write(id, 'A-10', PidWorkState.started, 'private test',
          expected: null);
      final verified = verifyPhotoPipe(pipe.info, 'A-10', '32', 'R717')!;
      final checked = pipe.withInfo(PidInfo.read({
        ...verified.toJson(),
        'flowMark': PidPipeFlowMark(.5, false, source).json()
      }));
      expect(PidWorkLog.partKey(checked), id);
      expect(
          await PidStore.applyReference(
              'work', original, [left, right, checked], owner),
          isTrue);
      if (turn) await PidStore.turnViewLeft('work', owner);
      await choose(t);
      await tap(t, row(id));
      await tap(t, next);
      expect(find.textContaining('R717 (wpis użytkownika)'), findsOneWidget);
      expect(find.textContaining('private test'), findsNothing);
      final file = File('${folder.path}/manual.csv');
      picker.answer = () async => file.path;
      await t.runAsync(() async {
        await t.tap(next);
      });
      for (var i = 0; i < 50 && !file.existsSync(); i++) {
        await t.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pumpAndSettle();
      final csv = file.readAsStringSync();
      expect(csv, contains('R717 (wpis użytkownika)'));
      if (turn) {
        expect(csv, contains('dół pośrodku'));
        expect(csv, contains('90° w lewo'));
        expect(csv, contains('42,2%'));
        expect(csv, contains('69,2%'));
      }
      expect(csv, isNot(contains('DEXPI')));
      expect(csv, isNot(contains('private test')));
      if (source == PidFlowSource.user) {
        expect(
            csv,
            contains(turn
                ? 'Kierunek na arkuszu · w dół (wpis użytkownika)'
                : 'Kierunek na arkuszu · w lewo (wpis użytkownika)'));
      } else {
        expect(csv, contains('Kierunek nieustalony'));
        expect(csv, isNot(contains('Kierunek na arkuszu ·')));
        expect(csv, isNot(contains('w dół')));
      }
      final signature = {
        id: (
          revision: (await log.read())[id]!.revision,
          signature: PidWorkLog.partSignature(checked)
        )
      };
      await log.checkExport(signature, 300, 225);
      final reversed = PipeTrace(155, 95, 30, 95, TraceInk.red, checked.info);
      expect(PidWorkLog.partKey(reversed), id);
      await PidStore.edit('work', [left, right, reversed], owner);
      await expectLater(log.checkExport(signature, 300, 225),
          throwsA(isA<PidWorkConflict>()));
    });
  }

  test('quoted UTF8 headers, formula-like text, delimiters and note omission',
      () {
    const sample = (
      title: '\t=1+1',
      place: 'north, west',
      status: 'Done',
      fluid: 'WKA',
      note: ''
    );
    final bytes = pidWorkCsv([sample], polish: false);
    expect(bytes.take(3), [239, 187, 191]);
    expect(utf8.decode(bytes),
        '"Item","Position on sheet","Work status","Fluid code"\r\n"\'=1+1","north, west","Done","WKA"\r\n');
    final withNotes = pidWorkCsv([
      (
        title: 'Rura "B"; DN 25',
        place: 'góra',
        status: 'W toku',
        fluid: '',
        note: ' \n@TEST\r\nłódź'
      )
    ], polish: true);
    expect(utf8.decode(withNotes),
        contains('"Rura ""B""; DN 25";"góra";"W toku";"";"\'@TEST łódź"'));
    expect(() => pidWorkCsv([], polish: false), throwsFormatException);
  });

  test(
      'save in a temporary folder, then reject changed geometry after selecting a path',
      () async {
    final entries = await log.read();
    final expected = {
      leftId: (
        revision: entries[leftId]!.revision,
        signature: PidWorkLog.partSignature(left)
      )
    };
    const data = [
      (title: 'V-27', place: 'X 10% Y 22%', status: 'Done', fluid: '', note: '')
    ];
    final file = File('${folder.path}/report.csv');
    Future<bool> save() => savePidWorkCsv(data,
        polish: false,
        current: () => owner.isCurrent,
        verify: () => log.checkExport(expected, 300, 225));
    picker.answer = () async => file.path;
    expect(await save(), isTrue);
    expect(file.readAsBytesSync(), pidWorkCsv(data, polish: false));
    expect(picker.name, startsWith('PID_work_'));
    expect(picker.name, isNot(contains('Arkusz')));
    await file.writeAsString('existing data');
    picker.answer = () async {
      await PidStore.edit('work', [right], owner);
      return file.path;
    };
    await expectLater(save(), throwsA(isA<PidWorkConflict>()));
    expect(file.readAsStringSync(), 'existing data');
    expect(folder.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  testWidgets(
      'explicit selection and notes, back, deselect and cancel, then retry after failure',
      (t) async {
    await choose(t);
    expect(t.widget<FilledButton>(next).onPressed, isNull);
    await tap(t, row(rightId));
    expect(t.widget<CheckboxListTile>(note(rightId)).value, isFalse);
    await tap(t, next);
    expect(find.text('Podgląd CSV'), findsOneWidget);
    expect(find.text('Zostawić osłonę'), findsNothing);
    expect(find.text('Tylko do użytku własnego'), findsNothing);
    expect(find.textContaining('X\u00a060,8%'), findsOneWidget);
    expect(find.textContaining('X\u00a010,8%'), findsNothing);
    await tap(t, find.byTooltip('Wróć'));
    await tap(t, note(rightId));
    await tap(t, row(rightId));
    await tap(t, find.text('Zaznacz wszystko'));
    expect(t.widget<CheckboxListTile>(note(rightId)).value, isFalse);
    await tap(t, note(rightId));
    await tap(t, next);
    expect(find.text('Zostawić osłonę'), findsOneWidget);
    expect(find.text('Tylko do użytku własnego'), findsNothing);
    await tap(t, next);
    expect(picker.calls, 1);
    expect(find.text('Podgląd CSV'), findsOneWidget);
    picker.answer = () async => throw const FileSystemException();
    await tap(t, next);
    expect(find.textContaining('Nie udało się zapisać CSV'), findsOneWidget);
    expect(picker.calls, 2);
  });

  testWidgets('a newer note cannot silently replace the preview', (t) async {
    await choose(t);
    await tap(t, row(rightId));
    await tap(t, note(rightId));
    await tap(t, next);
    final old = (await log.read())[rightId]!;
    await log.write(rightId, 'V-27', PidWorkState.done, 'Nowa prywatna treść',
        expected: old.revision);
    await tap(t, next);
    expect(picker.calls, 0);
    expect(find.textContaining('Dane się zmieniły'), findsOneWidget);
    expect(find.textContaining('Nowa prywatna treść'), findsNothing);
    await tap(t, next);
    expect(find.text('Podgląd CSV'), findsNothing);
    expect(find.text('Moje prace · 2/2'), findsOneWidget);
  });

  testWidgets('a detached mark is not included by select all', (t) async {
    await PidStore.edit('work', [right], owner);
    await choose(t);
    expect(t.widget<CheckboxListTile>(row(leftId)).onChanged, isNull);
    await tap(t, find.text('Zaznacz wszystko'));
    await tap(t, next);
    expect(find.textContaining('Pozycje · 1'), findsOneWidget);
    expect(find.textContaining('X\u00a060,8%'), findsOneWidget);
    expect(find.textContaining('X\u00a010,8%'), findsNothing);
  });
  testWidgets(
      'changing account while the system picker is open suppresses file delivery',
      (t) async {
    final pending = Completer<String?>();
    picker.answer = () => pending.future;
    final path = '${folder.path}/blocked.csv';
    await choose(t);
    await tap(t, row(leftId));
    await tap(t, note(leftId));
    await tap(t, next);
    await tap(t, next);
    expect(picker.calls, 1);
    await t.runAsync(
        () => AccountService.instance.signIn('other', 'fixture-password'));
    await t.pumpAndSettle();
    pending.complete(path);
    await t.pumpAndSettle();
    expect(find.textContaining('Tylko do użytku własnego'), findsNothing);
    expect(find.text('Podgląd CSV'), findsNothing);
    expect(File(path).existsSync(), isFalse);
  });
}

class _Picker extends FilePicker {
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
