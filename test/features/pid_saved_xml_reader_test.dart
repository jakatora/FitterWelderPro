import 'dart:io';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_work_log.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_dexpi_render.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late String oldPath;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    oldPath = await databaseFactory.getDatabasesPath();
    folder = Directory.systemTemp.createTempSync('pid-reader-reopen-');
    await databaseFactory.setDatabasesPath(folder.path);
    final xml = File('test/fixtures/dexpi_c01/C01V04-VER.EX01.xml');
    await openPidXml(xml.readAsBytesSync(), 'Arkusz C01.xml',
        await LocalRecordOwner.capture());
  });
  tearDownAll(() async {
    await (await PidStore.db()).close();
    await databaseFactory.setDatabasesPath(oldPath);
    folder.deleteSync(recursive: true);
  });
  testWidgets(
      'arkusz XML z historii otwiera od razu interaktywny rysunek i wyszukiwanie',
      (t) async {
    t.view.physicalSize = const Size(720, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    final saved = find.text('Arkusz C01.xml');
    await t.ensureVisible(saved);
    await t.tap(saved);
    await t.pumpAndSettle();
    expect(find.byType(PidPhotoReader), findsOneWidget);
    expect(find.text('Szukaj na rysunku'), findsOneWidget);
    expect(find.text('Model 3D tras'), findsNothing);
    final reader = t.widget<PidPhotoReader>(find.byType(PidPhotoReader));
    expect(reader.parts.any((p) => p.info.tag == 'H1007'), isTrue);
  });
  test(
      'reopen real C01 with one moved historical mark without losing annotation or legend',
      () async {
    final owner = await LocalRecordOwner.capture();
    final bytes =
        File('test/fixtures/dexpi_c01/C01V04-VER.EX01.xml').readAsBytesSync();
    final original = await openPidXml(bytes, 'Arkusz C01.xml', owner);
    final d = original.drawing;
    final pipe = d.traces.firstWhere((s) =>
        s.info.kind == PidKind.pipe &&
        s.info.drawingReference != null &&
        s.length > 0);
    const arrow = PidPipeFlowMark(.36, false, PidFlowSource.user);
    final old = PipeTrace(
        pipe.x1 + .125,
        pipe.y1,
        pipe.x2 + .125,
        pipe.y2,
        pipe.ink,
        PidInfo.read({...pipe.info.toJson(), 'flowMark': arrow.json()}));
    final prior = PidProject(
        original.id,
        original.name,
        PidDrawing(
            d.width,
            d.height,
            d.preview,
            [
              for (final s in d.traces)
                if (s == pipe) old else s
            ],
            d.detail),
        original.notes,
        original.origin,
        original.industry,
        original.coverage);
    await PidStore.put(prior, owner, xmlRevision: pidXmlRevision - 1);
    final log = PidWorkLog(original.id, owner);
    final key = PidWorkLog.partKey(old);
    await log.write(key, 'ISO 12', PidWorkState.started, 'local note',
        expected: null);
    await PidStore.savePhoto(original.id, null, d.preview, owner);
    final reopened = await openPidXml(bytes, 'C01 second.xml', owner);
    expect(reopened.retainedAnchors, [PidStore.retainedKey(old)]);
    expect(await PidStore.xmlRevision(original.id, owner), pidXmlRevision - 1);
    expect(
        reopened.drawing.traces
            .singleWhere(
                (s) => PidStore.retainedKey(s) == PidStore.retainedKey(old))
            .info
            .flowMark!
            .json(),
        arrow.json());
    expect((await log.read())[key]!.memo, 'local note');
    expect((await PidStore.photo(original.id, null, owner))!.$1, d.preview);
    await PidStore.put(original, owner, xmlRevision: pidXmlRevision);
    expect((await PidStore.get(original.id, owner))!.retainedArrows, 0);
  });
}
