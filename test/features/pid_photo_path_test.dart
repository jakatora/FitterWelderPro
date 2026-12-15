import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_dexpi.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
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
    final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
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
