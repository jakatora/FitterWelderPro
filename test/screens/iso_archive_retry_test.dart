import 'dart:async';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'dart:convert';
import 'package:cut_list_app/widgets/iso_reference_photo.dart';
import 'dart:io';
import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/services/heat_photo_storage.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/services/scan_consent.dart';
import 'package:cut_list_app/widgets/drawing_photo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_database.dart';
import '../support/test_account.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'drawing_photo_recovery_test.dart'
    show WorkshopPicker, app, sample, until;
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_photo_comparison_test.dart' show hit, keyOf;

class PausedPhotoFolder implements Directory {
  PausedPhotoFolder(this.folder);
  final Directory folder;
  final release = Completer<void>();
  bool started = false;
  @override
  String get path => folder.path;
  @override
  Future<bool> exists() => folder.exists();
  @override
  Future<Directory> create({bool recursive = false}) async {
    started = true;
    await release.future;
    return folder.create(recursive: recursive);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FailedStorage {
  FailedStorage(this.photoOnly);
  final bool photoOnly;
  late final Directory root;
  late final File original;
  int requests = 0;
  late final Directory photos = Directory('${root.path}/archive');
  final envelope = {
    'result': {
      'drawingStandard': 'ISO',
      'sizeNotation': 'DN',
      'titleBlock': {'lineNumber': 'QA-LINE-100', 'pipeClass': 'CL150'},
      'segments': [
        {
          'id': 's1',
          'dn': 100,
          'fromId': 'E1',
          'toId': 'E2',
          'rawDimension': '1200',
          'dimensionMm': 1200,
          'confidence': 'high'
        }
      ],
      'components': [
        for (final id in ['E1', 'E2'])
          {'id': id, 'type': 'elbow90', 'label': '90° LR', 'confidence': 'high'}
      ],
    },
    'tookMs': 5000,
  };

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({
      'fitter_device_id': '0123456789abcdef0123456789abcdef',
      'fitter_install_secret': 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789-_AbCdE',
    });
    ScanConsent.resetForTest();
    PremiumService.instance.resetForTest();
    await ScanConsent.accept();
    root = await Directory.systemTemp.createTemp('fwp-archive-retry-');
    original = await sample.copy('${root.path}/temp.png');
    debugHeatPhotosDirectoryOverride = photos;
    DrawingPhoto.debugPicker = WorkshopPicker()..path = original.path;
    final db = await AppDatabase.get();
    await db.delete('iso_scans');
    if (photoOnly) {
      await File(photos.path).writeAsString('blocked');
    } else {
      await db.execute(
          "CREATE TRIGGER blocked_archive BEFORE INSERT ON iso_scans BEGIN SELECT RAISE(ABORT,'test disk'); END");
    }
  }

  Future<void> allow() async {
    if (photoOnly && File(photos.path).existsSync()) {
      await File(photos.path).delete();
    }
    await (await AppDatabase.get())
        .execute('DROP TRIGGER IF EXISTS blocked_archive');
  }

  Future<void> dispose() async {
    await allow();
    DrawingPhoto.debugPicker = null;
    debugHeatPhotosDirectoryOverride = null;
    ScanConsent.resetForTest();
    PremiumService.instance.resetForTest();
    await root.delete(recursive: true);
  }

  http.Client mock() => MockClient((request) async {
        requests++;
        return http.Response.bytes(utf8.encode(jsonEncode(envelope)), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      });

  Future<void> read(WidgetTester t, {bool pl = true}) async {
    await settleStorage(t);
    await hit(t, find.text(pl ? 'Wybierz zdjęcie' : 'Choose photo'));
    await t.tap(keyOf('drawing-source-gallery'));
    await until(t, () => keyOf('iso-open-preview').evaluate().isNotEmpty);
    await t.tap(find.byTooltip(pl ? 'Analizuj AI' : 'Analyse with AI'));
    await until(t, () => requests == 1);
    await until(
        t, () => find.byType(CircularProgressIndicator).evaluate().isEmpty);
    await settleStorage(t);
    expect(keyOf('iso-save-retry'), findsOneWidget);
  }
}

void main() {
  useTestDatabase();
  for (final photoOnly in [true, false]) {
    testWidgets(
        'Retry only local storage, without a second analysis, photo only=$photoOnly',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 640);
      addTearDown(t.view.reset);
      final failure = FailedStorage(photoOnly);
      await t.runAsync(failure.start);
      addTearDown(failure.dispose);
      await http.runWithClient(() async {
        await t.pumpWidget(app());
        await failure.read(t);
        final dao = IsoScanDao();
        final first = await t.runAsync(dao.latest);
        expect(first == null, !photoOnly);
        expect(first?.imagePath, isNull);
        if (!photoOnly) expect(failure.photos.existsSync(), isFalse);
        expect(find.text('Ten odczyt jest dostępny offline.'), findsNothing);
        expect(
            t
                .widget<IconButton>(find.byWidgetPredicate(
                    (w) => w is IconButton && w.tooltip == 'Analizuj AI'))
                .onPressed,
            isNull);
        failure.original.writeAsBytesSync([12, 34, 56]);
        await t.runAsync(failure.allow);
        final retry = keyOf('iso-save-retry');
        await t.ensureVisible(retry);
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.tap(retry);
        await until(t, () => retry.evaluate().isEmpty);
        await settleStorage(t);
        final row = (await t.runAsync(() => dao.listRecent()))!.single;
        if (first != null) expect(row.projectRef, first.projectRef);
        expect(row.envelope, failure.envelope);
        expect(
            File(row.imagePath!).readAsBytesSync(), sample.readAsBytesSync());
        expect(failure.photos.listSync(), hasLength(1));
        expect(failure.requests, 1);
        expect(
            (await SharedPreferences.getInstance()).getInt('iso_scan_count_v1'),
            1);
        expect(keyOf('iso-open-preview').hitTestable(), findsOneWidget);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpWidget(app());
        await until(t, () => find.text('QA-LINE-100').evaluate().isNotEmpty);
        await hit(t, find.text('QA-LINE-100').first);
        await until(t, () => keyOf('iso-open-preview').evaluate().isNotEmpty);
        expect(find.text('1200'), findsOneWidget);
        expect(find.text('Ten odczyt jest dostępny offline.'), findsOneWidget);
        t.view.physicalSize = const Size(1100, 2400);
        await settleStorage(t);
        await t.tap(keyOf('scan-open-review'));
        await t.pump();
        await until(
            t,
            () =>
                find.text('Sprawdź skan').evaluate().isNotEmpty &&
                find.byType(CircularProgressIndicator).evaluate().isEmpty);
        await settleStorage(t);
        expect(find.text('Sprawdź skan'), findsOneWidget);
        expect(find.textContaining('CUT 896.0 mm'), findsOneWidget);
        expect(find.textContaining('CUT 1200'), findsNothing);
        expect(failure.requests, 1);
        await settleStorage(t);
      }, failure.mock);
    });
  }

  testWidgets('the reading survives interruption before the photo is linked',
      (t) async {
    final f = FailedStorage(false);
    await t.runAsync(f.start);
    addTearDown(f.dispose);
    await t.runAsync(() async {
      final db = await AppDatabase.get();
      await f.allow();
      await db.execute(
          "CREATE TRIGGER blocked_archive BEFORE UPDATE OF image_path ON iso_scans BEGIN SELECT RAISE(ABORT,'photo link interrupted'); END");
    });
    await http.runWithClient(() async {
      await t.pumpWidget(app());
      await f.read(t);
      final dao = IsoScanDao();
      final row = (await t.runAsync(dao.latest))!;
      expect(row.envelope, f.envelope);
      expect(row.imagePath, isNull);
      expect(f.photos.listSync(), isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await t.runAsync(f.allow);
      f.original.deleteSync();
      await t.pumpWidget(app());
      await until(t, () => find.text('QA-LINE-100').evaluate().isNotEmpty);
      await hit(t, find.text('QA-LINE-100').first);
      await settleStorage(t);
      expect(find.text('1200'), findsOneWidget);
      expect(keyOf('iso-open-preview'), findsNothing);
      expect(f.requests, 1);
      expect((await t.runAsync(dao.latest))!.projectRef, row.projectRef);
    }, f.mock);
  });

  testWidgets('the archive is readable while the camera copy is blocked',
      (t) async {
    final f = FailedStorage(false);
    await t.runAsync(f.start);
    addTearDown(f.dispose);
    await t.runAsync(f.allow);
    final paused = PausedPhotoFolder(f.photos);
    debugHeatPhotosDirectoryOverride = paused;
    await http.runWithClient(() async {
      await t.pumpWidget(app());
      await settleStorage(t);
      await hit(t, find.text('Wybierz zdjęcie'));
      await t.tap(keyOf('drawing-source-gallery'));
      await until(t, () => keyOf('iso-open-preview').evaluate().isNotEmpty);
      await t.tap(find.byTooltip('Analizuj AI'));
      await until(t, () => paused.started);
      final dao = IsoScanDao();
      try {
        expect((await t.runAsync(dao.latest))?.envelope, f.envelope);
        expect(f.photos.existsSync(), isFalse);
        await t.pump(const Duration(seconds: 65));
        expect(find.textContaining('Odczyt zapisany'), findsOneWidget);
        await t.pumpWidget(const SizedBox.shrink());
      } finally {
        debugHeatPhotosDirectoryOverride = f.photos;
        paused.release.complete();
      }
      await until(t, () => f.photos.existsSync());
      await settleStorage(t);
      await until(t, () => f.photos.listSync().isEmpty);
      expect(f.photos.listSync(), isEmpty);
      // A file can disappear one pump before its cleanup transaction
      // releases SQLite. Let the reopened widget wait on the same queue.
      await t.pumpWidget(app());
      await until(t, () => find.text('QA-LINE-100').evaluate().isNotEmpty);
      await hit(t, find.text('QA-LINE-100').first);
      await settleStorage(t);
      expect(keyOf('iso-restore-photo'), findsOneWidget);
      expect((await t.runAsync(dao.latest))!.imagePath, isNull);
      expect(f.requests, 1);
    }, f.mock);
  });

  test('only abandoned ISO copies can be cleared, even across accounts',
      () async {
    final f = FailedStorage(false);
    await f.start();
    addTearDown(f.dispose);
    await f.allow();
    final photo = await IsoReferencePhoto.read(f.original.path);
    final old = DateTime.now().subtract(const Duration(days: 2));
    final orphan = File(await photo.saveCopy())..setLastModifiedSync(old);
    final current = File(await photo.saveCopy());
    final other = File(await photo.saveCopy())..setLastModifiedSync(old);
    final unrelated = f.original.copySync('${f.photos.path}/iso-scan-other.jpg')
      ..setLastModifiedSync(old);
    await seedSignedInAccount();
    addTearDown(seedGuestAccount);
    await IsoScanDao().insert(IsoScanRecord(
        id: 'someone-else',
        createdAt: 100,
        envelopeJson: jsonEncode(f.envelope),
        imagePath: other.path));
    await seedGuestAccount();
    await IsoReferencePhoto.cleanInterruptedCopies();
    expect(orphan.existsSync(), isFalse);
    for (final file in [f.original, other, current, unrelated]) {
      expect(file.readAsBytesSync(), sample.readAsBytesSync());
    }
  });

  testWidgets(
      'enter wall thickness after scrolling past the camera and missing fields',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    final f = FailedStorage(false);
    await t.runAsync(f.start);
    addTearDown(f.dispose);
    final row = IsoScanRecord(
        id: 'wall',
        createdAt: 100,
        envelopeJson: jsonEncode(f.envelope),
        imagePath: f.original.path);
    await t.runAsync(() async {
      await f.allow();
      await IsoScanDao().insert(row);
    });
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: ScanReviewScreen(
                scan: AiScanResult.fromEnvelope(row.envelope!),
                scanRef: row.projectRef,
                suggestedName: 'QA-LINE-100',
                imagePath: row.imagePath))));
    await until(
        t,
        () =>
            find.byType(ListView).evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty);
    await settleStorage(t);
    final cut = find.textContaining('CUT 896.0 mm');
    for (var i = 0; i < 18 && cut.evaluate().isEmpty; i++) {
      await t.drag(find.byType(ListView).first, const Offset(0, -195));
      await settleStorage(t);
    }
    await Scrollable.ensureVisible(t.element(cut.first), alignment: .45);
    await settleStorage(t);
    expect(find.text('NIE CIĄĆ'), findsOneWidget);
    await t.drag(find.byType(ListView).first, const Offset(0, 320));
    await settleStorage(t);
    final wall = find.widgetWithText(TextField, 'Ścianka (mm)');
    await t.ensureVisible(wall);
    await t.enterText(wall, '3,6');
    await settleStorage(t);
    expect(t.takeException(), isNull);
    expect(wall.hitTestable(), findsOneWidget);
    await hit(t, find.text('SS — nierdzewna'));
    await settleStorage(t);
    expect(find.text('Gotowe do zapisu'), findsOneWidget);
  });

  testWidgets('Retry refuses a replaced archive entry with the same id',
      (t) async {
    final failure = FailedStorage(true);
    await t.runAsync(failure.start);
    addTearDown(failure.dispose);
    await http.runWithClient(() async {
      await t.pumpWidget(app());
      await failure.read(t);
      final dao = IsoScanDao();
      final old = (await t.runAsync(dao.latest))!;
      await t.runAsync(() async {
        await failure.allow();
        await dao.deleteById(old.id);
        await dao.insert(IsoScanRecord(
            id: old.id,
            createdAt: old.createdAt,
            envelopeJson: jsonEncode({...failure.envelope, 'tookMs': 10})));
      });
      await t.tap(keyOf('iso-save-retry'));
      await until(
          t,
          () =>
              find.textContaining('Odczyt zmienił się').evaluate().isNotEmpty);
      await until(
          t,
          () =>
              failure.photos.existsSync() &&
              failure.photos.listSync().isEmpty &&
              t.widget<FilledButton>(keyOf('iso-save-retry')).onPressed !=
                  null);
      await settleStorage(t);
      final row = (await t.runAsync(() => dao.listRecent()))!.single;
      expect(row.projectRef, isNot(old.projectRef));
      expect(row.imagePath, isNull);
      expect(failure.requests, 1);
      await settleStorage(t);
    }, failure.mock);
  });

  testWidgets('Sign out during a local retry does not transfer a snapshot',
      (t) async {
    final failure = FailedStorage(true);
    await t.runAsync(failure.start);
    addTearDown(failure.dispose);
    await t.runAsync(seedSignedInAccount);
    addTearDown(seedGuestAccount);
    await http.runWithClient(() async {
      await t.pumpWidget(app());
      await failure.read(t);
      await t.runAsync(failure.allow);
      await t.tap(keyOf('iso-save-retry'));
      await t.runAsync(() => AccountService.instance.signOut());
      await settleStorage(t);
      await until(
          t,
          () =>
              !failure.photos.existsSync() ||
              failure.photos.listSync().isEmpty);
      expect(keyOf('iso-save-retry'), findsNothing);
      expect(keyOf('iso-open-preview'), findsNothing);
      expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
      await settleStorage(t);
      expect(await t.runAsync(() => IsoScanDao().listRecent()), isEmpty);
      expect(failure.requests, 1);
    }, failure.mock);
  });

  for (final replace in [true, false]) {
    testWidgets(
        'Archive name cannot overwrite a more recent change, new sheet=$replace',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);
      final failure = FailedStorage(true);
      await t.runAsync(failure.start);
      addTearDown(failure.dispose);
      final dao = IsoScanDao();
      final record = IsoScanRecord(
          id: 'reuse-A',
          name: 'Old',
          createdAt: 27,
          envelopeJson: jsonEncode(failure.envelope));
      await t.runAsync(() => dao.insert(record));
      await t.pumpWidget(app());
      await until(t, () => find.text('Old').evaluate().isNotEmpty);
      await hit(t, find.text('Old'));
      await settleStorage(t);
      final name = find.byType(TextField).first;
      final save = find.text('Zapisz nazwę w archiwum');
      Future<void> rename(String text) async {
        await t.enterText(name, text);
        await t.pump();
        await t.ensureVisible(save);
        await t.pumpAndSettle();
        await t.tap(save);
        await settleStorage(t);
      }

      await rename('First name');
      await rename('Saved');
      expect((await t.runAsync(dao.latest))!.name, 'Saved');
      await t.runAsync(() async {
        if (replace) {
          await dao.deleteById(record.id);
          await dao.insert(IsoScanRecord(
              id: record.id,
              createdAt: record.createdAt,
              name: 'Saved',
              envelopeJson: jsonEncode({...failure.envelope, 'tookMs': 11})));
        } else {
          await dao.rename(record.id, 'Later edit');
        }
      });
      await rename('Stale');
      expect((await t.runAsync(dao.latest))!.name,
          replace ? 'Saved' : 'Later edit');
      expect(t.widget<TextField>(name).controller!.text, 'Stale');
      expect(save, findsOneWidget);
    });
  }

  testWidgets(
      'A partial retry can be finished locally even after losing the source and revoking scan consent',
      (t) async {
    final failure = FailedStorage(false);
    await t.runAsync(failure.start);
    addTearDown(failure.dispose);
    await http.runWithClient(() async {
      await t.pumpWidget(app());
      await failure.read(t);
      final dao = IsoScanDao();
      failure.original.deleteSync();
      await t.runAsync(() async {
        await failure.allow();
        if (await failure.photos.exists()) await failure.photos.delete();
        await File(failure.photos.path).writeAsString('blocked');
        expect(await ScanConsent.clear(), isTrue);
      });
      final button = keyOf('iso-save-retry');
      await t.tap(button);
      await until(
          t,
          () =>
              find.text('Zapisano odczyt bez zdjęcia').evaluate().isNotEmpty &&
              t.widget<FilledButton>(button).onPressed != null);
      await settleStorage(t);
      final partial = (await t.runAsync(() => dao.listRecent()))!.single;
      expect(partial.imagePath, isNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.textContaining('W archiwum pozostanie odczyt bez zdjęcia'),
          findsOneWidget);
      await t.tap(find.text('Wróć'));
      await t.pumpAndSettle();
      await t.runAsync(() => File(failure.photos.path).delete());
      await t.tap(button);
      await until(t, () => button.evaluate().isEmpty);
      await settleStorage(t);
      final restored = (await t.runAsync(() => dao.listRecent()))!.single;
      expect(restored.projectRef, partial.projectRef);
      expect(File(restored.imagePath!).readAsBytesSync(),
          sample.readAsBytesSync());
      expect(failure.requests, 1);
      expect(
          (await SharedPreferences.getInstance()).getInt('iso_scan_count_v1'),
          1);
    }, failure.mock);
  });
}
