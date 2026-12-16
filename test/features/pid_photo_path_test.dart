import 'package:image/image.dart' as img;
import 'package:cut_list_app/theme/app_theme.dart';
import '../support/workshop_fonts.dart';
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_dexpi.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_mesh.dart';
import 'package:cut_list_app/features/pid_model/pid_location.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_path.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_verification.dart';
import 'package:cut_list_app/features/pid_model/pid_connection_view.dart'
    show PidConnectionMap;
import 'package:cut_list_app/features/pid_model/pid_photo_path_view.dart';
import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_direction_view.dart';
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

  test(
      'opposing arrows isolate the unmarked interval regardless of where tracing starts',
      () {
    for (final forward in [true, false]) {
      for (final count in [1, 2, 9]) {
        final a = section(0,
            flow: PidPipeFlowMark(.2, forward, PidFlowSource.drawing));
        final gap = [for (var i = 1; i <= count; i++) section(i)];
        final b = section(count + 1,
            flow: PidPipeFlowMark(.8, !forward, PidFlowSource.user));
        final parts = [a, ...gap, b];
        for (final order in [parts, parts.reversed.toList()]) {
          for (final start in parts) {
            final result = PidPhotoPath.trace(start, order);
            final inside = gap.contains(start);
            expect(result.strokes, unorderedEquals(inside ? gap : [start]));
            expect(result.ends, hasLength(2));
            expect(
                result.ends.where((end) => end.reason == PidPathBreak.arrows),
                hasLength(inside ? 2 : 1));
            expect(result.parent.keys, unorderedEquals(result.strokes));
            for (final end in result.ends) {
              expect(result.to(end).first, same(start));
              expect(result.to(end).last, same(end.last));
            }
          }
        }
        expect(gap.map((p) => p.info.flowMark), everyElement(isNull));
      }
    }
  });

  test(
      'bends and reversed coordinates compare the physical arrows, not the paper axes',
      () {
    for (final source in PidFlowSource.values) {
      for (final reverse in [true, false]) {
        final a = section(0,
            flow: const PidPipeFlowMark(.3, true, PidFlowSource.drawing));
        final gap = PipeTrace(
            80,
            45,
            80,
            105,
            TraceInk.red,
            section(1,
                    flow: const PidPipeFlowMark(
                        .4, true, PidFlowSource.suggestion))
                .info);
        final b = PipeTrace(20, 45, 80, 45, TraceInk.red,
            section(2, flow: PidPipeFlowMark(.6, reverse, source)).info);
        final parts = [a, gap, b];
        final conflict = reverse && b.info.flowMark!.visible;
        for (final start in parts) {
          final result = PidPhotoPath.trace(start, parts);
          expect(result.strokes, unorderedEquals(conflict ? [start] : parts));
          expect(result.ends.any((e) => e.reason == PidPathBreak.arrows),
              conflict);
        }
      }
    }
  });

  test('a change of medium breaks the route before the far arrow', () {
    final a = section(0,
        flow: const PidPipeFlowMark(.5, true, PidFlowSource.drawing));
    final b = section(1);
    final c = section(2,
        fluid: 'Q11',
        flow: const PidPipeFlowMark(.5, false, PidFlowSource.user));
    final path = PidPhotoPath.trace(b, [c, b, a]);
    expect(path.strokes, unorderedEquals([a, b]));
    expect(path.ends.singleWhere((e) => e.junction).reason, PidPathBreak.fluid);
  });

  test('opposing marks on a closed loop cannot imply one circular flow', () {
    final top = section(0,
        flow: const PidPipeFlowMark(.5, true, PidFlowSource.drawing));
    final right = PipeTrace(80, 105, 80, 165, TraceInk.red, section(1).info);
    final bottom = PipeTrace(20, 165, 80, 165, TraceInk.red, top.info);
    final left = PipeTrace(20, 165, 20, 105, TraceInk.red, section(2).info);
    final loop = [top, right, bottom, left];
    for (final start in loop) {
      final path = PidPhotoPath.trace(start, loop);
      expect(path.strokes, [start]);
      expect(path.ends, hasLength(2));
      expect(path.ends.map((e) => e.reason), everyElement(PidPathBreak.arrows));
    }
  });

  test('checked crossing retains its other line and never borrows its arrows',
      () {
    final a = section(0,
        flow: const PidPipeFlowMark(.3, true, PidFlowSource.drawing));
    final gap = section(1);
    final b =
        section(2, flow: const PidPipeFlowMark(.6, false, PidFlowSource.user));
    final info = section(3,
            route: 'B',
            flow: const PidPipeFlowMark(.3, true, PidFlowSource.drawing))
        .info;
    final c = PipeTrace(80, 45, 80, 105, TraceInk.red, info);
    final d = PipeTrace(80, 105, 80, 165, TraceInk.red, info);
    final parts = [a, b, gap, c, d];
    for (final start in [a, gap, b]) {
      final path = PidPhotoPath.trace(start, parts);
      expect(path.strokes, [start]);
      for (final end
          in path.ends.where((e) => e.reason == PidPathBreak.arrows)) {
        expect(end.disputed, unorderedEquals([a, b]));
        expect(end.nearby, isNot(contains(c)));
        expect(end.nearby, isNot(contains(d)));
      }
    }
    for (final start in [c, d]) {
      final path = PidPhotoPath.trace(start, parts);
      expect(path.strokes, unorderedEquals([c, d]));
      expect(path.ends.every((e) => e.disputed.isEmpty), isTrue);
    }
  });

  test('a single arrow on a loop does not imply a conflict or a second arrow',
      () {
    final top = section(0,
        flow: const PidPipeFlowMark(.5, true, PidFlowSource.drawing));
    final right = PipeTrace(80, 105, 80, 165, TraceInk.red, section(1).info);
    final bottom = PipeTrace(20, 165, 80, 165, TraceInk.red, section(2).info);
    final left = PipeTrace(20, 165, 20, 105, TraceInk.red, section(3).info);
    final loop = [top, left, right, bottom];
    for (final start in loop) {
      final path = PidPhotoPath.trace(start, loop);
      expect(path.strokes, unorderedEquals(loop));
      expect(path.ends, isEmpty);
      expect(path.strokes.where((p) => p.info.flowMark != null), [top]);
    }
  });

  testWidgets(
      'compare both actual arrow locations across a gap in four sheet orientations',
      (t) async {
    final a = section(0,
        flow: const PidPipeFlowMark(.3, true, PidFlowSource.drawing,
            evidence: Rect.fromLTWH(34, 99, 10, 12)));
    final b =
        section(2, flow: const PidPipeFlowMark(.6, false, PidFlowSource.user));
    final gap = section(1);
    final sheet = PidDrawing(300, 225,
        img.encodePng(img.Image(width: 300, height: 225)), [a, gap, b]);
    final before = sheet.traces.map((s) => s.info.toJson()).toList();
    Future<void> tap(String key) async {
      final f = find.byKey(ValueKey(key));
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    const directions = ['w prawo', 'w dół', 'w lewo', 'w górę'];
    PidPipeFlowMark? recorded;
    PipeTrace? chosen;
    for (var turns = 0; turns < 4; turns++) {
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              home: PidPhotoPathView(
                  key: ValueKey(turns),
                  drawing: sheet,
                  initial: gap,
                  parts: sheet.traces,
                  saveArrow: (pipe, mark) async {
                    chosen = pipe;
                    recorded = mark;
                    return true;
                  },
                  industry: PidIndustry.general,
                  radius: 1,
                  bores: PidBoreScale.schematic,
                  turns: turns,
                  allowModel: false))));
      await t.pumpAndSettle();
      expect(find.text('Sprzeczne kierunki przepływu'), findsNWidgets(2));
      // A user can arrive from a zoomed-in view of the selected pipe.
      // Its transform must not be inherited by the wider comparison.
      final viewer = find.byType(InteractiveViewer);
      final center = t.getCenter(viewer);
      final left =
          await t.startGesture(center - const Offset(14, 0), pointer: 5);
      final right =
          await t.startGesture(center + const Offset(14, 0), pointer: 6);
      for (var n = 0; n < 6; n++) {
        await left.moveBy(const Offset(-8, 0));
        await right.moveBy(const Offset(8, 0));
        await t.pump(const Duration(milliseconds: 30));
      }
      await left.up();
      await right.up();
      await t.pumpAndSettle();
      await tap('photo-path-dispute');
      expect(find.text('A').hitTestable(), findsOneWidget);
      expect(find.text('B').hitTestable(), findsOneWidget);
      final map = t.widget<PidConnectionMap>(find.byType(PidConnectionMap));
      expect(map.strokes, [gap]);
      expect(map.frame.contains(const Offset(39, 105)), isTrue);
      expect(map.frame.contains(const Offset(176, 105)), isTrue);
      await t.tap(find.text('A'));
      await t.pumpAndSettle();
      expect(
          t.widget<PidPartLocation>(find.byType(PidPartLocation)).region.center,
          const Offset(39, 105));
      await t.tap(find.byType(CloseButton).last);
      await t.pumpAndSettle();
      expect(find.text('A · ${directions[turns]}'), findsOneWidget);
      expect(find.text('B · ${directions[(turns + 2) % 4]}'), findsOneWidget);
      expect(find.text('Odczyt z rysunku'), findsOneWidget);
      expect(find.text('Wpis użytkownika'), findsOneWidget);
      for (final i in [1, 2]) {
        await tap('photo-path-arrow-$i');
        final location =
            t.widget<PidPartLocation>(find.byType(PidPartLocation));
        expect(location.turns, turns);
        expect(location.region.center,
            i == 1 ? const Offset(39, 105) : const Offset(176, 105));
        expect(location.zoomOnOpen, isTrue);
        final forward = i == 2;
        await tap(forward ? 'pid-flow-forward' : 'pid-flow-backward');
        expect(
            find.text(
                'Zapisz · ${directions[(turns + (forward ? 0 : 2)) % 4]}'),
            findsOneWidget);
        await tap('pid-flow-commit');
        expect(identical(chosen, i == 1 ? a : b), isTrue);
        expect(recorded!.forward, forward);
        expect(recorded!.source, PidFlowSource.user);
        expect(recorded!.fraction, i == 1 ? .3 : .6);
        await t.pumpAndSettle();
        expect(find.text('Porównaj kierunki'), findsOneWidget);
      }
      await tap('photo-path-back-ends');
      expect(find.text('A'), findsNothing);
      expect(find.byKey(const Key('photo-path-compare')), findsNothing);
      await tap('photo-path-end-1');
      expect(find.text('A · ${directions[(turns + 2) % 4]}'), findsOneWidget);
    }
    expect(sheet.traces.map((s) => s.info.toJson()).toList(), before);
  });

  test(
      'editing DN and fluid on one span cannot override a flow conflict on reopening',
      () async {
    const id = 'arrow-reopen';
    final owner = await LocalRecordOwner.capture();
    final bytes = img.encodePng(img.Image(width: 300, height: 225));
    PipeTrace pipe(int n, PidInfo info) {
      final s = section(n);
      return PipeTrace(s.x1, s.y1, s.x2, s.y2, s.ink, info);
    }

    final parts = [
      for (final n in [0, 1, 2])
        pipe(
            n,
            verifyPhotoPipe(
                PidInfo(
                    flowMark: n == 1
                        ? null
                        : PidPipeFlowMark(.5, n == 0, PidFlowSource.drawing)),
                'A-10',
                n == 1 ? '50' : '15',
                'Q10')!),
    ];
    await PidStore.put(
        PidProject(
            id, 'QA flow', PidDrawing(300, 225, bytes, parts), [], 'photo'),
        owner);
    Future<List<PipeTrace>> reopen() async {
      final drawing = (await PidStore.get(id, owner))!.drawing;
      expect(drawing.preview, bytes);
      return drawing.traces;
    }

    final previous = await reopen();
    for (final (dn, code, reason) in [
      ('50', 'Q10', PidPathBreak.diameter),
      ('15', '', PidPathBreak.missing),
      ('15', 'Q11', PidPathBreak.fluid),
      ('15', 'Q10', PidPathBreak.arrows),
    ]) {
      final before = await reopen();
      final after = [...before]..[1] =
          pipe(1, verifyPhotoPipe(before[1].info, 'A-10', dn, code)!);
      expect(await PidStore.applyReference(id, before, after, owner), isTrue);
      final read = await reopen();
      expect(read[1].info.flowMark, isNull);
      for (final i in [0, 2]) {
        expect(read[i].toJson(), previous[i].toJson());
      }
      for (final start in read) {
        final p = PidPhotoPath.trace(start, read);
        expect(p.strokes, [start]);
        final stops = p.ends.where((e) => e.junction);
        expect(stops, hasLength(start == read[1] ? 2 : 1));
        expect(stops.map((end) => end.reason), everyElement(reason));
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

  testWidgets('on a small phone inspect a suggested arrow before committing it', (t) async {
    await t.runAsync(loadWorkshopFonts);
    const pipe = PipeTrace(404, 563, 688, 564, TraceInk.red,
        PidInfo(route: 'L-4', localRoute: true, dn: '40'));
    final sheet = PidDrawing(768, 1024, img.encodePng(img.Image(width: 768, height: 1024)), [pipe]);
    Rect? frame;
    t.view.physicalSize = const Size(320, 690);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.5)),
                child: child!),
            home: PidPipeDirectionView(
              pipe: pipe, drawing: sheet,
              crop: (r, w, h) {
                frame = r;
                return SizedBox(width: w, height: h);
              },
              suggest: () async => const PidPipeFlowMark(.53, false, PidFlowSource.suggestion,
                  evidence: Rect.fromLTRB(541, 551, 567, 577)),
            ))));
    await t.pumpAndSettle();
    final findArrow = find.text('Znajdź strzałkę na rurze').hitTestable();
    expect(findArrow, findsOneWidget);
    await t.tap(findArrow);
    await t.pumpAndSettle();
    expect(find.textContaining('w lewo').hitTestable(), findsOneWidget);
    expect(frame!.contains(const Offset(554, 564)), isTrue);
    expect(frame!.width, lessThan(90));
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await t.tap(find.text('W lewo'));
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
  });

  testWidgets('a split stroke keeps the complete adjacent arrowhead in view', (t) async {
    const branch = PipeTrace(677, 576, 677, 652, TraceInk.ochre);
    final sheet = PidDrawing(768, 1024, img.encodePng(img.Image(width: 768, height: 1024)), [branch]);
    Rect? frame;
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: PidPipeDirectionView(
          pipe: branch, drawing: sheet,
          crop: (r, w, h) {
            frame = r;
            return SizedBox(width: w, height: h);
          },
          suggest: () async => null,
        ))));
    await t.pumpAndSettle();
    expect(find.text('W dół').hitTestable(), findsOneWidget);
    expect(frame!.contains(const Offset(677, 683)), isTrue);
    expect(frame!.contains(const Offset(663, 659)), isTrue);
    expect(find.text('Zapisz na odcinku').hitTestable(), findsOneWidget);
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
  });

  for (final mode in ['save', 'stale', 'cancel']) {
    testWidgets('direction directly from the selected photo pipe · $mode', (t) async {
      final owner = await LocalRecordOwner.capture();
      final a = section(0), b = section(1);
      final sheet = PidDrawing(300, 225, img.encodePng(img.Image(width: 300, height: 225)), [a, b]);
      final id = 'arrow-card-$mode';
      addTearDown(() async {
        await guestDatabase.delete('drawings', where: 'id=?', whereArgs: [id]);
      });
      await PidStore.put(PidProject(id, id, sheet, [], 'photo'), owner);
      t.view.physicalSize = const Size(670, 1050);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Future<void> tap(Finder f) async {
        await Scrollable.ensureVisible(t.element(f), alignment: .5);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: const MaterialApp(home: PidModelPage())));
      await t.pumpAndSettle();
      await tap(find.text(id));
      await tap(find.byKey(const Key('pid-photo-search')));
      await t.enterText(find.byType(TextField), 'medium Q10');
      await t.pumpAndSettle();
      await tap(find.byType(ListTile).first);
      await tap(find.byKey(const Key('pid-reader-direction')));
      expect(find.byType(PidPipeDirectionView), findsOneWidget);
      await tap(find.text('W lewo'));
      if (mode == 'stale') {
        await PidStore.edit(id, [a, section(1, dn: '32')], owner);
      }
      await tap(mode == 'cancel' ? find.byType(CloseButton).last : find.text('Zapisz na odcinku'));
      final result = (await PidStore.get(id, owner))!.drawing;
      expect(result.displayImage, sheet.displayImage);
      expect(find.byType(AlertDialog), findsNothing);
      expect(result.traces.last.info.flowMark, isNull);
      if (mode == 'save') {
        expect(result.traces.first.info.flowMark!.forward, isFalse);
        expect(result.traces.first.info.flowMark!.source, PidFlowSource.user);
        expect(find.textContaining('Kierunek na arkuszu · w lewo'), findsOneWidget);
      } else {
        expect(result.traces.first.toJson(), a.toJson());
        if (mode == 'stale') expect(result.traces.last.info.dn, '32');
      }
    });
  }

  for (final mode in ['correct', 'unknown', 'stale', 'image']) {
    testWidgets('P&ID compare and save only arrow B · $mode', (t) async {
      final owner = await LocalRecordOwner.capture();
      final a = section(0,
          flow: const PidPipeFlowMark(.5, true, PidFlowSource.drawing));
      final b = section(2,
          flow: const PidPipeFlowMark(.6, false, PidFlowSource.user,
              evidence: Rect.fromLTWH(170, 99, 10, 12)));
      final sheet = PidDrawing(
          300,
          225,
          img.encodePng(img.Image(width: 300, height: 225)),
          [a, section(1), b]);
      final id = 'review-$mode';
      addTearDown(() async {
        await guestDatabase.delete('drawings', where: 'id=?', whereArgs: [id]);
      });
      await PidStore.put(PidProject(id, id, sheet, [], 'photo'), owner);
      t.view.physicalSize = const Size(720, 1150);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Future<void> tap(Finder f) async {
        expect(f, findsOneWidget);
        await Scrollable.ensureVisible(t.element(f), alignment: .5);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      Finder k(String key) => find.byKey(Key(key));
      Future<void> open() async {
        await t.pumpWidget(AppLanguageScope(
            controller: AppLanguageController(AppLanguage.pl),
            child: const MaterialApp(home: PidModelPage())));
        await t.pumpAndSettle();
        await tap(find.text(id));
        await tap(k('pid-photo-search'));
        await t.enterText(find.byType(TextField), 'medium Q10');
        await t.pumpAndSettle();
        await tap(find.byType(ListTile).first);
        await tap(k('pid-reader-trace'));
      }

      await open();
      await tap(k('photo-path-dispute'));
      await tap(k('photo-path-arrow-2'));
      expect(k('pid-flow-commit'), findsOneWidget);
      expect(t.widget<FilledButton>(k('pid-flow-commit')).onPressed, isNull);
      await tap(k('pid-flow-forward'));
      await tap(find.byType(CloseButton).last);
      expect(k('photo-path-dispute'), findsOneWidget);
      expect(
          (await PidStore.get(id, owner))!
              .drawing
              .traces
              .last
              .info
              .flowMark!
              .forward,
          isFalse);
      await tap(k('photo-path-arrow-2'));
      if (mode == 'stale') {
        await PidStore.edit(id, [a, section(1, dn: '32'), b], owner);
      }
      if (mode == 'image') {
        await PidStore.put(
            PidProject(
                id,
                id,
                PidDrawing(300, 225, sheet.preview, sheet.traces,
                    img.encodePng(img.Image(width: 420, height: 315))),
                [],
                'photo'),
            owner);
      }
      final unknown = mode == 'unknown';
      await tap(k(unknown ? 'pid-flow-unreadable' : 'pid-flow-forward'));
      await tap(k('pid-flow-commit'));
      final result = (await PidStore.get(id, owner))!.drawing;
      expect(result.traces.first.toJson(), a.toJson());
      if (mode == 'stale' || mode == 'image') {
        expect(k('pid-flow-failed'), findsOneWidget);
        expect(result.traces.last.toJson(), b.toJson());
        if (mode == 'stale') expect(result.traces[1].info.dn, '32');
        if (mode == 'image') expect(result.detail, isNotNull);
        return;
      }
      expect(k('photo-path-dispute'), findsNothing);
      expect(find.textContaining('Odcinki rur · 3'), findsOneWidget);
      expect(result.traces[1].toJson(), sheet.traces[1].toJson());
      expect(result.displayImage, sheet.displayImage);
      final mark = result.traces.last.info.flowMark!;
      expect(mark.fraction, .6);
      expect(mark.evidence, b.info.flowMark!.evidence);
      expect(
          mark.source, unknown ? PidFlowSource.unreadable : PidFlowSource.user);
      expect(mark.visible, !unknown);
      if (!unknown) expect(mark.forward, isTrue);
      expect(result.traces.last.toJson()..remove('flowMark'),
          b.toJson()..remove('flowMark'));
      await tap(find.byType(CloseButton).last);
      expect(k('pid-reader-trace'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await open();
      expect(k('photo-path-dispute'), findsNothing);
      expect(
          find.textContaining('Strzałki · ${unknown ? 1 : 2}'), findsOneWidget);
      if (!unknown) {
        await tap(k('photo-path-manual-0'));
        await tap(k('pid-flow-unreadable'));
        await tap(k('pid-flow-commit'));
        expect(k('photo-path-unreadable-0'), findsOneWidget);
        await tap(find.byType(CloseButton).last);
        expect(k('pid-reader-trace'), findsOneWidget);
        await tap(find.text('Szczegóły'));
        await tap(k('pipe-local-direction'));
        await tap(find.text('W lewo'));
        await tap(find.text('Zapisz na odcinku'));
        final changed = (await PidStore.get(id, owner))!.drawing;
        expect(changed.traces.first.info.flowMark!.forward, isFalse);
        expect(changed.traces.last.info.flowMark!.source,
            PidFlowSource.unreadable);
        await tap(k('follow-photo-pipe'));
        await tap(k('photo-path-unreadable-0'));
        await tap(k('pid-flow-forward'));
        await tap(k('pid-flow-commit'));
        expect(k('photo-path-dispute'), findsOneWidget);
        await tap(find.byType(CloseButton).last);
        expect(k('pid-reader-trace'), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        await tap(find.text('Szczegóły'));
        await tap(k('pipe-local-direction'));
        await tap(find.text('Miejsce na całym arkuszu'));
        expect(k('location-view'), findsOneWidget);
        await t.runAsync(
            () => AccountService.instance.signIn('other', 'fixture-password'));
        await t.pumpAndSettle();
        expect(k('location-view'), findsNothing);
        expect(find.textContaining('Q10'), findsNothing);
        await t.runAsync(() => AccountService.instance.signOut());
        await t.pumpAndSettle();
      } else {
        await tap(k('photo-path-unreadable-0'));
        await tap(k('pid-flow-backward'));
        await tap(k('pid-flow-commit'));
        expect(k('photo-path-dispute'), findsOneWidget);
      }
    });
  }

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
