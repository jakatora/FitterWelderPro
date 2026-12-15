import 'package:image/image.dart' as img;
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_dexpi.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_mesh.dart';
import 'package:cut_list_app/features/pid_model/pid_location.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_path.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_path_view.dart';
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
    final bytes = img.encodePng(img.Image(width: 300, height: 225));
    final sheet = PidDrawing(300, 225, bytes, [
      section(0, flow: const PidPipeFlowMark(.5, true, PidFlowSource.drawing)),
      const PipeTrace(
          4,
          105,
          20,
          105,
          TraceInk.symbol,
          PidInfo(
              kind: PidKind.valve,
              tag: 'V-27',
              route: 'A-10',
              source: PidSource.reviewed,
              dn: '15')),
      section(1, fluid: 'Q11'),
      section(2, fluid: 'Q11', dn: '150'),
      section(3, conflict: true, fluid: 'Q12'),
      const PipeTrace(
          190,
          185,
          210,
          185,
          TraceInk.symbol,
          PidInfo(
              kind: PidKind.nozzle,
              tag: 'N6',
              route: 'Q11 47127',
              dn: '15',
              source: PidSource.reviewed)),
    ]);
    await PidStore.put(PidProject('QA-path', 'Linie QA', sheet, [], 'photo'),
        await LocalRecordOwner.capture());
  });
  tearDownAll(() async {
    await guestDatabase.close();
    await databaseFactory.setDatabasesPath(oldPath);
    folder.deleteSync(recursive: true);
  });

  test('one route keeps only compatible connected strokes, in either direction',
      () {
    final a = section(0), b = section(1), c = section(2), distant = section(5);
    for (final start in [a, b, c]) {
      final result = PidPhotoPath.trace(start, [distant, c, b, a]);
      expect(result.strokes, unorderedEquals([a, b, c]));
      expect(result.ends, hasLength(2));
      expect(result.ends.every((e) => !e.junction), isTrue);
      for (final end in result.ends) {
        expect(result.to(end).first, same(start));
        expect(result.to(end).last, same(end.last));
      }
    }
  });

  test('BG 27.04 keeps the DN 32 run to 27.04.38 apart from the DN 15 takeoff',
      () {
    final sheet =
        jsonDecode(File('assets/pid/reviewed_bg27.json').readAsStringSync())
            as Map;
    final parts =
        (sheet['parts'] as List).cast<Map>().map(PipeTrace.read).toList();
    final valve = parts.singleWhere((t) => t.info.tag == '27.04.38');
    final pipe = parts.singleWhere((t) =>
        t.info.kind == PidKind.pipe && t.x2 == valve.x1 && t.y2 == valve.y1);
    final path = PidPhotoPath.trace(pipe, parts);
    expect(path.ends.singleWhere((e) => e.component != null).component,
        same(valve));
    expect(path.strokes.map((t) => t.info.dn), everyElement('32'));
    final crossing = path.ends.singleWhere((e) => e.junction);
    expect(crossing.reason, PidPathBreak.crossing);
    expect(
        crossing.nearby.map((t) => t.info.dn), unorderedEquals(['15', '32']));
    expect(path.strokes.every((t) => t.info.pipeFluidCode.isEmpty), isTrue);
  });

  test('a change or a gap ends the highlight without inventing a branch', () {
    final first = section(0);
    for (final pair in [
      (section(1, fluid: 'Q11'), PidPathBreak.fluid),
      (section(1, dn: '150'), PidPathBreak.diameter),
      (section(1, route: 'B-77'), PidPathBreak.route),
      (section(1, conflict: true), PidPathBreak.conflict),
      (section(1, fluid: ''), PidPathBreak.missing),
      (section(1, route: ''), PidPathBreak.missing),
      (section(1, dn: ''), PidPathBreak.missing),
      (section(1, source: PidSource.candidate), PidPathBreak.review)
    ]) {
      final both = [first, pair.$1];
      for (final start in both) {
        final result = PidPhotoPath.trace(start, both.reversed.toList());
        expect(result.strokes, [start]);
        expect(result.ends.singleWhere((e) => e.junction).reason, pair.$2);
      }
    }
    final chain = [
      first,
      section(1, route: '', dn: '', fluid: ''),
      section(2, route: 'B-77', dn: '80', fluid: 'Q11')
    ];
    for (final start in chain) {
      expect(PidPhotoPath.trace(start, chain).strokes, [start]);
    }
  });

  test(
      'a crossing does not connect through a mere intersection or duplicate stroke',
      () {
    final start = section(0);
    final crossing = PipeTrace(40, 0, 40, 200, TraceInk.red, start.info);
    final same = section(0);
    expect(PidPhotoPath.trace(start, [start, crossing, same]).strokes, [start]);
    expect(PidPhotoPath.trace(crossing, [start, crossing, same]).strokes,
        [crossing]);
  });

  test('a shared number, local id or unverified arm cannot prove a tee', () {
    final a = section(0), b = section(1);
    PipeTrace vertical(PidInfo info) =>
        PipeTrace(80, 105, 80, 45, TraceInk.red, info);
    for (final arm in [
      vertical(a.info),
      vertical(section(2, route: '').info),
      vertical(section(2, route: 'B', source: PidSource.candidate).info),
      vertical(const PidInfo(
          route: 'Z9', localRoute: true, source: PidSource.reviewed)),
      vertical(section(2, dn: '60').info),
    ]) {
      for (final parts in [
        [a, b, arm],
        [arm, b, a]
      ]) {
        for (final start in parts) {
          final path = PidPhotoPath.trace(start, parts);
          expect(path.strokes, [start]);
          final end = path.ends.singleWhere((e) => e.junction);
          expect(end.reason, PidPathBreak.crossing);
          expect(end.nearby, unorderedEquals(parts.where((t) => t != start)));
        }
      }
    }
    final turn = [a, vertical(a.info), section(1, route: 'B')];
    expect(PidPhotoPath.trace(a, turn).strokes, [a]);
  });

  test('a checked, distinct crossing keeps each straight route separate', () {
    final a = section(0), b = section(1);
    final info = section(2, route: 'B').info;
    final c = PipeTrace(80, 45, 80, 105, TraceInk.red, info);
    final d = PipeTrace(80, 105, 80, 165, TraceInk.red, info);
    final parts = [d, b, c, a];
    for (final line in [
      [a, b],
      [c, d]
    ]) {
      for (final start in line) {
        expect(PidPhotoPath.trace(start, parts).strokes, unorderedEquals(line));
      }
    }
  });

  test('arrows at elbows use physical tips and ignore suggestions', () {
    for (final forwards in [true, false]) {
      final a =
          section(0, flow: PidPipeFlowMark(.3, forwards, PidFlowSource.user));
      for (final reversed in [true, false]) {
        for (final source in PidFlowSource.values) {
          for (final direction in [true, false]) {
            final mark = PidPipeFlowMark(.8, direction, source);
            final info = section(1, flow: mark).info;
            final b = reversed
                ? PipeTrace(80, 50, 80, 105, TraceInk.red, info)
                : PipeTrace(80, 105, 80, 50, TraceInk.red, info);
            for (final start in [a, b]) {
              final path = PidPhotoPath.trace(start, [a, b]);
              if (mark.visible && (forwards == direction) == reversed) {
                expect(path.strokes, [start]);
                expect(path.ends.singleWhere((e) => e.junction).reason,
                    PidPathBreak.arrows);
              } else {
                expect(path.strokes, unorderedEquals([a, b]));
              }
            }
          }
        }
      }
    }
  });

  test(
      'a matched XML record survives serialization, uncertain matches stay blank',
      () {
    final rows = readDexpiPipeLabels(
        File('test/fixtures/dexpi_c01/C01V04-VER.EX01.xml').readAsBytesSync());
    const raw = PipeTrace(
        10,
        52,
        260,
        52,
        TraceInk.olive,
        PidInfo(
            tag: 'MNc 47125',
            route: 'MNc 47125',
            original: 'MNc47125 75HB13 50',
            evidence: Rect.fromLTWH(35, 35, 110, 8)));
    final record = matchDexpiPipes([raw], rows, 'C01.xml')[0]!;
    expect(record.pipeFluidCode, 'MNc');
    expect(PidInfo.read(record.toJson()).pipeFluidCode, 'MNc');
    for (final overrides in [
      {'dnOrigin': 'conflict'},
      {'routeConflict': true},
      {'source': 'candidate', 'dnOrigin': ''},
      {'pipeReference': null},
    ]) {
      expect(PidInfo.read({...record.toJson(), ...overrides}).pipeFluidCode,
          isEmpty);
    }
  });

  test('a verified valve ends the path, a mismatched one cannot be opened', () {
    final pipe = section(0);
    for (final dn in ['15', '32']) {
      final valve = PipeTrace(
          80,
          105,
          95,
          105,
          TraceInk.symbol,
          PidInfo(
              kind: PidKind.valve,
              tag: 'V-2',
              route: 'A-10',
              source: PidSource.reviewed,
              dn: dn));
      final result = PidPhotoPath.trace(pipe, [pipe, valve, section(1)]);
      expect(result.strokes, [pipe]);
      final end = result.ends.singleWhere((e) => e.position.dx == 80);
      if (dn == '15') {
        expect(end.component, same(valve));
      } else {
        expect(end.component, isNull);
        expect(end.reason, PidPathBreak.diameter);
      }
    }
  });

  testWidgets(
      'comparison and close-up follow each quarter turn without leaking disputed labels',
      (t) async {
    final a = section(0);
    final sheet = PidDrawing(
        300, 225, img.encodePng(img.Image(width: 300, height: 225)), [
      a,
      section(1, fluid: 'Q11', dn: '50'),
      PipeTrace(
          80,
          105,
          80,
          40,
          TraceInk.red,
          section(2, route: 'BAD-17', dn: '80', fluid: 'W2', conflict: true)
              .info),
    ]);
    for (final (turns, label)
        in ['z prawej', 'na dole', 'z lewej', 'u góry'].indexed) {
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              home: PidPhotoPathView(
                  key: ValueKey(turns),
                  drawing: sheet,
                  initial: a,
                  parts: sheet.traces,
                  industry: PidIndustry.general,
                  radius: 1,
                  bores: PidBoreScale.schematic,
                  turns: turns,
                  allowModel: false))));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('photo-path-end-1')));
      await t.pumpAndSettle();
      expect(find.text('$label · A-10 · DN 50 · medium Q11'), findsOneWidget);
      for (final s in ['BAD-17', 'DN 80', 'W2']) {
        expect(find.textContaining(s), findsNothing);
      }
      final inspect = find.byKey(const ValueKey('photo-path-inspect'));
      await t.ensureVisible(inspect);
      await t.tap(inspect);
      await t.pumpAndSettle();
      expect(
          t.widget<PidPartLocation>(find.byType(PidPartLocation)).turns, turns);
      final viewer = find.byKey(const ValueKey('location-view'));
      final transform =
          t.widget<InteractiveViewer>(viewer).transformationController!.value;
      expect(transform.getMaxScaleOnAxis(), closeTo(225 / 72, .001));
      final image = t.renderObject<RenderBox>(
          find.descendant(of: viewer, matching: find.byType(Image)));
      final point = image.localToGlobal(
          Offset(image.size.width * 80 / 300, image.size.height * 105 / 225));
      expect((point - t.getCenter(viewer)).distance, lessThan(.01));
      await t.tap(find.byType(CloseButton).last);
      await t.pumpAndSettle();
    }
  });

  testWidgets(
      'open saved photo, filter exact fluid and DN, follow a pipe, compare its ends and return',
      (t) async {
    t.view.physicalSize = const Size(720, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.text('Linie QA'));
    expect(find.byType(PidPhotoReader), findsOneWidget);
    await tap(find.byKey(const ValueKey('pid-photo-search')));
    for (final item in [
      ('fluid Q1', 0),
      ('medium Q12', 0),
      ('medium Q11 DN15', 1),
      ('Q11', 2),
      ('medium Q10', 1)
    ]) {
      await t.enterText(find.byType(TextField), item.$1);
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(item.$2), reason: item.$1);
    }
    await tap(find.byType(ListTile));
    expect(find.text('Kod medium · Q10 (DEXPI)'), findsOneWidget);
    await tap(find.byKey(const ValueKey('pid-reader-trace')));
    expect(find.byType(PidPhotoPathView), findsOneWidget);
    expect(find.byKey(const ValueKey('photo-path-mode')), findsNothing);
    expect(find.textContaining('Odcinki rur · 1'), findsOneWidget);
    expect(find.textContaining('Różne kody medium'), findsOneWidget);
    expect(find.textContaining('Strzałka od tego punktu'), findsOneWidget);
    await tap(find.byKey(const ValueKey('photo-path-end-1')));
    expect(find.text('z prawej · A-10 · DN 15 · medium Q11'), findsOneWidget);
    t.view.physicalSize = const Size(320, 710);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpAndSettle();
    await tap(find.byKey(const ValueKey('photo-path-inspect')));
    final zoom = t
        .widget<InteractiveViewer>(find.byKey(const ValueKey('location-view')));
    expect(zoom.transformationController!.value.getMaxScaleOnAxis(),
        greaterThan(1));
    await tap(find.descendant(
        of: find.byType(PidPartLocation), matching: find.byType(CloseButton)));
    expect(find.byType(PidPartLocation), findsNothing);
    t.view.physicalSize = const Size(720, 1200);
    t.platformDispatcher.clearTextScaleFactorTestValue();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('photo-path-compare')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo-path-open-part')), findsNothing);
    await tap(find.byType(CloseButton).first);
    expect(find.byType(PidPhotoPathView), findsNothing);
    expect(find.text('Kod medium · Q10 (DEXPI)'), findsOneWidget);
    await tap(find.byKey(const ValueKey('pid-reader-trace')));
    await tap(find.byKey(const ValueKey('photo-path-end-0')));
    await tap(find.byKey(const ValueKey('photo-path-open-part')));
    expect(
        find.widgetWithText(AlertDialog, 'Zawór V-27 DN 15'), findsOneWidget);
    Navigator.of(t.element(find.byType(AlertDialog))).pop();
    await t.pumpAndSettle();
    await tap(find.byKey(const ValueKey('pid-reader-trace')));
    await tap(find.byKey(const ValueKey('photo-path-end-0')));
    expect(find.byKey(const ValueKey('photo-path-open-part')), findsOneWidget);
    await t.runAsync(
        () => AccountService.instance.signIn('other', 'fixture-password'));
    await t.pumpAndSettle();
    expect(find.byType(PidPhotoPathView), findsNothing);
    expect(find.byKey(const ValueKey('photo-path-open-part')), findsNothing);
    expect(find.textContaining('V-27'), findsNothing);
    expect(find.textContaining('Q10'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsWidgets);
  });
}

PipeTrace section(int n,
    {String fluid = 'Q10',
    String dn = '15',
    String route = 'A-10',
    PidSource source = PidSource.reviewed,
    bool conflict = false,
    PidPipeFlowMark? flow}) {
  final x = 20.0 + n * 60;
  return PipeTrace(
      x,
      105,
      x + 60,
      105,
      TraceInk.red,
      PidInfo(
          route: route,
          dn: dn,
          source: source,
          dnOrigin: 'dexpi',
          routeConflict: conflict,
          flowMark: flow,
          pipeReference:
              PidPipeReference('test.xml', 'seg-$n', route, '', fluid)));
}
