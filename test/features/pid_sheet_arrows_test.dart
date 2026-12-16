import 'package:image/image.dart' as img;
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_mesh.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_path_view.dart';
import 'package:cut_list_app/features/pid_model/pid_engineering_data.dart';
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
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';

import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';

import 'package:cut_list_app/features/pid_model/pid_location.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_verification.dart';
import 'package:cut_list_app/features/pid_model/pid_sheet_backup.dart';

const olderB1 = '$reviewedSheetHash-sheet-v1';

PidDrawing earlierLines() {
  final pic = img.Image(width: 1024, height: 473);
  img.fill(pic, color: img.ColorRgb8(246, 246, 242));
  final ink = img.ColorRgb8(37, 54, 67);
  const a = PipeTrace(
      404,
      162.469,
      421.6,
      162.469,
      TraceInk.red,
      PidInfo(
          kind: PidKind.pipe,
          source: PidSource.reviewed,
          flowMark: PidPipeFlowMark(.2, false, PidFlowSource.user)));
  const b = PipeTrace(
      437.6,
      132.856,
      437.6,
      153.665,
      TraceInk.red,
      PidInfo(
          kind: PidKind.pipe,
          source: PidSource.reviewed,
          flowMark: PidPipeFlowMark(.65, true, PidFlowSource.unreadable)));
  const c = PipeTrace(
      191.2,
      183.277,
      265.6,
      184.078,
      TraceInk.red,
      PidInfo(
          kind: PidKind.pipe,
          source: PidSource.reviewed,
          flowMark: PidPipeFlowMark(.9, true, PidFlowSource.user)));
  const d = PipeTrace(
      267.2,
      184.078,
      345.6,
      184.878,
      TraceInk.red,
      PidInfo(
          kind: PidKind.pipe,
          source: PidSource.reviewed,
          flowMark: PidPipeFlowMark(.9, true, PidFlowSource.suggestion)));
  final parts = [
    a,
    b,
    c.withInfo(verifyPhotoPipe(c.info, 'CW-15', '15', 'CW')!),
    d
  ];
  for (final p in parts) {
    img.drawLine(pic,
        x1: p.x1.round(),
        y1: p.y1.round(),
        x2: p.x2.round(),
        y2: p.y2.round(),
        color: ink,
        thickness: 2);
  }
  return PidDrawing(1024, 473, img.encodePng(pic), parts);
}

Future<void> saveEarlierLines(LocalRecordOwner owner) async {
  final drawing = earlierLines();
  await PidStore.put(
      PidProject(olderB1, 'B1-OLD', drawing, [], 'reviewed'), owner);
  await (await PidStore.db(owner)).update('drawings', {'reviewRevision': 2},
      where: 'id=?', whereArgs: [olderB1]);
  await PidStore.savePhoto(
      olderB1, drawing.traces.first, drawing.preview, owner);
  final log = PidWorkLog(olderB1, owner);
  for (final (i, p) in drawing.traces.take(3).indexed) {
    await log.write(
        PidWorkLog.partKey(p), 'B1 #$i', PidWorkState.started, 'private memo',
        expected: null);
  }
}

PidDrawing severalLines() {
  final pic = img.Image(width: 1080, height: 810);
  img.fill(pic, color: img.ColorRgb8(246, 246, 242));
  final ink = img.ColorRgb8(37, 54, 67);
  void line(int x, int y, int u, int v) =>
      img.drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: ink, thickness: 4);
  final parts = <PipeTrace>[];
  for (final (i, route, dn, fluid, x, y) in [
    (0, 'A-10', '15', 'Q10', 205, 160),
    (1, 'A-10', '15', 'Q10', 815, 160),
    (2, 'B-20', '32', 'CW', 570, 365),
    (3, 'B-20', '32', 'CW', 210, 570),
    (4, 'C-33', '80', 'SW', 795, 650),
  ]) {
    line(x - 160, y, x + 185, y);
    line(x - 14, y - 11, x + 3, y);
    line(x - 14, y + 11, x + 3, y);
    img.drawString(pic, '$route  DN $dn  $fluid',
        font: img.arial24, x: x - 123, y: y - 55, color: ink);
    final mark = PidPipeFlowMark(
        160 / 345,
        false,
        i == 4
            ? PidFlowSource.drawing
            : i == 3
                ? PidFlowSource.user
                : PidFlowSource.unreadable,
        evidence: Rect.fromCenter(
            center: Offset(x.toDouble(), y.toDouble()), width: 32, height: 24));
    final p = section(i, route: route, dn: dn, fluid: fluid, flow: mark);
    parts.add(PipeTrace(
        x - 160.0, y.toDouble(), x + 185.0, y.toDouble(), p.ink, p.info));
  }
  parts.add(section(0, route: 'OTHER'));
  return PidDrawing(1080, 810, img.encodePng(pic), parts.reversed.toList());
}

PidDrawing cornerArrow({bool moved = false, bool pair = false}) {
  final pic = img.Image(width: 800, height: 600);
  img.fill(pic, color: img.ColorRgb8(246, 246, 242));
  final ink = img.ColorRgb8(37, 54, 67);
  final y = moved ? 100 : 6;
  void line(int x, int h, int u, int v) =>
      img.drawLine(pic, x1: x, y1: h, x2: u, y2: v, color: ink, thickness: 3);
  line(0, y, 415, y);
  line(0, y - 5, 6, y);
  line(0, y + 5, 6, y);
  line(0, y + 40, 415, y + 40);
  img.drawString(pic, 'CW  DN 32',
      font: img.arial14, x: 28, y: y + 4, color: ink);
  final mark = PidPipeFlowMark(6 / 415, false, PidFlowSource.unreadable,
      evidence: Rect.fromLTWH(-10, y - 16.0, 32, 32));
  final p = section(0,
      route: 'B-20',
      dn: '32',
      fluid: 'CW',
      flow: mark,
      source: PidSource.engineering);
  final info = PidInfo.read({
    ...p.info.toJson(),
    'drawingReference': PidDrawingReference('test.xml', 'pipe', 'Pipe').json(),
  });
  final parts = [PipeTrace(0, y.toDouble(), 415, y.toDouble(), p.ink, info)];
  if (pair) {
    final row = 600 - y;
    line(390, row, 799, row);
    line(787, row - 5, 794, row);
    line(787, row + 5, 794, row);
    img.drawString(pic, 'DN 50',
        font: img.arial14, x: 710, y: row - 24, color: ink);
    parts.add(PipeTrace(
        390,
        row.toDouble(),
        799,
        row.toDouble(),
        p.ink,
        PidInfo.read({
          ...info.toJson(),
          'dn': '50',
          'drawingReference':
              PidDrawingReference('test.xml', 'other', 'Pipe').json(),
          'flowMark': PidPipeFlowMark(404 / 409, true, PidFlowSource.user,
                  evidence: Rect.fromLTWH(778, row - 16.0, 32, 32))
              .json(),
        })));
  }
  return PidDrawing(800, 600, img.encodePng(pic), parts);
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

  final sheet = severalLines();

  testWidgets(
      'B1 keeps the original stroke of local directions through a revision and a ZIP',
      (t) async {
    final owner = await LocalRecordOwner.capture();
    final before = earlierLines();
    await t.runAsync(() async {
      await saveEarlierLines(owner);
      Future<void> check() async {
        final current = (await PidStore.get(olderB1, owner))!;
        final parts = current.drawing.traces;
        for (final p in before.traces.take(3)) {
          final found = parts
              .where((q) => PidStore.photoAnchor(q) == PidStore.photoAnchor(p));
          expect(found, hasLength(1), reason: PidStore.photoAnchor(p));
          expect(found.single.info.flowMark!.json(), p.info.flowMark!.json());
        }
        expect(
            parts.any((p) =>
                PidStore.photoAnchor(p) ==
                PidStore.photoAnchor(before.traces.last)),
            isFalse);
        final verified = parts.singleWhere((p) => p.info.route == 'CW-15');
        expect(verified.info.pipeFluidCode, 'CW');
        expect(verified.info.dn, '15');
        expect(current.retainedArrows, 3);
        expect(current.drawing.preview, before.preview);
        expect((await PidStore.photo(olderB1, before.traces.first, owner))!.$1,
            before.preview);
        final log = PidWorkLog.forProject(current, owner);
        final entries = await log.read();
        for (final p in before.traces.take(3)) {
          final key = PidWorkLog.partKey(p);
          expect(log.previousReading(p), isTrue);
          await log.checkExport({
            key: (
              revision: entries[key]!.revision,
              signature: PidWorkLog.partSignature(p)
            )
          }, 1024, 473);
        }
      }

      await check();
      final zip = (await PidSheetBackup.capture(olderB1, owner)).encode();
      for (final table in ['field_work', 'detail_photos', 'drawings']) {
        await guestDatabase.delete(table,
            where: table == 'drawings' ? 'id=?' : 'drawing=?',
            whereArgs: [olderB1]);
      }
      await PidSheetBackup.decode(zip, owner).restore();
      await check();
    });
    if (t.takeException() case final Object error) throw error;
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    await tap(t, find.text('B1-OLD'));
    expect(
        find.textContaining('Check the arrows on the photo',
            findRichText: true),
        findsOneWidget);
    expect(
        find.textContaining('Uncertain arrow matches in DEXPI',
            findRichText: true),
        findsNothing);
    await tap(t, k('pid-xml-show-retained'));
    expect(find.text('Saved direction · left'), findsOneWidget);
    await tap(t, find.byTooltip('Next arrow'));
    expect(find.text('Direction unknown'), findsOneWidget);
    await tap(t, find.byTooltip('Previous arrow'));
    final location = t.widget<PidPartLocation>(find.byType(PidPartLocation));
    expect(location.region.center.dx, closeTo(407.52, .001));
    expect(location.region.center.dy, closeTo(162.469, .001));
    await tap(t, find.byType(CloseButton).last);
    await tap(t, k('pid-work-list'));
    await tap(t, k('pid-work-export'));
    await tap(t, find.text('Select all'));
    await tap(t, k('pid-export-next'));
    final file = File('${folder.path}/earlier.csv');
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
    expect('Previous photo reading'.allMatches(csv), hasLength(3));
    expect(csv, contains('Direction unknown'));
    expect(csv, contains('CW-15'));
    expect(csv, isNot(contains('DEXPI')));
    expect(csv, isNot(contains('private memo')));
  });

  testWidgets(
      'near a corner show the visible crop and keep the original mark on save',
      (t) async {
    final owner = await LocalRecordOwner.capture();
    final drawing = cornerArrow();
    final original = drawing.traces.single;
    expect(PidSheetArrows.region(original, drawing),
        const Rect.fromLTRB(0, 0, 22, 22));
    const id = 'edge-test';
    await PidStore.put(PidProject(id, id, drawing, [], 'photo'), owner);
    final log = PidWorkLog(id, owner);
    await log.write(PidWorkLog.partKey(original), 'B-20', PidWorkState.started,
        'private memo',
        expected: null);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    await tap(t, find.text(id));
    await tap(t, k('pid-sheet-arrows'));
    await tap(t, k('pid-arrow-row-0'));
    expect(k('pid-flow-edge'), findsOneWidget);
    final viewer = k('location-view');
    final image = find.descendant(of: viewer, matching: find.byType(Image));
    void checkCorner() {
      final p = t.getTopLeft(image) - t.getTopLeft(viewer);
      expect(p.dx, inInclusiveRange(12, 24));
      expect(p.dy, inInclusiveRange(12, 24));
    }

    checkCorner();
    await tap(t, find.text('Full sheet'));
    checkCorner();
    await tap(t, find.text('Zoom to area'));
    checkCorner();
    await tap(t, k('pid-flow-unreadable'));
    await tap(t, k('pid-flow-commit'));
    expect(find.byType(PidPartLocation), findsNothing);
    final reopened = (await PidStore.get(id, owner))!.drawing;
    expect(reopened.preview, drawing.preview);
    expect(reopened.traces.single.info.flowMark!.json(),
        original.info.flowMark!.json());
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap(t, k('pid-work-list'));
    await tap(t, k('pid-work-export'));
    await tap(t, find.text('Select all'));
    await tap(t, k('pid-export-next'));
    final file = File('${folder.path}/edge.csv');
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
    expect(csv, contains('Direction unknown'));
    expect(csv, contains('CW'));
    expect(csv, contains('25.9%'));
    expect(csv, contains('1.0%'));
    expect(csv, isNot(contains('private memo')));
    expect(csv, isNot(contains('user entry')));
  });

  testWidgets('a pipe path retains a cropped corner in all four orientations',
      (t) async {
    final drawing = cornerArrow();
    final stroke = drawing.traces.single;
    for (final turns in [0, 1, 2, 3]) {
      PidPipeFlowMark? saved;
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child: MaterialApp(
              home: PidPhotoPathView(
                  key: ValueKey(turns),
                  initial: stroke,
                  drawing: drawing,
                  parts: drawing.traces,
                  industry: PidIndustry.general,
                  radius: 1,
                  bores: PidBoreScale.schematic,
                  turns: turns,
                  allowModel: false,
                  saveArrow: (_, mark) async {
                    saved = mark;
                    return true;
                  }))));
      await t.pumpAndSettle();
      await tap(t, k('photo-path-unreadable-0'));
      expect(k('pid-flow-edge'), findsOneWidget);
      final viewer = k('location-view');
      final frame = t.getRect(viewer);
      final image = t.renderObject<RenderBox>(
          find.descendant(of: viewer, matching: find.byType(Image)));
      final at = image.localToGlobal(Offset.zero);
      final corner = [
        frame.topLeft,
        frame.topRight,
        frame.bottomRight,
        frame.bottomLeft
      ][turns];
      expect((at.dx - corner.dx).abs(), closeTo(18, 0.1));
      expect((at.dy - corner.dy).abs(), closeTo(18, 0.1));
      await tap(t, k('pid-flow-forward'));
      expect(find.text('Save · ${['right', 'down', 'left', 'up'][turns]}'),
          findsOneWidget);
      await tap(t, k('pid-flow-commit'));
      expect(saved!.source, PidFlowSource.user);
      expect(saved!.forward, isTrue);
      expect(saved!.fraction, 6 / 415);
      expect(saved!.evidence, const Rect.fromLTRB(-10, -10, 22, 22));
    }
  });

  for (final photo in [false, true]) {
    testWidgets(
        'a moved XML pipe explains why the previous arrow is retained, photo=$photo',
        (t) async {
      final owner = await LocalRecordOwner.capture();
      final id = photo ? 'qa-dexpi-photo' : 'qa-xml';
      PidProject revision(bool moved) => PidProject(
          id,
          id,
          cornerArrow(moved: moved, pair: photo),
          [],
          photo ? 'photo' : 'dexpi',
          PidIndustry.general,
          (unplaced: 0, artworkSkipped: 0));
      await PidStore.put(revision(false), owner, xmlRevision: 1);
      await PidStore.refreshXml(revision(true), 2, owner,
          registeredPhoto: photo);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: const MaterialApp(home: PidModelPage())));
      await t.pumpAndSettle();
      await tap(t, find.text(id));
      expect(k('pid-xml-retained'), findsOneWidget);
      expect(
          find.textContaining(
              photo ? 'Zachowano oznaczenia' : 'Poprzednia wersja arkusza'),
          findsOneWidget);
      await tap(t, k('pid-xml-show-retained'));
      final location = t.widget<PidPartLocation>(find.byType(PidPartLocation));
      expect(location.region.center, const Offset(11, 11));
      expect(location.drawing.traces.first.y1, 6);
      if (photo) {
        await tap(t, find.byTooltip('Następna strzałka'));
        expect(
            t
                .widget<PidPartLocation>(find.byType(PidPartLocation))
                .region
                .center,
            const Offset(789, 589));
        expect(find.text('2 / 2'), findsOneWidget);
        await tap(t, find.byTooltip('Poprzednia strzałka'));
        expect(find.text('1 / 2'), findsOneWidget);
      }
      expect(k('pid-flow-commit'), findsNothing);
      await tap(t, find.byType(CloseButton).last);
      expect((await PidStore.get(id, owner))!.drawing.traces.first.y1, 6);
      await PidStore.refreshXml(revision(false), 3, owner,
          registeredPhoto: photo);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: const MaterialApp(home: PidModelPage())));
      await t.pumpAndSettle();
      await tap(t, find.text(id));
      expect(k('pid-xml-retained'), findsNothing);
    });
  }

  testWidgets(
      'sorted by visible position on every rotation, no inferred arrow on a bare line',
      (t) async {
    final expected = [
      [205, 815, 570],
      [205, 570, 815],
      [570, 815, 205],
      [815, 570, 205]
    ];
    for (var turns = 0; turns < 4; turns++) {
      final positions = <int>[];
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child: MaterialApp(
              home: PidSheetArrows(
                  key: ValueKey(turns),
                  drawing: sheet,
                  parts: sheet.traces,
                  turns: turns,
                  onChoose: (p, r) => positions.add(r.center.dx.round())))));
      await t.pumpAndSettle();
      expect(find.text('Unconfirmed directions · 3'), findsOneWidget);
      for (final n in [0, 1, 2]) {
        await tap(t, k('pid-arrow-row-$n'));
      }
      expect(positions, expected[turns]);
    }
  });

  for (final testCase in ['save', 'stale', 'account', 'keep', 'finish']) {
    testWidgets('review arrows across disconnected pipes · $testCase',
        (t) async {
      t.view.physicalSize = const Size(720, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final id = 'review-$testCase';
      final owner = await LocalRecordOwner.capture();
      final point = sheet.traces
          .singleWhere((p) => p.info.flowMark?.evidence?.center.dx == 570);
      await PidStore.put(PidProject(id, id, sheet, [], 'photo'), owner);
      final log = PidWorkLog(id, owner);
      final target = PidWorkLog.partKey(point);
      await log.write(target, 'B-20', PidWorkState.started, 'private',
          expected: null);
      for (final other in sheet.traces.where((p) => p.info.route == 'A-10')) {
        await log.write(
            PidWorkLog.partKey(other), 'A-10', PidWorkState.started, 'private',
            expected: null);
      }
      Future<void> open() async {
        await t.pumpWidget(AppLanguageScope(
            controller: AppLanguageController(AppLanguage.pl),
            child: const MaterialApp(home: PidModelPage())));
        await t.pumpAndSettle();
        await tap(t, find.text(id));
        await tap(t, k('pid-sheet-arrows'));
      }

      Future<void> query(String q) async {
        await t.enterText(find.byType(TextField), q);
        await t.pumpAndSettle();
      }

      await open();
      expect(find.text('Nieustalone kierunki · 3'), findsOneWidget);
      expect(find.text('C-33'), findsNothing);
      await query('DN 150');
      expect(k('pid-arrow-row-0'), findsNothing);
      await query('A-10');
      expect(find.text('A-10'), findsNWidgets(3));
      await tap(t, k('pid-arrow-row-1'));
      expect(
          t.widget<PidPartLocation>(find.byType(PidPartLocation)).region.center,
          const Offset(815, 160));
      expect(find.text('A-10 · DN 15'), findsOneWidget);
      await tap(t, find.byType(CloseButton).last);
      await query('DN 32 medium CW');
      expect(find.text('Nieustalone kierunki · 1'), findsOneWidget);
      await tap(t, k('pid-arrow-row-0'));
      expect(
          t.widget<PidPartLocation>(find.byType(PidPartLocation)).region.center,
          const Offset(570, 365));
      await tap(t,
          k(testCase == 'keep' ? 'pid-flow-unreadable' : 'pid-flow-forward'));
      if (testCase == 'account') {
        await t.runAsync(
            () async => AccountService.instance.signIn('other', 'fixture'));
        await t.pumpAndSettle();
        expect(find.byType(PidPartLocation), findsNothing);
        expect(find.textContaining('CW'), findsNothing);
        expect(find.byType(PidSheetArrows), findsNothing);
        await t.runAsync(() async => AccountService.instance.signOut());
        await t.pumpAndSettle();
        return;
      }
      if (testCase == 'stale') {
        await PidStore.edit(id, sheet.traces.reversed.toList(), owner);
        await tap(t, k('pid-flow-commit'));
        expect(k('pid-flow-failed'), findsOneWidget);
        expect((await PidStore.get(id, owner))!.drawing.traces.first.x1,
            sheet.traces.last.x1);
        return;
      }
      await tap(t, k('pid-flow-commit'));
      expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
          'DN 32 medium CW');
      final updated = (await PidStore.get(id, owner))!.drawing;
      expect(updated.displayImage, sheet.displayImage);
      for (final (i, p) in sheet.traces.indexed) {
        final actual = updated.traces[i];
        if (identical(p, point) && testCase != 'keep') {
          expect(actual.info.flowMark!.forward, isTrue);
          expect(actual.info.flowMark!.source, PidFlowSource.user);
          expect(actual.info.flowMark!.evidence, p.info.flowMark!.evidence);
          expect(PidWorkLog.partKey(actual), target);
        } else {
          expect(actual.toJson(), p.toJson());
        }
      }
      expect((await log.read())[target]!.state, PidWorkState.started);
      if (testCase == 'keep') {
        expect(find.text('Nieustalone kierunki · 1'), findsOneWidget);
        return;
      }
      expect(find.textContaining('Pokaż pozostałe · 2'), findsOneWidget);
      await tap(t, k('pid-arrows-clear'));
      expect(find.text('Nieustalone kierunki · 2'), findsOneWidget);
      if (testCase == 'finish') {
        for (var i = 0; i < 2; i++) {
          await tap(t, k('pid-arrow-row-0'));
          await tap(t, k('pid-flow-forward'));
          await tap(t, k('pid-flow-commit'));
        }
        expect(find.textContaining('Nie ma więcej strzałek'), findsOneWidget);
        await tap(t, find.text('Wróć do zdjęcia'));
        expect(k('pid-sheet-arrows'), findsNothing);
        return;
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await open();
      expect(find.text('Nieustalone kierunki · 2'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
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
      expect('Kierunek nieustalony'.allMatches(csv), hasLength(2));
      expect('w prawo'.allMatches(csv), hasLength(1));
      expect(csv, isNot(contains('private')));
      expect(csv, contains('CW'));
      expect(csv, contains('Q10'));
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
