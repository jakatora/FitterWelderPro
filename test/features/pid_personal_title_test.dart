import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_saved_drawings.dart';
import 'package:cut_list_app/features/pid_model/pid_sheet_backup.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const cameraName = 'scaled_90d967d6-e7f6-41f6-8ed9-24790ed9966e123456789.jpg';
const localTitle = 'Hala 3 • CW-12';
const photoLabel = 'Zdjęcie · 90D967';
const cameraId = 'photo1';
Finder keyOf(String s) => find.byKey(Key(s));

Future<void> seedDrawings() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final previous = AccountService.instance;
  final client = MockClient((_) async =>
      http.Response('{"token":"test","account":{"id":"other"}}', 200));
  final guest = AccountService.forTesting(client);
  AccountService.instance = guest;
  await guest.load();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  final path = await databaseFactory.getDatabasesPath();
  final temp = Directory.systemTemp.createTempSync('pid-title-');
  await databaseFactory.setDatabasesPath(temp.path);
  final db = await PidStore.db();
  addTearDown(() async {
    AccountService.instance = previous;
    guest.dispose();
    client.close();
    await db.close();
    await databaseFactory.setDatabasesPath(path);
    temp.deleteSync(recursive: true);
  });
  final owner = await LocalRecordOwner.capture();
  final drawing = PidDrawing(1000, 700,
      File('test/fixtures/pid_monochrome.png').readAsBytesSync(), []);
  for (final entry in {
    'extra': 'Rev_3.pdf · strona 1/2',
    'older': 'A-7704-CWS-100_B03_2026-09-12.png',
    'file': 'QA_PIPE_DN40.png',
    cameraId: cameraName
  }.entries) {
    await PidStore.put(
        PidProject(entry.key, entry.value, drawing, [], 'image'), owner);
  }
  await db.update('drawings', {'updated': 1797353112000});
  await db.update('drawings', {'updated': 1797353212000},
      where: 'id=?', whereArgs: [cameraId]);
}

Future<void> hit(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> home(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pumpAndSettle();
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: PidModelPage())));
  await t.pumpAndSettle();
}

Future<void> seedRevisions() async {
  final db = await PidStore.db();
  for (final id in ['older', 'file']) {
    await db.update('drawings', {'updated': 1797354112000, 'name': 'CW-12.png'},
        where: 'id=?', whereArgs: [id]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(seedDrawings);
  testWidgets(
      'matching private titles and colliding short codes remain distinct independent of list order',
      (t) async {
    await home(t);
    final context = t.element(find.byType(PidModelPage));
    final entries = [
      {'id': '4163', 'name': 'P.pdf', 'personalTitle': 'CW    12'},
      {'id': '8864', 'name': 'Q.png', 'personalTitle': 'cw 12'},
      {'id': 'single', 'name': 'P.pdf', 'personalTitle': 'CW 13'},
    ];
    final codes = pidDuplicateCodes(context, entries);
    expect(codes.keys, unorderedEquals(['4163', '8864']));
    expect(codes.values.toSet(), hasLength(2));
    expect(codes.values, everyElement(startsWith('95D436')));
    expect(pidDuplicateCodes(context, entries.reversed.toList()), codes);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
  });
  testWidgets(
      'same-day duplicate titles stay distinguishable through search and opening',
      (t) async {
    await seedRevisions();
    await home(t);
    expect(find.text('CW-12.png'), findsNWidgets(2));
    final dup = find.textContaining('Ta sama nazwa');
    expect(dup, findsNWidgets(2));
    final labels = t.widgetList<Text>(dup).map((w) => w.data!).toList();
    expect(labels.toSet(), hasLength(2));
    final code = labels.last.split('#').last;
    await hit(t, find.textContaining('Szukaj we wszystkich'));
    await t.enterText(
        keyOf('pid-history-search'), 'cw-12 #${code.toLowerCase()}');
    await t.pumpAndSettle();
    final selected = find.descendant(
        of: find.byType(Dialog), matching: find.text('CW-12.png'));
    expect(selected, findsOneWidget);
    await hit(t, selected);
    expect(find.textContaining('#$code'), findsOneWidget);
    expect(find.textContaining('Sprawdź rewizję'), findsOneWidget);
    await hit(t, keyOf('pid-edit-title'));
    await t.enterText(keyOf('pid-title-input'), 'CW-12 • Rev B');
    await hit(t, keyOf('pid-title-save'));
    expect(find.textContaining('Sprawdź rewizję'), findsNothing);
    final items = await PidStore.recent();
    expect(items.singleWhere((r) => r['id'] == 'older')['personalTitle'],
        'CW-12 • Rev B');
    expect(
        items.singleWhere((r) => r['id'] == 'file')['personalTitle'], isNull);
    await home(t);
    expect(dup, findsNothing);
    expect(find.text('CW-12 • Rev B'), findsOneWidget);
    expect(find.text('CW-12.png'), findsOneWidget);
  });
  testWidgets(
      'camera title survives reopening, original name remains searchable and resettable',
      (t) async {
    await home(t);
    expect(find.text('Rev_3.pdf'), findsOneWidget);
    expect(find.text('Strona 1/2'), findsOneWidget);
    expect(find.text(cameraName), findsNothing);
    await hit(t, find.text(photoLabel));
    expect(find.byType(PidPhotoReader), findsOneWidget);
    await hit(t, keyOf('pid-edit-title'));
    await t.enterText(keyOf('pid-title-input'), localTitle);
    await hit(t, keyOf('pid-title-save'));
    expect(find.text(localTitle), findsOneWidget);
    await home(t);
    expect(find.text(localTitle), findsOneWidget);
    await hit(t, find.textContaining('Szukaj we wszystkich'));
    final search = keyOf('pid-history-search');
    Finder inDialog(String s) =>
        find.descendant(of: find.byType(Dialog), matching: find.text(s));
    for (final q in ['CW-12 hala', '24790ed', '90D967']) {
      await t.enterText(search, q);
      await t.pumpAndSettle();
      expect(inDialog(localTitle), findsOneWidget);
      expect(inDialog('QA_PIPE_DN40.png'), findsNothing);
    }
    await hit(t, inDialog(localTitle));
    await hit(t, keyOf('pid-edit-title'));
    await hit(t, keyOf('pid-title-clear'));
    await hit(t, find.text('Anuluj'));
    expect(find.text(localTitle), findsOneWidget);
    await hit(t, keyOf('pid-edit-title'));
    await hit(t, keyOf('pid-title-clear'));
    await hit(t, keyOf('pid-title-save'));
    expect(find.text(photoLabel), findsOneWidget);
    await home(t);
    expect(find.text(photoLabel), findsOneWidget);
  });

  test(
      'private title is absent from the source and ZIP, rejects stale writes and disappears with the sheet',
      () async {
    final owner = await LocalRecordOwner.capture();
    final db = await PidStore.db(owner);
    Future<bool> rename(String? expected, String value) =>
        PidStore.setPersonalTitle(cameraId, owner,
            expected: expected, value: value);
    Future<String?> current() async =>
        (await PidStore.recent(owner)).first['personalTitle'] as String?;
    expect(await rename(null, '  $localTitle  '), isTrue);
    expect(await rename(null, 'stale'), isFalse);
    expect(await rename('stale', ''), isFalse);
    expect(await current(), localTitle);
    for (final invalid in ['A' * 65, 'A\nB', 'A\u202eB']) {
      await expectLater(rename(localTitle, invalid), throwsFormatException);
    }
    expect((await PidStore.get(cameraId, owner))!.name, cameraName);
    final copy = await PidSheetBackup.capture(cameraId, owner);
    expect(copy.name, cameraName);
    final backup = copy.encode();
    await db.delete('drawings', where: 'id=?', whereArgs: [cameraId]);
    expect(await db.query('personal_titles'), isEmpty);
    expect(await rename(null, 'removed'), isFalse);
    await (await PidSheetBackup.open(backup, owner)).restore();
    final row = (await PidStore.recent(owner))
        .singleWhere((item) => item['id'] == cameraId);
    expect(row['personalTitle'], isNull);
    expect(row['name'], cameraName);
  });
  testWidgets('a second account cannot save a name in an open dialog',
      (t) async {
    await home(t);
    await hit(t, find.text(photoLabel));
    await hit(t, keyOf('pid-edit-title'));
    await t.enterText(keyOf('pid-title-input'), localTitle);
    await t
        .runAsync(() => AccountService.instance.signIn('fixture', 'fixture'));
    await t.pumpAndSettle();
    expect(keyOf('pid-title-input'), findsNothing);
    expect(find.text(localTitle), findsNothing);
    expect(find.byType(PidPhotoReader), findsNothing);
    await t.runAsync(() async {
      final signed = await PidStore.db();
      expect(await PidStore.recent(), isEmpty);
      await signed.close();
    });
  });
}
