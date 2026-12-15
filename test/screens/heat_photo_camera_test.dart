// Zdjęcie numeru wytopu prosto z aparatu.
//
// Na starej wersji heat dodawało się tylko z galerii / plików (FilePicker),
// a `image_picker` leżał w pubspec nieużywany. Teraz: „Aparat / Galeria” na
// telefonie, sam plik na Windows / web; zdjęcie trafia do
// <documents>/heat_photos (objęte kopią). Picker to atrapa.

import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:cut_list_app/database/component_heat_dao.dart';
import 'package:cut_list_app/database/heat_photo_dao.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/segment_dao.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/models/component_heat.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/screens/heat_photos_screen.dart';
import 'package:cut_list_app/screens/project_components_screen.dart';
import 'package:cut_list_app/services/heat_photo_capture.dart';
import 'package:cut_list_app/services/android_photo_recovery.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/services/heat_photo_storage.dart';
import 'package:cut_list_app/widgets/heat_photo_source_buttons.dart';

import '../support/test_database.dart';

class _FakePicker implements HeatPhotoPicker {
  _FakePicker(this.result);

  String? result;
  String? lost;
  Object? error;
  final List<HeatPhotoSource> asked = [];

  @override
  Future<String?> pick(HeatPhotoSource source) async {
    asked.add(source);
    if (error != null) throw error!;
    return result;
  }

  @override
  Future<String?> retrieveLost() async {
    final l = lost;
    lost = null;
    return l;
  }
}

const _projectId = 'heat-cam-proj';

Project _project() => Project(
      id: _projectId,
      name: 'Heat aparat',
      materialGroup: 'SS',
      diameterMm: 114.3,
      wallThicknessMm: 3.05,
      currentDiameterMm: 114.3,
      stockLengthMm: 6000,
      sawKerfMm: 1,
      gapMm: 0,
      createdAt: 1,
      updatedAt: 1,
    );

Widget _wrap(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.en),
      child: MaterialApp(home: child),
    );

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 150 && !done(); i++) {
    await flushTestDatabase(tester);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  useTestDatabase();

  late Directory sandbox;
  late Directory heatDir;
  late File cameraShot;
  late _FakePicker picker;
  final originalPicker = HeatPhotoPicker.instance;

  setUpAll(() async {
    sandbox = await Directory.systemTemp.createTemp('fwp_heat_cam_');
    heatDir = Directory(p.join(sandbox.path, 'documents', 'heat_photos'));
    final cache = Directory(p.join(sandbox.path, 'cache'));
    await cache.create(recursive: true);
    cameraShot = File(p.join(cache.path, 'image_picker_cam.jpg'));
    await cameraShot.writeAsBytes(<int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    await ProjectDao().insert(_project());
    await SegmentDao().insert({
      'id': 'heat-cam-s1',
      'project_id': _projectId,
      'seq_no': 1,
      'diameter_mm': 114.3,
      'wall_thickness_mm': 3.05,
      'start_kind': 'logical',
      'start_library_id': null,
      'start_value_mm': 0.0,
      'end_kind': 'logical',
      'end_library_id': null,
      'end_value_mm': 0.0,
      'iso_ref': 'OPEN|OPEN',
      'iso_expr': '1000',
      'iso_mm': 1000.0,
      'cut_mm': 1000.0,
      'created_at': 1,
      'updated_at': 1,
    });
  });

  tearDownAll(() async {
    debugHeatPhotosDirectoryOverride = null;
    HeatPhotoPicker.instance = originalPicker;
    // Best-effort: na Windows plik wyświetlanego zdjęcia bywa jeszcze
    // otwarty przez dekoder obrazu, a katalog tymczasowy i tak sprząta system.
    try {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    } on FileSystemException catch (_) {}
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugHeatPhotosDirectoryOverride = heatDir;
    picker = _FakePicker(cameraShot.path);
    HeatPhotoPicker.instance = picker;
  });

  test('only an outstanding Android picker carries a heat-project destination', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final owner = await LocalRecordOwner.capture();
    final prefs = await SharedPreferences.getInstance();
    const marker = 'pending_heat_photo_project_v1';
    await AndroidPhotoRecovery.pick(() async {
      expect(prefs.getStringList(marker), [owner.key, _projectId]);
      await expectLater(AndroidPhotoRecovery.pick(() async => null), throwsStateError);
      expect(prefs.getStringList(marker), [owner.key, _projectId]);
      return null;
    }, owner: owner, projectId: _projectId);
    expect(prefs.containsKey(marker), isFalse);
    await prefs.setStringList(marker, [owner.key, _projectId]);
    await AndroidPhotoRecovery.pick(() async {
      expect(prefs.containsKey(marker), isFalse);
      return null;
    });
  });

  Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(screen));
  }

  group('ekran „Heat numbers”', () {
    testWidgets('telefon: Aparat / Galeria, zdjęcie z aparatu trafia do '
        'heat_photos i do bazy', (tester) async {
      await pumpScreen(tester, const HeatPhotosScreen(projectId: _projectId));
      await _pumpUntil(
          tester, () => find.byType(FloatingActionButton).evaluate().isNotEmpty &&
              find.byType(CircularProgressIndicator).evaluate().isEmpty);

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      final camera = find.byKey(const ValueKey('heat-photo-source-camera'));
      final gallery = find.byKey(const ValueKey('heat-photo-source-gallery'));
      expect(camera, findsOneWidget);
      expect(gallery, findsOneWidget);
      expect(find.text('Camera'), findsOneWidget);
      expect(find.text('Gallery'), findsOneWidget);
      expect(tester.getSize(camera).height, greaterThanOrEqualTo(64));
      expect(tester.getSize(gallery).height, greaterThanOrEqualTo(64));

      await tester.tap(camera);
      await tester.pumpAndSettle();
      expect(picker.asked, [HeatPhotoSource.camera]);
      expect(find.text('Add HEAT number (optional)'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'HEAT 4471-B');
      // v23: osobne pole na numer wytopu (dotąd tylko notatka).
      await tester.enterText(
          find.byKey(const ValueKey('heat-photo-heat-no')), '4471-B');
      await tester.ensureVisible(find.text('Enlarge photo'));
      await tester.tap(find.text('Enlarge photo'));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.text('Heat 4471-B'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('4471-B'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await _pumpUntil(tester, () => find.text('Heat: 4471-B').evaluate().isNotEmpty);
      expect(find.text('Heat: 4471-B'), findsOneWidget);

      final rows = await tester
          .runAsync(() => HeatPhotoDao().listForProject(_projectId));
      final row = rows!.firstWhere((r) => r.note == 'HEAT 4471-B');
      expect(row.heatNo, '4471-B');
      expect(p.isWithin(heatDir.path, row.imagePath), isTrue,
          reason: 'kopia w heat_photos, nie ścieżka z cache pickera');
      expect(await tester.runAsync(() => File(row.imagePath).readAsBytes()),
          <int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    });

    testWidgets('Windows: bez arkusza, od razu wybór pliku', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        picker.result = null; // użytkownik zamknął okno wyboru
        await pumpScreen(tester, const HeatPhotosScreen(projectId: _projectId));
        await _pumpUntil(tester,
            () => find.byType(CircularProgressIndicator).evaluate().isEmpty);

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        expect(picker.asked, [HeatPhotoSource.files]);
        expect(find.byKey(const ValueKey('heat-photo-source-camera')),
            findsNothing);
        expect(find.text('Add HEAT number (optional)'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('Android zabił aplikację przy aparacie: zdjęcie wraca po '
        'ponownym otwarciu', (tester) async {
      SharedPreferences.setMockInitialValues({
        'pending_heat_photo_project_v1': <String>['guest', _projectId],
      });
      picker.lost = cameraShot.path;
      await pumpScreen(tester, const HeatPhotosScreen(projectId: _projectId));
      await _pumpUntil(tester,
          () => find.text('Add HEAT number (optional)').evaluate().isNotEmpty);
      expect(find.text('Add HEAT number (optional)'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    for (final (label, destination) in [
      ('another project', ['guest', 'other-project']),
      ('another account', ['account:other', _projectId]),
      ('an unknown destination', <String>[]),
    ]) {
      testWidgets('the heat register does not consume an Android photo for $label', (tester) async {
        SharedPreferences.setMockInitialValues({
          if (destination.isNotEmpty) 'pending_heat_photo_project_v1': destination,
        });
        picker.lost = cameraShot.path;
        await pumpScreen(tester, const HeatPhotosScreen(projectId: _projectId));
        await _pumpUntil(tester, () => find.byType(FloatingActionButton).evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty);
        await tester.pumpAndSettle();
        expect(find.text('Add HEAT number (optional)'), findsNothing);
        expect(picker.lost, cameraShot.path);
      });
    }

    testWidgets('brak zgody na aparat: komunikat, nic nie zapisane',
        (tester) async {
      picker.error = PlatformException(code: 'camera_access_denied');
      await pumpScreen(tester, const HeatPhotosScreen(projectId: _projectId));
      await _pumpUntil(tester,
          () => find.byType(CircularProgressIndicator).evaluate().isEmpty);
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('heat-photo-source-camera')));
      await tester.pumpAndSettle();
      expect(find.textContaining('No camera permission'), findsOneWidget);
      expect(find.text('Add HEAT number (optional)'), findsNothing);
    });
  });

  group('„Komponenty / Heat” — okno „Dodaj HEAT”', () {
    testWidgets('Aparat w oknie: heat z kopią zdjęcia w heat_photos',
        (tester) async {
      await pumpScreen(
          tester, const ProjectComponentsScreen(projectId: _projectId));
      // Segment z otwartymi końcami: jedno miejsce — jego rura (wcześniej
      // rura nie miała wiersza, a był fałszywy „OPEN END”).
      await _pumpUntil(tester,
          () => find.textContaining('S01 • Pipe').evaluate().isNotEmpty);
      expect(find.textContaining('OPEN END'), findsNothing);

      await tester.tap(find.byTooltip('Add heat').last);
      await tester.pumpAndSettle();

      // Pusty numer: okno zostaje i mówi, czego brakuje (dawniej zamykało
      // się i nic nie zapisywało).
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(find.text('Enter the heat number.'), findsOneWidget);

      final camera = find.byKey(const ValueKey('heat-photo-source-camera'));
      expect(camera, findsOneWidget);
      expect(find.byKey(const ValueKey('heat-photo-source-gallery')),
          findsOneWidget);
      expect(tester.getSize(camera).height, greaterThanOrEqualTo(64));

      await tester.enterText(
          find.widgetWithText(TextField, 'Heat number'), 'H-77821');
      await tester.tap(camera);
      await tester.pumpAndSettle();
      expect(picker.asked, [HeatPhotoSource.camera]);
      expect(find.textContaining('image_picker_cam.jpg'), findsOneWidget);

      await tester.tap(find.text('Save'));
      // Numer widać na liście (dawniej tylko licznik „Heat: 1”).
      await _pumpUntil(
          tester, () => find.widgetWithText(OutlinedButton, 'H-77821').evaluate().isNotEmpty);
      expect(find.widgetWithText(OutlinedButton, 'H-77821'), findsOneWidget);

      final heats = await tester
          .runAsync(() => ComponentHeatDao().listForProject(_projectId));
      final heat = heats!.single;
      expect(heat.heatNo, 'H-77821');
      expect(heat.segmentId, 'heat-cam-s1');
      expect(heat.side, TraceSide.pipe);
      expect(p.isWithin(heatDir.path, heat.imagePath!), isTrue);

      // Poprawka numeru: dotknięcie chipu → edycja.
      await tester.tap(find.widgetWithText(OutlinedButton, 'H-77821'));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('heat-number-field')), 'H-77822');
      await tester.tap(find.text('Save'));
      await _pumpUntil(
          tester, () => find.widgetWithText(OutlinedButton, 'H-77822').evaluate().isNotEmpty);
      final fixed = await tester
          .runAsync(() => ComponentHeatDao().listForProject(_projectId));
      expect(fixed!.single.heatNo, 'H-77822');
    });
  });

  testWidgets('HeatPhotoSourceButtons: Galeria oddaje ścieżkę', (tester) async {
    String? got;
    await tester.pumpWidget(_wrap(Scaffold(
      body: HeatPhotoSourceButtons(onPicked: (path) => got = path),
    )));
    await tester.tap(find.byKey(const ValueKey('heat-photo-source-gallery')));
    await tester.pump();
    expect(picker.asked, [HeatPhotoSource.gallery]);
    expect(got, cameraShot.path);
  });
}
