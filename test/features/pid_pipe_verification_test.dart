import 'package:image/image.dart' as img;
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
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
import 'package:cut_list_app/features/pid_model/pid_pipe_verification.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';

import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late String oldPath;
  late Database guestDatabase;
  late PidDrawing sheet;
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

    final pic = img.Image(width: 300, height: 225);
    img.fill(pic, color: img.ColorRgb8(246, 246, 242));
    final red = img.ColorRgb8(188, 53, 60);
    void line(int x, int y, int u, int v) =>
        img.drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: red, thickness: 2);
    line(20, 105, 140, 105);
    line(80, 40, 80, 105);
    line(42, 99, 51, 105);
    line(42, 111, 51, 105);
    img.drawString(pic, 'A-10',
        font: img.arial14, x: 22, y: 76, color: img.ColorRgb8(26, 35, 45));
    img.drawString(pic, 'B-17',
        font: img.arial14, x: 86, y: 40, color: img.ColorRgb8(26, 35, 45));
    const a = PipeTrace(
        20,
        105,
        80,
        105,
        TraceInk.red,
        PidInfo(
            route: 'A-10',
            tag: 'A-10',
            original: 'A-10',
            dn: '15',
            flowMark: PidPipeFlowMark(.5, true, PidFlowSource.drawing)));
    sheet = PidDrawing(300, 225, img.encodePng(pic), [
      a,
      section(1, fluid: 'Q11', dn: '50'),
      PipeTrace(80, 105, 80, 40, TraceInk.red,
          section(2, route: 'B-17', dn: '80', fluid: 'W2').info),
    ]);
    await PidStore.put(PidProject('QA-route', 'ISO 27', sheet, [], 'photo'),
        await LocalRecordOwner.capture());
  });
  tearDownAll(() async {
    await guestDatabase.close();
    await databaseFactory.setDatabasesPath(oldPath);
    folder.deleteSync(recursive: true);
  });

  test(
      'verify only a local line, preserve evidence and reject malformed fields',
      () {
    const a = PidInfo(
        route: 'L-1',
        localRoute: true,
        dnOrigin: 'conflict',
        routeConflict: true,
        from: 'N1',
        to: 'N9',
        original: 'raw',
        tag: 'PT-22',
        evidence: Rect.fromLTWH(50, 65, 21, 6));
    for (final value in [
      ('', '50', ''),
      ('A', '-3', 'Q'),
      ('A', '50000', ''),
      ('A', '50', '?'),
      ('A', '5.1', 'X')
    ]) {
      expect(verifyPhotoPipe(a, value.$1, value.$2, value.$3), isNull);
    }
    final edited = verifyPhotoPipe(a, ' A-10 ', '50', ' R717 ')!;
    expect(edited.needsReview, isFalse);
    expect(edited.localRoute, isFalse);
    expect(edited.original, 'raw');
    expect(edited.tag, 'PT-22');
    expect(edited.evidence, a.evidence);
    expect(edited.from, 'N1');
    expect(edited.to, 'N9');
    expect(edited.pipeFluidCode, 'R717');
    expect(edited.pipeReference, isNull);
    expect(verifyPhotoPipe(edited, 'A-10', '50', '')!.pipeFluidCode, isEmpty);
    for (final override in [
      {'route': 'A-17'},
      {'dn': '80'},
      {'source': 'candidate'},
      {'kind': 'valve'},
      {'routeConflict': true},
      {'dnOrigin': 'conflict'}
    ]) {
      expect(PidInfo.read({...edited.toJson(), ...override}).pipeFluidCode,
          isEmpty);
    }
    expect(verifyPhotoPipe(section(0).info, 'A-10', '15', 'Q99'), isNull);
    expect(
        verifyPhotoPipe(
            const PidInfo(source: PidSource.engineering), 'A', '50', 'Q'),
        isNull);
  });
  testWidgets(
      'verify a stroke, reopen by medium and DN, refuse stale data and stop after account change',
      (t) async {
    t.view.physicalSize = const Size(720, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final owner = await LocalRecordOwner.capture();
    Future<List<PipeTrace>> read() async =>
        (await PidStore.get('QA-route', owner))!.drawing.traces;
    Future<void> tap(Finder f) async {
      expect(f, findsOneWidget);
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Finder key(String k) => find.byKey(Key(k));
    Future<void> open(String query) async {
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: const MaterialApp(home: PidModelPage())));
      await t.pumpAndSettle();

      await tap(find.text('ISO 27'));
      await tap(key('pid-photo-search'));
      await t.enterText(find.byType(TextField), query);
      await t.pumpAndSettle();
      await tap(find.byType(ListTile));
    }

    await open('A-10 DN15');
    final before = await read();
    await tap(key('pid-reader-verify'));
    expect(key('pipe-check-legend'), findsNothing);
    await t.enterText(key('pipe-check-code'), 'F7');
    await tap(find.descendant(
        of: find.byType(PidPipeVerification),
        matching: find.byType(CloseButton)));
    expect((await read()).first.toJson(), before.first.toJson());
    await tap(key('pid-reader-verify'));
    await tap(find.descendant(
        of: find.byType(PidPipeVerification),
        matching: find.byType(CloseButton)));
    // Coordinates and tags can match even when a new photo was attached.
    final replacement = img.encodePng(img.Image(width: 300, height: 225));
    for (final column in ['image', 'detail']) {
      await tap(key('pid-reader-verify'));
      expect(key('pipe-check-error'), findsNothing);
      await t.enterText(key('pipe-check-code'), 'CW');
      await guestDatabase.update('drawings', {column: replacement},
          where: 'id=?', whereArgs: ['QA-route']);
      await tap(key('pipe-check-save'));
      expect(key('pipe-check-error'), findsOneWidget, reason: column);
      expect((await read()).first.toJson(), before.first.toJson());
      expect(find.text('CW'), findsOneWidget);
      for (final id in [
        'pipe-check-line',
        'pipe-check-dn',
        'pipe-check-code'
      ]) {
        final field = t.widget<TextField>(
            find.descendant(of: key(id), matching: find.byType(TextField)));
        expect(field.readOnly, isTrue);
        expect(field.enabled, isNot(false));
      }
      expect(key('pipe-check-save'), findsNothing);
      await guestDatabase.update(
          'drawings', {column: column == 'image' ? sheet.preview : null},
          where: 'id=?', whereArgs: ['QA-route']);
      await tap(key('pipe-check-dismiss'));
    }
    await tap(key('pid-reader-verify'));
    await t.enterText(key('pipe-check-code'), 'CW');
    expect(key('pipe-check-error'), findsNothing);
    await PidStore.savePhoto('QA-route', null, sheet.preview, owner);
    await tap(key('pipe-check-save'));
    expect(key('pipe-check-error'), findsOneWidget);
    expect((await read()).first.toJson(), before.first.toJson());
    await tap(find.descendant(
        of: find.byType(PidPipeVerification),
        matching: find.byType(CloseButton)));
    await tap(key('pid-reader-verify'));
    await t.enterText(key('pipe-check-code'), 'TEST');
    await tap(key('pipe-check-legend'));
    await tap(find.byType(CloseButton).last);
    expect(find.text('TEST'), findsOneWidget);
    await PidStore.savePhoto(
        'QA-route', null, img.encodePng(img.Image(width: 2, height: 2)), owner);
    await tap(key('pipe-check-save'));
    expect(key('pipe-check-error'), findsOneWidget);
    expect((await read()).first.toJson(), before.first.toJson());
    await tap(find.descendant(
        of: find.byType(PidPipeVerification),
        matching: find.byType(CloseButton)));
    await tap(key('pid-reader-verify'));
    await t.enterText(key('pipe-check-dn'), '5.4');
    await tap(key('pipe-check-save'));
    expect(find.textContaining('Wpisz liczbę DN'), findsOneWidget);
    await t.enterText(key('pipe-check-dn'), 'DN 32/50');
    await tap(key('pipe-check-save'));
    expect(find.textContaining('Wpisz liczbę DN'), findsOneWidget);
    expect((await read()).first.toJson(), before.first.toJson());
    await t.enterText(key('pipe-check-dn'), 'dn\u00a032');
    await t.pumpAndSettle();
    expect(find.text('32'), findsOneWidget);
    await t.enterText(key('pipe-check-line'), 'HV00-32-VA-6');
    await t.enterText(key('pipe-check-code'), 'NH3');
    await t.pumpAndSettle();
    expect(find.textContaining('Wpisz liczbę DN'), findsNothing);
    await tap(key('pipe-check-sheet'));
    await tap(find.byType(CloseButton).last);
    expect(find.text('NH3'), findsOneWidget);
    await tap(key('pipe-check-save'));
    expect(find.text('Kod medium · NH3 (wpis użytkownika)'), findsOneWidget);
    await tap(key('pid-reader-trace'));
    expect(find.textContaining('Odcinki rur · 1'), findsOneWidget);
    await tap(find.byType(CloseButton).last);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final after = await read();
    expect(after.first.info.route, 'HV00-32-VA-6');
    expect(after.first.info.tag, 'HV00-32-VA-6');
    expect(after.first.info.original, 'A-10');
    expect(after.first.info.dn, '32');
    expect(
        after.first.info.flowMark!.json(), before.first.info.flowMark!.json());
    expect(after.skip(1).map((s) => s.toJson()),
        before.skip(1).map((s) => s.toJson()));
    await open('medium NH3 DN32');
    await tap(key('pid-reader-verify'));
    await t.enterText(key('pipe-check-line'), 'NEW-55');
    expect(
        t
            .widget<TextField>(find.descendant(
                of: key('pipe-check-code'), matching: find.byType(TextField)))
            .controller!
            .text,
        isEmpty);
    final changed = [...after]..[1] = section(1, fluid: 'Q33');
    expect(await PidStore.applyReference('QA-route', after, changed, owner),
        isTrue);
    await tap(key('pipe-check-save'));
    expect(key('pipe-check-error'), findsOneWidget);
    expect((await read()).first.info.route, 'HV00-32-VA-6');
    expect((await read())[1].info.pipeFluidCode, 'Q33');
    await t.runAsync(() => AccountService.instance.signIn('other', 'fixture'));
    await t.pumpAndSettle();
    expect(key('pipe-check-save'), findsNothing);
    expect(find.textContaining('NH3'), findsNothing);
    expect(find.textContaining('Konto zmieniło się'), findsWidgets);
  });
}
