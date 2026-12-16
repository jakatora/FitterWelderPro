import 'package:image/image.dart' as img;
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_work_log.dart';
import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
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

import 'pid_photo_path_test.dart' show section;
import 'package:cut_list_app/features/pid_model/pid_photo_path_view.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_mesh.dart';

import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';

import 'package:cut_list_app/features/pid_model/pid_location.dart';
import 'package:cut_list_app/features/pid_model/pid_connection_view.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_path.dart';

PidDrawing longRoute() {
  final pic = img.Image(width: 1080, height: 810);
  img.fill(pic, color: img.ColorRgb8(246, 246, 242));
  final red = img.ColorRgb8(186, 47, 51);
  void line(int x, int y, int u, int v) =>
      img.drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: red, thickness: 3);
  line(20, 405, 1040, 405);
  final parts = <PipeTrace>[];
  for (int n = 0; n < 17; n++) {
    final x = 50 + 60 * n;
    final unknown = [1, 5, 9, 13].contains(n);
    if (unknown || n == 15) {
      line(x - 7, 398, x + 4, 405);
      line(x - 7, 412, x + 4, 405);
      img.drawString(pic, 'V-${n + 30}',
          font: img.arial24,
          x: x - 29,
          y: 365,
          color: img.ColorRgb8(26, 35, 45));
    }
    final mark = unknown
        ? PidPipeFlowMark(.5, false, PidFlowSource.unreadable,
            evidence: Rect.fromCenter(
                center: Offset(x.toDouble(), 405), width: 15, height: 16))
        : n == 15
            ? const PidPipeFlowMark(.5, true, PidFlowSource.drawing)
            : null;
    final source = section(n, flow: mark, dn: n == 16 ? '32' : '15');
    parts.add(
        PipeTrace(source.x1, 405, source.x2, 405, source.ink, source.info));
  }
  img.drawString(pic, 'A-10   DN 15    Q10',
      font: img.arial24, x: 410, y: 441, color: img.ColorRgb8(26, 35, 45));
  return PidDrawing(1080, 810, img.encodePng(pic), parts);
}

Future<void> tap(WidgetTester t, Finder f) async {
  expect(f, findsOneWidget);
  await Scrollable.ensureVisible(t.element(f), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Finder k(String name) => find.byKey(Key(name));
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late String oldPath;
  late Database guestDatabase;

  setUpAll(() async {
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
    folder = Directory.systemTemp.createTempSync('pid-reader-reopen-');
    await databaseFactory.setDatabasesPath(folder.path);

    guestDatabase = await PidStore.db();
  });
  tearDownAll(() async {
    await guestDatabase.close();
    await databaseFactory.setDatabasesPath(oldPath);
    folder.deleteSync(recursive: true);
  });

  final sheet = longRoute();
  test('order follows the pipe from end to end even when starting halfway', () {
    for (final i in [0, 2, 7, 9, 15]) {
      final path =
          PidPhotoPath.trace(sheet.traces[i], sheet.traces.reversed.toList());
      expect(
          path.sectionsInOrder
              .where((p) => p.info.flowMark?.source == PidFlowSource.unreadable)
              .map((p) => p.x1),
          [80, 320, 560, 800]);
      expect(path.strokes, hasLength(16));
    }
    const u = PidInfo(
        route: 'B',
        flowMark: PidPipeFlowMark(.5, false, PidFlowSource.unreadable));
    const square = [
      PipeTrace(20, 20, 50, 20, TraceInk.red, u),
      PipeTrace(50, 20, 50, 50, TraceInk.red, u),
      PipeTrace(50, 50, 20, 50, TraceInk.red, u),
      PipeTrace(20, 50, 20, 20, TraceInk.red, u),
    ];
    final loop = PidPhotoPath.trace(square[2], square)
        .sectionsInOrder
        .where((p) => p.info.flowMark?.source == PidFlowSource.unreadable);
    expect(loop, unorderedEquals(square));
  });
  testWidgets(
      'four unknown arrows need one entry with a count, not four identical actions',
      (t) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: PidPhotoPathView(
                drawing: sheet,
                initial: sheet.traces[7],
                parts: sheet.traces,
                industry: PidIndustry.general,
                radius: 1,
                bores: PidBoreScale.schematic,
                turns: 0,
                allowModel: false))));
    await t.pumpAndSettle();
    expect(find.text('Kierunek nieustalony · sprawdź'), findsNothing);
    expect(find.text('Nieczytelne strzałki · 4'), findsOneWidget);
  });

  testWidgets(
      'open numbered locations in all orientations without inventing directions',
      (t) async {
    for (var turns = 0; turns < 4; turns++) {
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child: MaterialApp(
              home: PidPhotoPathView(
                  key: ValueKey(turns),
                  drawing: sheet,
                  initial: sheet.traces[7],
                  parts: sheet.traces,
                  industry: PidIndustry.general,
                  radius: 1,
                  bores: PidBoreScale.schematic,
                  turns: turns,
                  allowModel: false))));
      await t.pumpAndSettle();
      await tap(t, k('photo-path-unknowns'));
      expect(t.widget<IconButton>(k('photo-path-prev')).onPressed, isNull);
      for (final (i, n) in [1, 5, 9, 13].indexed) {
        final map = t.widget<PidConnectionMap>(find.byType(PidConnectionMap));
        final anchor = Offset(50 + 60.0 * n, 405);
        expect(map.current.info.evidence!.center, anchor);
        expect(map.emphasized.single, sheet.traces[n]);
        expect(map.turns, turns);
        expect(find.text('Point ${i + 1} of 4'), findsOneWidget);
        expect(find.textContaining('Q10'), findsOneWidget);
        await tap(t, find.text('${i + 1}'));
        final photo = t.widget<PidPartLocation>(find.byType(PidPartLocation));
        expect(photo.region.center, anchor);
        expect(photo.turns, turns);
        expect(k('pid-flow-commit'), findsNothing);
        await tap(t, find.byType(CloseButton).last);
        if (i < 3) await tap(t, k('photo-path-next'));
      }
      expect(t.widget<IconButton>(k('photo-path-next')).onPressed, isNull);
      await tap(t, k('photo-path-prev'));
      expect(find.text('Point 3 of 4'), findsOneWidget);
      await tap(t, k('photo-path-end-review'));
      expect(k('photo-path-end-0'), findsOneWidget);
    }
  });

  for (final size in [
    const Size(640, 340),
    const Size(390, 844),
    const Size(1024, 660)
  ]) {
    testWidgets('a failed save must keep the actual point in view at $size',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              home: PidPhotoPathView(
                  drawing: sheet,
                  initial: sheet.traces[7],
                  parts: sheet.traces,
                  industry: PidIndustry.general,
                  saveArrow: (_, __) async => false,
                  radius: 1,
                  bores: PidBoreScale.schematic,
                  turns: 1,
                  allowModel: false))));
      await t.pumpAndSettle();
      await tap(t, k('photo-path-unknowns'));
      await tap(t, k('photo-path-next'));
      await tap(t, k('photo-path-next'));
      await tap(t, k('photo-path-unreadable-2'));
      await tap(t, k('pid-flow-forward'));
      await tap(t, k('pid-flow-commit'));
      expect(k('pid-flow-failed'), findsOneWidget);
      final viewer = k('location-view');
      final image = t.renderObject<RenderBox>(
          find.descendant(of: viewer, matching: find.byType(Image)));
      final at = image.localToGlobal(
          Offset(image.size.width * 590 / 1080, image.size.height * .5));
      expect((at - t.getCenter(viewer)).distance, lessThan(1));
      if (size.width > size.height) {
        expect(t.getRect(viewer).shortestSide, greaterThan(130));
      }
    });
  }

  for (final mode in ['save', 'conflict', 'account', 'stale', 'all']) {
    testWidgets('review a middle point on the stored path · $mode', (t) async {
      final id = 'review-many-$mode';
      final owner = await LocalRecordOwner.capture();
      await PidStore.put(PidProject(id, id, sheet, [], 'photo'), owner);
      final log = PidWorkLog(id, owner);
      for (final i in [1, 5, 9, 13]) {
        await log.write(PidWorkLog.partKey(sheet.traces[i]), 'A-10',
            PidWorkState.started, 'private',
            expected: null);
      }
      t.view.physicalSize = const Size(720, 1150);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Future<void> open() async {
        await t.pumpWidget(AppLanguageScope(
            controller: AppLanguageController(AppLanguage.pl),
            child: const MaterialApp(home: PidModelPage())));
        await t.pumpAndSettle();
        await tap(t, find.text(id));
        await tap(t, k('pid-photo-search'));
        await t.enterText(find.byType(TextField), 'medium Q10');
        await t.pumpAndSettle();
        await tap(t, find.byType(ListTile).first);
        await tap(t, k('pid-reader-trace'));
        await tap(t, k('photo-path-unknowns'));
      }

      await open();
      await tap(t, k('photo-path-next'));
      await tap(t, k('photo-path-unreadable-1'));
      expect(
          t.widget<PidPartLocation>(find.byType(PidPartLocation)).region.center,
          const Offset(350, 405));
      await tap(t, k('pid-flow-forward'));
      await tap(t, find.byType(CloseButton).last);
      expect(find.text('Punkt 2 z 4'), findsOneWidget);
      await tap(t, k('photo-path-unreadable-1'));
      expect(t.widget<FilledButton>(k('pid-flow-commit')).onPressed, isNull);
      await tap(
          t, k(mode == 'conflict' ? 'pid-flow-backward' : 'pid-flow-forward'));
      if (mode == 'account') {
        await t.runAsync(
            () async => AccountService.instance.signIn('other', 'fixture'));
        await t.pumpAndSettle();
        expect(find.byType(PidPhotoPathView), findsNothing);
        expect(find.byType(PidPartLocation), findsNothing);
        expect(find.textContaining('Q10'), findsNothing);
        await t.runAsync(() async => AccountService.instance.signOut());
        await t.pumpAndSettle();
        return;
      }
      if (mode == 'stale') {
        await PidStore.edit(id, sheet.traces.reversed.toList(), owner);
        await tap(t, k('pid-flow-commit'));
        expect(k('pid-flow-failed'), findsOneWidget);
        expect((await PidStore.get(id, owner))!.drawing.traces.first.x1,
            sheet.traces.last.x1);
        return;
      }
      await tap(t, k('pid-flow-commit'));
      if (mode == 'conflict') {
        expect(k('photo-path-dispute'), findsOneWidget);
        expect(k('photo-path-point-panel'), findsNothing);
        return;
      }
      expect(find.text('Punkt 2 z 3'), findsOneWidget);
      if (mode == 'all') {
        for (final index in [1, 1, 0]) {
          await tap(t, k('photo-path-unreadable-$index'));
          await tap(t, k('pid-flow-forward'));
          await tap(t, k('pid-flow-commit'));
        }
        expect(k('photo-path-unknowns'), findsNothing);
        await tap(t, k('photo-path-manuals'));
        expect(find.text('Punkt 1 z 4'), findsOneWidget);
        await tap(t, k('photo-path-next'));
        await tap(t, k('photo-path-next'));
        await tap(t, k('photo-path-manual-2'));
        expect(
            t
                .widget<PidPartLocation>(find.byType(PidPartLocation))
                .region
                .center,
            const Offset(590, 405));
        await tap(t, k('pid-flow-unreadable'));
        await tap(t, k('pid-flow-commit'));
        final updated = (await PidStore.get(id, owner))!.drawing;
        final check = PidPhotoPath.trace(updated.traces.first, updated.traces);
        expect(
            check.sectionsInOrder
                .where(
                    (p) => p.info.flowMark?.source == PidFlowSource.unreadable)
                .single
                .x1,
            560);
        expect(k('photo-path-unreadable-0'), findsOneWidget);
        return;
      }
      expect(
          t
              .widget<PidConnectionMap>(find.byType(PidConnectionMap))
              .emphasized
              .single
              .x1,
          560);
      final result = (await PidStore.get(id, owner))!.drawing;
      expect(result.displayImage, sheet.displayImage);
      for (final (n, part) in result.traces.indexed) {
        if (n == 5) {
          expect(part.info.flowMark!.source, PidFlowSource.user);
          expect(part.info.flowMark!.forward, isTrue);
          expect(part.info.flowMark!.evidence,
              sheet.traces[n].info.flowMark!.evidence);
        } else {
          expect(part.toJson(), sheet.traces[n].toJson());
        }
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await open();
      expect(find.text('Punkt 1 z 3'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(k('photo-path-unknowns'), findsOneWidget);
      await tap(t, find.byType(CloseButton).last);
      await tap(t, k('pid-work-list'));
      await tap(t, k('pid-work-export'));
      await tap(t, find.text('Zaznacz wszystko'));
      await tap(t, k('pid-export-next'));
      final file = File('${folder.path}/points.csv');
      FilePicker.platform = _Picker()..answer = () async => file.path;
      await t.runAsync(() async {
        await t.tap(k('pid-export-next'));
      });
      for (var i = 0; i < 60 && !file.existsSync(); i++) {
        await t.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pumpAndSettle();
      final csv = file.readAsStringSync();
      expect('Kierunek nieustalony'.allMatches(csv), hasLength(3));
      expect('w prawo'.allMatches(csv), hasLength(1));
      expect(csv, isNot(contains('private')));
    });
  }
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
