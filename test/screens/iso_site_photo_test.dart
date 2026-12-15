import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/database/iso_drawing_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_notebook_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/heat_photo_storage.dart';
import 'package:cut_list_app/services/heat_photo_capture.dart';
import 'package:cut_list_app/services/android_photo_recovery.dart';
import '../support/test_account.dart';

class _LocalPicker implements HeatPhotoPicker {
  String? value;
  Completer<String?>? waiting;
  bool denied = false;
  int lost = 0;
  @override
  Future<String?> pick(HeatPhotoSource source) async {
    if (denied) throw PlatformException(code: 'camera_access_denied');
    if (waiting != null) return waiting!.future;
    return value;
  }

  @override
  Future<String?> retrieveLost() async {
    lost++;
    return value;
  }
}

Finder keyOf(String tag) => find.byKey(ValueKey(tag));
Future<void> settle(WidgetTester t) async {
  for (var n = 0; n < 12; n++) {
    await t
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 18)));
    await t.pump(const Duration(milliseconds: 50));
  }
  await t.pumpAndSettle();
}

Future<void> press(WidgetTester t, String tag) async {
  final f = keyOf(tag);
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await settle(t);
}

Future<void> menu(WidgetTester t, {bool pl = true}) async {
  final sketches = pl ? 'Szkice' : 'Sketches';
  if (find.byTooltip(sketches).evaluate().isEmpty) {
    await t.tap(find.byTooltip(pl ? 'Więcej' : 'More'));
    await t.pumpAndSettle();
    await t.tap(find.text(sketches));
  } else {
    await t.tap(find.byTooltip(sketches));
  }
  await t.pumpAndSettle();
  await press(t, 'iso-site-photo');
}

void main() {
  late Directory folder;
  late _LocalPicker picker;
  final original = File('assets/workshop/kolnierz.jpg').absolute;
  final oldPicker = HeatPhotoPicker.instance;
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    await AppDatabase.configureForTesting(inMemoryDatabasePath);
  });
  tearDownAll(AppDatabase.clearTestingConfiguration);
  setUp(() async {
    SharedPreferences.setMockInitialValues({'iso_notebook_hint_hidden': true});
    await seedGuestAccount();
    folder = await Directory.systemTemp.createTemp('site_photo_');
    debugHeatPhotosDirectoryOverride = folder;
    picker = _LocalPicker()..value = original.path;
    HeatPhotoPicker.instance = picker;
    await (await AppDatabase.get()).delete('iso_drawings');
  });
  tearDown(() async {
    HeatPhotoPicker.instance = oldPicker;
    debugHeatPhotosDirectoryOverride = null;
    await folder.delete(recursive: true);
  });

  Future<void> start(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(920, 1100);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: IsoNotebookScreen())));
    await settle(t);
    await menu(t);
  }

  testWidgets(
      'photo on a blank sheet survives reopening and cancel. Removing keeps the gallery original',
      (t) async {
    await start(t);
    await press(t, 'site-gallery');
    expect((await IsoDrawingDao().latest())!.sitePhotoPath, isNull);
    await press(t, 'site-save');
    final saved = (await IsoDrawingDao().latest())!;
    expect(saved.json, isNot(contains('jpg')));
    final file = File(saved.sitePhotoPath!);
    expect(file.readAsBytesSync(), original.readAsBytesSync());
    expect(file.parent.path, folder.path);
    await t.pumpWidget(const SizedBox.shrink());
    await settle(t);
    await start(t);
    expect(keyOf('site-remove'), findsOneWidget);
    picker.value = null;
    await press(t, 'site-camera');
    picker.denied = true;
    await press(t, 'site-camera');
    expect(find.textContaining('Brak dostępu'), findsOneWidget);
    picker.denied = false;
    picker.value =
        (File('${folder.path}/bad.jpg')..writeAsStringSync('invalid')).path;
    await press(t, 'site-gallery');
    expect(find.textContaining('25 MB'), findsOneWidget);
    expect(keyOf('site-save'), findsNothing);
    final temporary = File('${folder.path}/temporary.jpg');
    original.copySync(temporary.path);
    picker.value = temporary.path;
    await press(t, 'site-gallery');
    temporary.writeAsStringSync('changed during preview');
    await press(t, 'site-save');
    expect(find.textContaining('Nie zapisano zmiany'), findsOneWidget);
    expect((await IsoDrawingDao().latest())!.sitePhotoPath, file.path);
    await press(t, 'site-cancel');
    picker.value = original.path;
    await press(t, 'site-gallery');
    await press(t, 'site-cancel');
    await press(t, 'site-remove');
    await t.tap(find.text('Anuluj'));
    await settle(t);
    expect((await IsoDrawingDao().latest())!.sitePhotoPath, file.path);
    await press(t, 'site-remove');
    await press(t, 'site-delete-confirm');
    expect((await IsoDrawingDao().latest())!.sitePhotoPath, isNull);
    expect(file.existsSync(), isFalse);
    expect(original.existsSync(), isTrue);
  });

  testWidgets('camera result arriving after sign-out cannot cross accounts',
      (t) async {
    await t.runAsync(seedSignedInAccount);
    await start(t);
    picker.waiting = Completer<String?>();
    await t.tap(keyOf('site-camera'));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await t.runAsync(AccountService.instance.signOut);
    await settle(t);
    picker.waiting!.complete(original.path);
    await settle(t);
    expect(keyOf('site-save'), findsNothing);
    expect(keyOf('site-camera'), findsNothing);
    expect(folder.listSync(), isEmpty);
    expect(await IsoDrawingDao().latest(), isNull);
  });

  testWidgets(
      'Android recovery is scoped by owner, destination type and sketch, then awaits approval',
      (t) async {
    const doc = IsoDrawingRecord(
        id: 'target',
        name: 'A',
        json: '{"format":1,"items":[]}',
        createdAt: 9,
        updatedAt: 10);
    await IsoDrawingDao().upsert(doc);
    final owner = await LocalRecordOwner.capture();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'pending_heat_photo_project_v1', [owner.key, 'iso', 'target:9']);
    expect(
        await AndroidPhotoRecovery.recoverHeatPhoto(
            owner, 'target:9', picker.retrieveLost),
        isNull);
    expect(
        await AndroidPhotoRecovery.recoverIsoPhoto(
            owner, 'other:9', picker.retrieveLost),
        isNull);
    expect(picker.lost, 0);
    await start(t);
    expect(picker.lost, 1);
    expect(keyOf('site-save'), findsOneWidget);
    expect((await IsoDrawingDao().latest())!.sitePhotoPath, isNull);
    await press(t, 'site-save');
    expect((await IsoDrawingDao().latest())!.sitePhotoPath, isNotNull);
  });
}
