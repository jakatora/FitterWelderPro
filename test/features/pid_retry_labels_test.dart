import 'dart:async';
import 'package:cut_list_app/features/pid_model/pid_sheet_backup.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/features/pid_model/pid_work_log.dart';
import 'package:http/testing.dart';
import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'pid_sheet_arrows_test.dart' show cornerArrow, tap, k;
import '../support/test_database.dart';
import '../support/test_account.dart';

Future<void> saveEmpty(String id) async {
  final owner = await LocalRecordOwner.capture();
  final sheet = cornerArrow(pair: true);
  await PidStore.put(PidProject(id, id, sheet, [], 'image'), owner);
  await PidStore.savePhoto(id, null, sheet.preview, owner);
}

void main() {
  useTestDatabase();
  setUpAll(() async {
    final temp = await Directory.systemTemp.createTemp('resv-');
    databaseFactory = databaseFactoryFfiNoIsolate;
    await databaseFactory.setDatabasesPath(temp.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await PidStore.db();
    addTearDown(() async {
      await (await PidStore.db()).close();
      await temp.delete(recursive: true);
    });
  });

  test('all OCR rotations map the same edge text back to the original page',
      () {
    final sheet = cornerArrow();
    const rotations = [
      [28, 10, 104, 26],
      [574, 28, 590, 104],
      [696, 574, 772, 590],
      [10, 696, 26, 772]
    ];
    for (final (q, b) in rotations.indexed) {
      final note = labelsOnSavedSheet(sheet, {
        'turns': q,
        'notes': [
          {'text': ' 11.24.06 ', 'box': b, 'readingTurns': 3, 'numericReads': 1}
        ]
      }).single;
      expect(note.box, const Rect.fromLTRB(28, 10, 104, 26));
      expect(note.readingTurns, (q + 3) % 4);
      expect(note.text, '11.24.06');
      expect(note.usableValvePosition, isFalse);
    }
    final notes = labelsOnSavedSheet(sheet, {
      'turns': 0,
      'notes': [
        for (final box in [
          [-2, -4, 30, 19],
          [1, 1, 1, 2],
          [0, 0, 50, double.nan],
          [81, 2, 65, 21],
          [810, 99, 877, 133],
          [],
          [3, 4, 'a', 6]
        ])
          {'text': 'CW', 'box': box},
        {'text': '  ', 'box': rotations.first}
      ]
    });
    expect(notes.single.box, const Rect.fromLTRB(0, 0, 30, 19));
  });

  test(
      'rejects stale pixels, changed owner, replaced text and non-photo origins',
      () async {
    const id = 'races';
    final owner = await LocalRecordOwner.capture();
    final sheet = cornerArrow();
    final notes = [PidNote('CW', const Rect.fromLTRB(28, 10, 104, 26))];
    PidProject photo([String origin = 'image']) =>
        PidProject(id, id, sheet, [], origin);
    for (final origin in ['dexpi', 'reviewed', 'pdfText']) {
      expect(photo(origin).canReadLabels, isFalse);
    }
    expect(
        PidProject('a-dexpi-b', id, sheet, [], 'image').canReadLabels, isFalse);
    await PidStore.put(photo(), owner);
    final db = await PidStore.db();
    await db.update('drawings', {'detail': sheet.preview},
        where: 'id=?', whereArgs: [id]);
    expect(await PidStore.addPhotoLabels(photo(), notes, owner), isFalse);
    final detailed = (await PidStore.get(id))!;
    await db.update('drawings', {'image': cornerArrow(moved: true).preview},
        where: 'id=?', whereArgs: [id]);
    expect(await PidStore.addPhotoLabels(detailed, notes, owner), isFalse);
    await PidStore.put(photo('ocr'), owner);
    final before = AccountService.instance;
    final client = MockClient((_) => throw StateError('no network'));
    final other = AccountService.forTesting(client);
    try {
      AccountService.instance = other;
      await expectLater(PidStore.addPhotoLabels(photo('ocr'), notes, owner),
          throwsA(isA<AccountException>()));
    } finally {
      AccountService.instance = before;
      other.dispose();
      client.close();
    }
    expect((await PidStore.get(id))!.notes, isEmpty);
    expect(await PidStore.addPhotoLabels(photo('ocr'), notes, owner), isTrue);
    expect(
        await PidStore.addPhotoLabels(
            photo('ocr'), [PidNote('wrong', notes.first.box)], owner),
        isFalse);
    expect((await PidStore.get(id))!.notes.single.text, 'CW');
  });

  testWidgets('a late OCR result cannot cross a change of account', (t) async {
    const id = 'LOCAL-OWNER-TEST';
    await t.runAsync(seedSignedInAccount);
    addTearDown(seedGuestAccount);
    final store = (await t.runAsync(() => PidStore.db()))!;
    addTearDown(store.close);
    await t.runAsync(() => saveEmpty(id));
    final original = (await t.runAsync<PidProject?>(() => PidStore.get(id)))!;
    final ready = Completer<Map?>();
    var asked = false;
    PidModelPage.debugReadLabels = (pixels, drawing) {
      asked = true;
      return ready.future;
    };
    addTearDown(() => PidModelPage.debugReadLabels = null);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    await tap(t, find.text(id));
    final button = k('pid-read-labels');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pump();
    expect(asked, isTrue);
    await t.runAsync(() => AccountService.instance.signOut());
    ready.complete({
      'turns': 1,
      'notes': [
        {
          'text': 'PRIVATE DN 32',
          'box': [574, 28, 590, 104]
        }
      ]
    });
    await t.pumpAndSettle();
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
    expect(find.textContaining('PRIVATE'), findsNothing);
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(await t.runAsync<PidProject?>(() => PidStore.get(id)), isNull);
    await t.runAsync(seedSignedInAccount);
    final reopened = (await t.runAsync<PidProject?>(() => PidStore.get(id)))!;
    expect(reopened.notes, isEmpty);
    expect(reopened.origin, 'image');
    expect(reopened.drawing.preview, original.drawing.preview);
    expect(reopened.drawing.traces.map((p) => p.toJson()),
        original.drawing.traces.map((p) => p.toJson()));
  });

  testWidgets(
      'retry, find a corner label and reopen without losing checked data',
      (t) async {
    const id = 'CW-SHEET';
    await saveEmpty(id);
    final owner = await LocalRecordOwner.capture();
    await PidStore.turnViewLeft(id, owner);
    final original = (await PidStore.get(id))!;
    final part = original.drawing.traces.last;
    final work = PidWorkLog(id, owner);
    await work.write(
        PidWorkLog.partKey(part), 'B-20', PidWorkState.started, 'private',
        expected: null);
    final ready = Completer<Map?>();
    var calls = 0;
    PidModelPage.debugReadLabels = (pixels, drawing) async {
      expect(pixels, same(drawing.displayImage));
      calls++;
      if (calls == 1) return null;
      return ready.future;
    };
    addTearDown(() => PidModelPage.debugReadLabels = null);
    Future<void> open() async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: const MaterialApp(home: PidModelPage())));
      await t.pumpAndSettle();
      await tap(t, find.text(id));
    }

    await open();
    final button = k('pid-read-labels');
    await tap(t, button);
    expect(find.textContaining('Nie odczytano napisów'), findsOneWidget);
    expect((await PidStore.get(id))!.origin, 'image');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pump();
    expect(t.widget<TextButton>(button).onPressed, isNull);
    ready.complete({
      'turns': 1,
      'notes': [
        {
          'text': 'CW  DN 32',
          'box': [574, 28, 590, 104]
        }
      ]
    });
    await t.pumpAndSettle();
    expect(button, findsNothing);
    expect(find.textContaining('Napisy są już dostępne'), findsOneWidget);
    await tap(t, k('pid-photo-search'));
    await t.enterText(find.byType(TextField), 'CW DN 32');
    await t.pumpAndSettle();
    await tap(t, find.byType(ListTile).first);
    await open();
    expect(button, findsNothing);
    expect(calls, 2);
    final after = (await PidStore.get(id))!;
    expect(after.origin, 'ocr');
    expect(after.notes.single.box, const Rect.fromLTRB(28, 10, 104, 26));
    expect(after.viewTurns, original.viewTurns);
    expect(after.drawing.preview, original.drawing.preview);
    expect(after.drawing.traces.map((p) => p.toJson()),
        original.drawing.traces.map((p) => p.toJson()));
    expect(
        (await PidStore.photo(id, null, owner))!.$1, original.drawing.preview);
    expect((await work.read()).values.single.state, PidWorkState.started);
    final zip = (await PidSheetBackup.capture(id, owner)).encode();
    final db = await PidStore.db();
    for (final table in ['field_work', 'detail_photos', 'drawings']) {
      await db.delete(table,
          where: table == 'drawings' ? 'id=?' : 'drawing=?', whereArgs: [id]);
    }
    await PidSheetBackup.decode(zip, owner).restore();
    final restored = (await PidStore.get(id))!;
    expect(restored.notes.single.json(), after.notes.single.json());
    expect(restored.drawing.traces.last.toJson(), part.toJson());
    expect((await work.read()).values.single.state, PidWorkState.started);
    expect(
        (await PidStore.photo(id, null, owner))!.$1, original.drawing.preview);
  });
}
