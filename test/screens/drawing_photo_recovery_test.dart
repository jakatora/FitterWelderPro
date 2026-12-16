import 'dart:io';
import 'dart:async';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cut_list_app/widgets/drawing_photo.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:image_picker/image_picker.dart';
import 'package:crypto/crypto.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:cut_list_app/database/iso_scan_dao.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/iso_scanner_screen.dart';
import 'package:cut_list_app/screens/root_gate.dart';
import 'package:cut_list_app/services/android_photo_recovery.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../support/test_database.dart';
import 'package:file_picker/file_picker.dart';
import 'iso_reference_photo_test.dart' show ReferencePicker;
import 'scan_archive_numbers_test.dart' show settleStorage;
import 'scan_photo_comparison_test.dart' show hit, keyOf;

Widget app({bool pid = false}) => AppLanguageScope(
    controller: AppLanguageController(AppLanguage.pl),
    child: MaterialApp(
        home: pid ? const PidModelPage() : const IsoScannerScreen()));

const marker = 'pending_heat_photo_project_v1';
final sample = File('test/fixtures/pid_monochrome.png').absolute;

class WorkshopPicker extends ImagePicker {
  int recovered = 0;
  bool multiple = false;
  List<String>? destination;
  ImageSource? source;
  bool? metadata;
  String? path = sample.path;
  Completer<void>? release;
  @override
  Future<XFile?> pickImage(
      {required ImageSource source,
      double? maxWidth,
      double? maxHeight,
      int? imageQuality,
      CameraDevice preferredCameraDevice = CameraDevice.rear,
      bool requestFullMetadata = true}) async {
    this.source = source;
    metadata = requestFullMetadata;
    destination = (await SharedPreferences.getInstance()).getStringList(marker);
    await release?.future;
    return path == null ? null : XFile(path!);
  }

  @override
  Future<LostDataResponse> retrieveLostData() async {
    recovered++;
    await release?.future;
    if (multiple) return LostDataResponse(files: [XFile(path!), XFile(path!)]);
    return path == null
        ? LostDataResponse.empty()
        : LostDataResponse(file: XFile(path!));
  }
}

Future<void> until(WidgetTester t, bool Function() found,
    {int retries = 150}) async {
  for (int n = 0; n < retries && !found(); n++) {
    await t.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 75));
  }
  expect(found(), isTrue);
  for (int i = 0; i < 5; i++) {
    await t.pump(const Duration(milliseconds: 75));
  }
}

bool canAccept() {
  final button = keyOf('drawing-accept').evaluate().firstOrNull?.widget;
  return button is FilledButton && button.onPressed != null;
}

void imageSlot(DrawingTarget target, {String owner = 'guest'}) =>
    SharedPreferences.setMockInitialValues({
      marker: [owner, 'drawing', target.name]
    });

void main() {
  useTestDatabase();
  late Directory temp;
  late String oldPath;
  late WorkshopPicker picker;
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('fwp-recovery-');
    oldPath = await databaseFactory.getDatabasesPath();
    await databaseFactory.setDatabasesPath(temp.path);
    await PidStore.db();
  });
  tearDownAll(() async {
    await (await PidStore.db()).close();
    await databaseFactory.setDatabasesPath(oldPath);
    await temp.delete(recursive: true);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    picker = WorkshopPicker();
    DrawingPhoto.debugPicker = picker;
  });
  tearDown(() => DrawingPhoto.debugPicker = null);

  Widget board() => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: RootGate()));

  for (final target in DrawingTarget.values) {
    testWidgets(
        'restart under Android picker resumes only ${target.name} after focus',
        (t) async {
      imageSlot(target);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(() =>
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await t.pumpWidget(board());
      await settleStorage(t);
      expect(picker.recovered, 0);
      expect(
          (await SharedPreferences.getInstance()).containsKey(marker), isTrue);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await until(t, canAccept, retries: 48);
      expect(
          find.byType(
              target == DrawingTarget.pid ? PidModelPage : IsoScannerScreen),
          findsOneWidget);
      await hit(t, keyOf('drawing-discard'));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settleStorage(t);
      expect(picker.recovered, 1);
      expect(
          (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
      expect(keyOf('drawing-recovery'), findsNothing);
    });
  }

  testWidgets('startup ignores a drawing for a different account', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    imageSlot(DrawingTarget.pid, owner: 'account:another');
    await t.pumpWidget(board());
    await settleStorage(t);
    expect(find.byType(PidModelPage), findsNothing);
    expect(picker.recovered, 0);
    expect((await SharedPreferences.getInstance()).containsKey(marker), isTrue);
  });

  testWidgets('delayed picker cannot take over a manually selected tab',
      (t) async {
    imageSlot(DrawingTarget.isoScan);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(() =>
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await t.pumpWidget(board());
    await settleStorage(t);
    await t.tap(find.text('Narzędzia'));
    await settleStorage(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settleStorage(t);
    expect(find.byType(IsoScannerScreen), findsNothing);
    expect(picker.recovered, 0);
    expect((await SharedPreferences.getInstance()).containsKey(marker), isTrue);
  });

  testWidgets('restored offline identity can resume its own photo', (t) async {
    final old = AccountService.instance;
    addTearDown(() => AccountService.instance = old);
    FlutterSecureStorage.setMockInitialValues({
      'railway_account_session_v1': 'local-test',
      'railway_account_local_owner_v1': '{"token":"local-test","id":"fitter"}',
    });
    AccountService.instance = AccountService.forTesting(
        MockClient((_) async => http.Response('{}', 503)));
    imageSlot(DrawingTarget.isoScan, owner: 'account:fitter');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(board());
    await until(t, canAccept);
    expect(picker.recovered, 1);
    expect(find.byType(IsoScannerScreen), findsOneWidget);
    await hit(t, keyOf('drawing-discard'));
    await t.pumpWidget(const SizedBox.shrink());
    await settleStorage(t);
  });

  testWidgets('a fitter can take a new ISO photo or select a local file',
      (t) async {
    await t.pumpWidget(app());
    await settleStorage(t);
    await hit(t, find.text('Wybierz zdjęcie'));
    expect(find.text('Zrób zdjęcie'), findsOneWidget);
    expect(find.text('Galeria'), findsOneWidget);
    expect(find.text('Pliki'), findsOneWidget);
  });

  test('the camera records only the scoped destination, even when cancelled',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    picker.path = null;
    for (final target in DrawingTarget.values) {
      final session = LocalRecordSession.capture();
      final owner = await session.captureOwner();
      expect(await DrawingPhoto.pick(session, target, DrawingSource.camera),
          isNull);
      expect(picker.destination, [owner.key, 'drawing', target.name]);
      expect(picker.metadata, isFalse);
      expect(
          (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
    }
  });

  test('other owners, heat registers and site photos cannot take a drawing',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    imageSlot(DrawingTarget.pid);
    final owner = await LocalRecordOwner.capture();
    Future<String?> receive() async =>
        (await picker.retrieveLostData()).file?.path;
    expect(await AndroidPhotoRecovery.recoverIsoPhoto(owner, 'pid', receive),
        isNull);
    expect(
        await AndroidPhotoRecovery.recoverHeatPhoto(owner, 'drawing', receive),
        isNull);
    expect(
        await AndroidPhotoRecovery.recoverDrawing(
            owner, DrawingTarget.isoScan, receive),
        isNull);
    expect(picker.recovered, 0);
    expect(
        await AndroidPhotoRecovery.recoverDrawing(
            owner, DrawingTarget.pid, receive),
        sample.path);
    expect(
        await AndroidPhotoRecovery.recoverDrawing(
            owner, DrawingTarget.pid, receive),
        isNull);
    imageSlot(DrawingTarget.pid, owner: 'account:other');
    expect(
        await AndroidPhotoRecovery.recoverDrawing(
            owner, DrawingTarget.pid, receive),
        isNull);
    expect(picker.recovered, 1);
  });

  for (final source in [DrawingSource.camera, DrawingSource.gallery]) {
    testWidgets('ISO opens ${source.name} locally without starting analysis',
        (t) async {
      await t.pumpWidget(app());
      await settleStorage(t);
      await hit(t, find.text('Wybierz zdjęcie'));
      await t.tap(keyOf('drawing-source-${source.name}'));
      await until(t, () => find.text('Zmień zdjęcie').evaluate().isNotEmpty);
      expect(
          picker.source,
          source == DrawingSource.camera
              ? ImageSource.camera
              : ImageSource.gallery);
      expect(picker.destination, ['guest', 'drawing', 'isoScan']);
      await t.runAsync(
          () async => expect(await IsoScanDao().listRecent(), isEmpty));
      expect(find.byType(AlertDialog), findsNothing);
      await settleStorage(t);
    });
  }

  testWidgets(
      'ISO full preview zooms at the tap, rotates locally and closes on account change',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 600);
    addTearDown(t.view.reset);
    final old = AccountService.instance;
    final client = MockClient((_) async =>
        http.Response('{"account":{"id":"b"},"token":"fixture"}', 200));
    final account = AccountService.forTesting(client);
    AccountService.instance = account;
    addTearDown(() {
      AccountService.instance = old;
      account.dispose();
      client.close();
    });
    await t.runAsync(account.load);
    final path = sample.copySync('${temp.path}/review.png');
    picker.path = path.path;
    await t.pumpWidget(app());
    await settleStorage(t);
    await hit(t, find.text('Wybierz zdjęcie'));
    await t.tap(keyOf('drawing-source-gallery'));
    await until(t, () => find.text('Zmień zdjęcie').evaluate().isNotEmpty);
    final preview = t.widget<Image>(find.byType(Image).first).image;
    path.deleteSync();
    expect(keyOf('iso-open-preview').hitTestable(), findsOneWidget);
    await hit(t, keyOf('iso-open-preview'));
    final view = keyOf('iso-source-viewport');
    expect(t.widget<Image>(find.byType(Image).first).image, same(preview));
    expect(t.getSize(view).height, greaterThan(420));
    final matrix = t.widget<InteractiveViewer>(view).transformationController!;
    final rect = t.getRect(view);
    final detail = rect.center + const Offset(45, 28);
    await t.tapAt(detail);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(detail);
    await t.pumpAndSettle();
    expect(matrix.value.getMaxScaleOnAxis(), greaterThanOrEqualTo(3));
    expect(
        (matrix.toScene(rect.center - rect.topLeft) - (detail - rect.topLeft))
            .distance,
        lessThan(0.1));
    await hit(t, keyOf('iso-preview-turn'));
    expect(matrix.value.isIdentity(), isTrue);
    expect(t.widget<RotatedBox>(keyOf('iso-preview-rotation')).quarterTurns, 3);
    await hit(t, keyOf('iso-plus'));
    expect(matrix.value.getMaxScaleOnAxis(), 2);
    await hit(t, keyOf('iso-fit'));
    expect(matrix.value.isIdentity(), isTrue);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(t.widget<Image>(find.byType(Image).first).image, same(preview));
    expect(find.byType(AlertDialog), findsNothing);
    expect((await t.runAsync(() => IsoScanDao().listRecent()))!, isEmpty);
    await hit(t, keyOf('iso-open-preview'));
    await t.runAsync(() => account.signIn('fixture', 'fixture'));
    await settleStorage(t);
    expect(view, findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });

  testWidgets(
      'ISO gallery preview keeps original bytes after the source changes',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 600);
    addTearDown(t.view.reset);
    final path = sample.copySync('${temp.path}/temporary.png');
    picker.path = path.path;
    await t.pumpWidget(app());
    await settleStorage(t);
    await hit(t, find.text('Wybierz zdjęcie'));
    await t.tap(keyOf('drawing-source-gallery'));
    await until(t, () => find.text('Zmień zdjęcie').evaluate().isNotEmpty);
    path.writeAsBytesSync(List.filled(2048, 42));
    final preview = t
        .widgetList<Image>(find.byType(Image))
        .singleWhere((i) => i.semanticLabel == 'Zdjęcie izometryku')
        .image as ResizeImage;
    expect(t.getTopLeft(find.byType(Image).first).dy, greaterThanOrEqualTo(0));
    expect(preview.imageProvider, isA<MemoryImage>());
    expect(
        (preview.imageProvider as MemoryImage).bytes, sample.readAsBytesSync());
    await settleStorage(t);
    await hit(t, find.text('Zmień zdjęcie'));
    await t.tap(keyOf('drawing-source-gallery'));
    await until(
        t,
        () => find
            .textContaining('Nie można odczytać zdjęcia')
            .evaluate()
            .isNotEmpty);
    expect(find.text('Zastąpić bieżący odczyt?'), findsNothing);
    path.writeAsBytesSync(
        File('assets/workshop/kolnierz.jpg').readAsBytesSync());
    await hit(t, find.text('Zmień zdjęcie'));
    await t.tap(keyOf('drawing-source-gallery'));
    await until(
        t, () => find.text('Zastąpić bieżący odczyt?').evaluate().isNotEmpty);
    await hit(t, find.text('Wróć'));
    final unchanged = t
        .widgetList<Image>(find.byType(Image))
        .singleWhere((i) => i.semanticLabel == 'Zdjęcie izometryku')
        .image;
    expect(unchanged, preview);
    await t
        .runAsync(() async => expect(await IsoScanDao().listRecent(), isEmpty));
    await settleStorage(t);
  });

  testWidgets('ISO requires a local preview decision and no automatic analysis',
      (t) async {
    imageSlot(DrawingTarget.isoScan);
    await t.pumpWidget(app());
    await until(t, canAccept);
    expect(find.text('Odzyskano zdjęcie ISO'), findsOneWidget);
    expect(find.text('Zmień zdjęcie'), findsNothing);
    await t.tap(keyOf('drawing-accept'));
    await until(t, () => find.text('Zmień zdjęcie').evaluate().isNotEmpty);
    await settleStorage(t);
    await t
        .runAsync(() async => expect(await IsoScanDao().listRecent(), isEmpty));
    expect(picker.recovered, 1);
  });

  testWidgets(
      'PID preview can be dismissed without an import or a second prompt',
      (t) async {
    imageSlot(DrawingTarget.pid);
    await t.pumpWidget(app(pid: true));
    await until(t, canAccept);
    expect(find.text('Odzyskano zdjęcie P&ID'), findsOneWidget);
    await hit(t, keyOf('drawing-discard'));
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(app(pid: true));
    await settleStorage(t);
    expect(keyOf('drawing-recovery'), findsNothing);
    expect(picker.recovered, 1);
    await t.runAsync(() async => expect(await PidStore.recent(), isEmpty));
  });

  testWidgets(
      'PID imports the accepted photo once and can reopen it from history',
      (t) async {
    imageSlot(DrawingTarget.pid);
    await t.pumpWidget(app(pid: true));
    await until(t, canAccept);
    await t.tap(keyOf('drawing-accept'));
    // A real local image import includes native OCR on Windows.
    await until(t, () => find.byType(PidPhotoReader).evaluate().isNotEmpty,
        retries: 950);
    await settleStorage(t);
    await t.runAsync(() async {
      final rows = await PidStore.recent();
      expect(rows.single['id'],
          sha256.convert(sample.readAsBytesSync()).toString());
    });
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(app(pid: true));
    await until(t, () => find.text('pid_monochrome.png').evaluate().isNotEmpty);
    expect(picker.recovered, 1);
    final saved = find.text('pid_monochrome.png').first;
    await t.ensureVisible(saved);
    await t.tap(saved);
    await until(t, () => find.byType(PidPhotoReader).evaluate().isNotEmpty);
    await settleStorage(t);
  });

  testWidgets(
      'PID gallery opens the same sheet with saved rotation, cancellation keeps it',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    final id = sha256.convert(sample.readAsBytesSync()).toString();
    await t.pumpWidget(app(pid: true));
    await settleStorage(t);
    await t.tap(keyOf('pid-gallery'));
    await t.pump();
    await until(t, () => find.byType(PidPhotoReader).evaluate().isNotEmpty,
        retries: 950);
    expect(picker.source, ImageSource.gallery);
    expect(picker.metadata, isFalse);
    expect(picker.destination, ['guest', 'drawing', 'pid']);
    expect(
        (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
    await until(t,
        () => t.widget<IconButton>(keyOf('pid-turn-photo')).onPressed != null);
    await t.tap(keyOf('pid-turn-photo'));
    await t.pump();
    await until(t,
        () => t.widget<PidPhotoReader>(find.byType(PidPhotoReader)).turns == 3);
    await settleStorage(t);
    picker.path = null;
    await t.tap(keyOf('pid-gallery'));
    await t.pump();
    await settleStorage(t);
    expect(t.widget<PidPhotoReader>(find.byType(PidPhotoReader)).turns, 3);
    picker.path = sample.path;
    await t.tap(keyOf('pid-gallery'));
    await t.pump();
    await until(
        t, () => t.widget<IconButton>(keyOf('pid-gallery')).onPressed != null,
        retries: 950);
    expect(t.widget<PidPhotoReader>(find.byType(PidPhotoReader)).turns, 3);
    await settleStorage(t);
    await t.runAsync(() async {
      expect((await PidStore.recent()).single['id'], id);
      expect((await PidStore.get(id))!.viewTurns, 3);
    });
    await settleStorage(t);
  });

  testWidgets('changed bytes cannot replace the accepted preview', (t) async {
    final file = sample.copySync('${temp.path}/drawing.png');
    picker.path = file.path;
    imageSlot(DrawingTarget.isoScan);
    await t.pumpWidget(app());
    await until(t, canAccept);
    final data = file.readAsBytesSync();
    data[100] ^= 1;
    file.writeAsBytesSync(data);
    await t.tap(keyOf('drawing-accept'));
    await until(
        t,
        () => find
            .textContaining('Nie udało się odzyskać')
            .evaluate()
            .isNotEmpty);
    expect(find.text('Zmień zdjęcie'), findsNothing);
    await settleStorage(t);
  });

  testWidgets('a damaged image never enables opening a drawing', (t) async {
    final file = File('${temp.path}/corrupt.png')..writeAsStringSync('invalid');
    picker.path = file.path;
    imageSlot(DrawingTarget.isoScan);
    await t.pumpWidget(app());
    await until(
        t, () => find.text('Nie można otworzyć zdjęcia').evaluate().isNotEmpty);
    expect(keyOf('drawing-accept'), findsNothing);
    await hit(t, keyOf('drawing-discard'));
    expect(find.text('Zmień zdjęcie'), findsNothing);
    await settleStorage(t);
  });

  testWidgets(
      'Files opens a drawing and rejects a corrupt replacement before discard',
      (t) async {
    final files = ReferencePicker(sample.path);
    FilePicker.platform = files;
    await t.pumpWidget(app());
    await settleStorage(t);
    await hit(t, find.text('Wybierz zdjęcie'));
    await t.tap(keyOf('drawing-source-files'));
    await until(t, () => find.text('Zmień zdjęcie').evaluate().isNotEmpty);
    await settleStorage(t);
    expect(picker.source, isNull);
    final bad = File('${temp.path}/bad.png')
      ..writeAsBytesSync(List.filled(2048, 0));
    files.path = bad.path;
    await hit(t, find.text('Zmień zdjęcie'));
    await t.tap(keyOf('drawing-source-files'));
    await until(
        t,
        () => find
            .textContaining('Nie można odczytać zdjęcia')
            .evaluate()
            .isNotEmpty);
    expect(find.text('Zastąpić bieżący odczyt?'), findsNothing);
    expect(find.text('Zmień zdjęcie'), findsOneWidget);
    await settleStorage(t);
  });

  testWidgets('ambiguous Android result cannot be assigned to a drawing',
      (t) async {
    imageSlot(DrawingTarget.isoScan);
    picker.multiple = true;
    await t.pumpWidget(app());
    await until(
        t,
        () => find
            .textContaining('Nie udało się odzyskać')
            .evaluate()
            .isNotEmpty);
    expect(keyOf('drawing-recovery'), findsNothing);
    expect(find.text('Zmień zdjęcie'), findsNothing);
    expect(
        (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
    await settleStorage(t);
  });

  testWidgets('a late photo cannot interrupt a new project', (t) async {
    picker.release = Completer<void>();
    imageSlot(DrawingTarget.isoScan);
    await t.pumpWidget(app());
    await until(t, () => picker.recovered == 1);
    await t.enterText(find.byType(TextField).first, 'R-68');
    picker.release!.complete();
    await settleStorage(t);
    expect(keyOf('drawing-recovery'), findsNothing);
    expect(find.text('R-68'), findsOneWidget);
    expect(find.text('Zmień zdjęcie'), findsNothing);
  });

  testWidgets('empty Android response clears its marker without a prompt',
      (t) async {
    picker.path = null;
    imageSlot(DrawingTarget.pid);
    await t.pumpWidget(app(pid: true));
    await until(t, () => picker.recovered == 1);
    await settleStorage(t);
    expect(keyOf('drawing-recovery'), findsNothing);
    expect(
        (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
    await hit(t, find.text('Zrób zdjęcie'));
    expect(picker.destination, ['guest', 'drawing', 'pid']);
    expect(picker.source, ImageSource.camera);
    expect(
        (await SharedPreferences.getInstance()).containsKey(marker), isFalse);
    await settleStorage(t);
  });

  for (final target in DrawingTarget.values) {
    for (final recovering in [true, false]) {
      testWidgets(
          '${target.name} ignores late ${recovering ? "recovery" : "gallery"} after account switch',
          (t) async {
        final old = AccountService.instance;
        final client = MockClient((_) async =>
            http.Response('{"account":{"id":"b"},"token":"fixture"}', 200));
        final account = AccountService.forTesting(client);
        AccountService.instance = account;
        addTearDown(() {
          AccountService.instance = old;
          account.dispose();
          client.close();
        });
        await t.runAsync(account.load);
        if (recovering) imageSlot(target);
        picker.release = Completer<void>();
        await t.pumpWidget(app(pid: target == DrawingTarget.pid));
        if (recovering) {
          await until(t, () => picker.recovered == 1);
        } else {
          await settleStorage(t);
          if (target == DrawingTarget.pid) {
            await t.tap(keyOf('pid-gallery'));
            await t.pump();
          } else {
            await hit(t, find.text('Wybierz zdjęcie'));
            await t.tap(keyOf('drawing-source-gallery'));
          }
          await until(t, () => picker.source == ImageSource.gallery);
        }
        await t.runAsync(() => account.signIn('fixture', 'fixture'));
        picker.release!.complete();
        await settleStorage(t);
        expect(keyOf('drawing-recovery'), findsNothing);
        expect(find.byType(PidPhotoReader), findsNothing);
        expect(find.text('Zmień zdjęcie'), findsNothing);
        expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
        expect((await SharedPreferences.getInstance()).containsKey(marker),
            isFalse);
        await t.runAsync(() async {
          expect(await IsoScanDao().listRecent(), isEmpty);
          expect(await PidStore.recent(), isEmpty);
          await (await PidStore.db()).close();
        });
      });
    }
  }

  testWidgets('switching account closes the recovered drawing before approval',
      (t) async {
    final old = AccountService.instance;
    final client = MockClient((_) async =>
        http.Response('{"account":{"id":"other"},"token":"fixture"}', 200));
    final guest = AccountService.forTesting(client);
    AccountService.instance = guest;
    addTearDown(() {
      AccountService.instance = old;
      guest.dispose();
      client.close();
    });
    await t.runAsync(guest.load);
    imageSlot(DrawingTarget.isoScan);
    await t.pumpWidget(app());
    await until(t, canAccept);
    await t.runAsync(() => guest.signIn('fixture', 'fixture'));
    await settleStorage(t);
    expect(keyOf('drawing-recovery'), findsNothing);
    expect(find.byType(RawImage), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsOneWidget);
  });

  testWidgets('PID corrected tag is not a confirmed valve type', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 640);
    addTearDown(t.view.reset);
    const valve = PipeTrace(
        468,
        380,
        510,
        380,
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.valve,
            source: PidSource.edited,
            tag: '11.24.06A',
            dn: '40',
            evidence: Rect.fromLTWH(465, 350, 48, 60)));
    await t.runAsync(() async {
      final owner = await LocalRecordOwner.capture();
      final drawing = PidDrawing(1000, 700, sample.readAsBytesSync(), [valve]);
      await PidStore.put(
          PidProject('valve-test', 'QA-DN40.png', drawing, [], 'ocr'), owner);
    });
    await t.pumpWidget(app(pid: true));
    await until(t, () => find.textContaining('QA-DN40').evaluate().isNotEmpty);
    await t.tap(find.textContaining('QA-DN40').first);
    await until(t, () => find.byType(PidPhotoReader).evaluate().isNotEmpty);
    final reader = t.widget<PidPhotoReader>(find.byType(PidPhotoReader));
    reader.onPart(reader.parts.firstWhere((p) => p.info.tag == '11.24.06A'));
    await settleStorage(t);
    expect(find.textContaining('11.24.06A'), findsWidgets);
    expect(find.textContaining('Podgląd typu zaworu'), findsNothing);
    expect(find.textContaining('Porównaj symbol z legendą'), findsOneWidget);
    expect(keyOf('pid-original-symbol'), findsOneWidget);
    await hit(t, find.text('Wróć do schematu'));
    expect(keyOf('pid-original-symbol'), findsNothing);
    await settleStorage(t);
  });
}
