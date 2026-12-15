import 'package:image/image.dart' as img;
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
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
  setUp(() async {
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
    addTearDown(() async {
      await guestDatabase.close();
      await databaseFactory.setDatabasesPath(oldPath);
      folder.deleteSync(recursive: true);
    });
  });
  test(
      'existing v7 databases upgrade on open, entries survive a corrected tag and rotation of endpoints',
      () async {
    await guestDatabase.execute('DROP TRIGGER delete_field_work');
    await guestDatabase.execute('DROP TABLE field_work');
    await guestDatabase.close();
    guestDatabase = await PidStore.db(owner);
    expect(await guestDatabase.getVersion(), 7);
    final key = PidWorkLog.partKey(left);
    final saved = await log.write(
        key, 'V-27', PidWorkState.started, '  Wymiana  ',
        expected: null);
    expect(saved!.memo, 'Wymiana');
    expect(PidWorkLog.partKey(right), isNot(key));
    const updated = PipeTrace(45, 50, 20, 50, TraceInk.symbol,
        PidInfo(kind: PidKind.valve, tag: 'V-52', source: PidSource.edited));
    expect(PidWorkLog.partKey(updated), key);
    await PidStore.edit('work', [updated, right], owner);
    await guestDatabase.close();
    guestDatabase = await PidStore.db(owner);
    final reopened = await PidStore.get('work', owner);
    expect(reopened!.drawing.traces.first.info.tag, 'V-52');
    final rows = await log.read();
    expect(rows[key]?.memo, 'Wymiana');
    expect(rows[PidWorkLog.partKey(right)], isNull);
    expect(reopened.notes, isEmpty);
    expect(jsonEncode(reopened.drawing.traces.map((p) => p.toJson()).toList()),
        isNot(contains('Wymiana')));
    final another = PidWorkLog('other', owner);
    expect(await another.read(), isEmpty);
    await guestDatabase.delete('drawings', where: 'id=?', whereArgs: ['work']);
    expect(await log.read(), isEmpty);
    await expectLater(
        log.write(key, 'V-27', PidWorkState.done, '', expected: null),
        throwsA(isA<PidWorkConflict>()));
  });

  test('same label at another position, rejected input and concurrent edits',
      () async {
    final key =
        PidWorkLog.labelKey(PidNote('P', const Rect.fromLTWH(10, 30, 10, 10)));
    final other =
        PidWorkLog.labelKey(PidNote('P', const Rect.fromLTWH(110, 30, 10, 10)));
    expect(other, isNot(key));
    await expectLater(
        log.write(key, 'P', PidWorkState.planned, 'x' * 1001, expected: null),
        throwsFormatException);
    final a =
        await log.write(key, 'P', PidWorkState.planned, '', expected: null);
    final b = await log.write(key, 'P', PidWorkState.done, 'OK',
        expected: a!.revision);
    for (final stale in [null, a.revision]) {
      await expectLater(log.write(key, 'P', null, '', expected: stale),
          throwsA(isA<PidWorkConflict>()));
    }
    expect((await log.read())[key]?.memo, 'OK');
    await log.write(key, 'P', null, '', expected: b!.revision);
    expect(await log.read(), isEmpty);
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

  Future<void> start(WidgetTester t) async {
    await open(t);
    await tap(t, find.byKey(const ValueKey('pid-photo-search')));
    await t.enterText(find.byType(TextField), 'V-27');
    await t.pumpAndSettle();
    await tap(t, find.byType(ListTile).last);
    await tap(t, key('edit'));
    await tap(t, key('started'));
    await t.enterText(key('note'), 'Przy wejściu');
  }

  testWidgets(
      'save on second valve, reopen from the work list, complete, cancel deletion then remove',
      (t) async {
    await start(t);
    await tap(t, key('save'));
    expect(find.text('Moje prace · 0/1'), findsOneWidget);
    expect(find.text('Przy wejściu'), findsOneWidget);
    final entries = await log.read();
    expect(entries.keys, [PidWorkLog.partKey(right)]);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await open(t);
    await tap(t, key('list'));
    await tap(
        t, find.byKey(ValueKey(('work-entry', PidWorkLog.partKey(right)))));
    await tap(t, key('edit'));
    expect(t.widget<TextField>(key('note')).controller!.text, 'Przy wejściu');
    await tap(t, key('done'));
    await tap(t, key('save'));
    expect(find.text('Moje prace · 1/1'), findsOneWidget);
    await tap(t, key('edit'));
    await tap(t, key('remove'));
    await tap(t, find.text('Anuluj').last);
    expect((await log.read()).values.single.state, PidWorkState.done);
    await tap(t, key('remove'));
    await tap(t, key('confirm'));
    expect(key('list'), findsNothing);
    expect(await log.read(), isEmpty);
  });

  testWidgets(
      'the work list disambiguates two identical valve tags on the sheet',
      (t) async {
    await log.write(PidWorkLog.partKey(left), 'V-27', PidWorkState.done, '',
        expected: null);
    await log.write(PidWorkLog.partKey(right), 'V-27', PidWorkState.started, '',
        expected: null);
    await open(t);
    await tap(t, key('list'));
    expect(find.textContaining('góra po lewej'), findsOneWidget);
    expect(find.textContaining('góra pośrodku'), findsOneWidget);
    await tap(t, find.textContaining('góra po lewej'));
    expect(find.text('Gotowe'), findsOneWidget);
  });

  testWidgets(
      'stale editor allows copying the draft and refreshes the latest status',
      (t) async {
    await start(t);
    await log.write(
        PidWorkLog.partKey(right), 'V-27', PidWorkState.done, 'Nowy wpis',
        expected: null);
    await tap(t, key('save'));
    expect(find.textContaining('Wpis zmienił się'), findsOneWidget);
    expect(t.widget<TextField>(key('note')).controller!.text, 'Przy wejściu');
    await tap(t, key('save'));
    expect(find.text('Nowy wpis'), findsOneWidget);
    expect(find.text('Moje prace · 1/1'), findsOneWidget);
  });

  testWidgets(
      'unmatched entries remain recoverable without attaching to a different valve',
      (t) async {
    await log.write(PidWorkLog.partKey(left), 'V-27', PidWorkState.started,
        'Pierwotna lokalizacja',
        expected: null);
    await PidStore.edit('work', [right], owner);
    await open(t);
    await tap(t, key('list'));
    expect(find.textContaining('Sprawdź położenie'), findsOneWidget);
    await tap(t, find.textContaining('Pierwotna lokalizacja'));
    expect(t.widget<TextField>(key('note')).controller!.text,
        'Pierwotna lokalizacja');
    await tap(t, find.text('Anuluj'));
    expect(key('edit'), findsNothing);
    expect((await log.read())[PidWorkLog.partKey(right)], isNull);
  });

  testWidgets('session switch closes pending edit and prevents reads or writes',
      (t) async {
    await start(t);
    await t.runAsync(
        () => AccountService.instance.signIn('other', 'fixture-password'));
    await t.pumpAndSettle();
    expect(key('note'), findsNothing);
    expect(find.text('Przy wejściu'), findsNothing);
    expect(find.byType(PidPhotoReader), findsNothing);
    await expectLater(log.read(), throwsA(isA<AccountException>()));
    await expectLater(
        log.write('a', 'P', PidWorkState.done, '', expected: null),
        throwsA(isA<AccountException>()));
    expect(await guestDatabase.query('field_work'), isEmpty);
    await t.runAsync(() async {
      final second = await LocalRecordOwner.capture();
      final db = await PidStore.db(second);
      try {
        final secondLog = PidWorkLog('work', second);
        expect(await secondLog.read(), isEmpty);
        await PidStore.put(
            PidProject('work', 'Arkusz próbny', drawing, [], 'photo'), second);
        await secondLog.write(PidWorkLog.partKey(left), 'V-27',
            PidWorkState.done, 'Tylko drugie konto',
            expected: null);
        expect(
            (await secondLog.read()).values.single.memo, 'Tylko drugie konto');
        expect(await guestDatabase.query('field_work'), isEmpty);
      } finally {
        await db.close();
      }
    });
  });
}
