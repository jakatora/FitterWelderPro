import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_engineering_data.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../support/test_account.dart';
import 'pid_photo_path_test.dart' show section;

Uint8List sheet(int y) {
  final page = img.Image(width: 520, height: 380);
  img.fill(page, color: img.ColorRgb8(255, 255, 255));
  img.drawLine(page,
      x1: 20,
      y1: y,
      x2: 180,
      y2: y,
      color: img.ColorRgb8(220, 0, 0),
      thickness: 3);
  return img.encodePng(page);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useGuestAccount();
  late Directory folder;
  late String previous;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    previous = await databaseFactory.getDatabasesPath();
    folder = Directory.systemTemp.createTempSync('pid-repeated-scan-');
    await databaseFactory.setDatabasesPath(folder.path);
  });
  tearDownAll(() async {
    await databaseFactory.setDatabasesPath(previous);
    folder.deleteSync(recursive: true);
  });
  test(
      'upgrading a registered photo must retain its local arrow choices on identical pipes',
      () async {
    final owner = await LocalRecordOwner.capture();
    final db = await PidStore.db(owner);
    addTearDown(db.close);
    for (final registered in [true, false]) {
      final id = registered ? 'photo-dexpi-same-id' : 'standalone';
      final image = sheet(105);
      PidProject revision(bool next, {int offset = 0}) {
        final parts = <PipeTrace>[];
        for (final n in [0, 1, 2]) {
          final p = section(n + offset,
              source: PidSource.engineering, dn: next ? '40' : '32');
          final mark = next
              ? const PidPipeFlowMark(.5, true, PidFlowSource.drawing)
              : PidPipeFlowMark(
                  .35,
                  false,
                  [
                    PidFlowSource.user,
                    PidFlowSource.unreadable,
                    PidFlowSource.suggestion
                  ][n]);
          parts.add(p.withInfo(PidInfo.read({
            ...p.info.toJson(),
            'drawingReference':
                PidDrawingReference('test.xml', 'part-$n', 'Pipe').json(),
            'flowMark': mark.json()
          })));
        }
        return PidProject(
            id,
            'Registered',
            PidDrawing(520, 380, image, parts, image),
            [],
            registered ? 'photo' : 'dexpi',
            PidIndustry.general,
            (unplaced: 0, artworkSkipped: 0));
      }

      await PidStore.put(revision(false), owner, xmlRevision: 1);
      await PidStore.refreshXml(revision(true), 2, owner,
          registeredPhoto: registered);
      final after = (await PidStore.get(id, owner))!.drawing.traces;
      expect((await PidStore.get(id, owner))!.retainedArrows, 0);
      expect(after.map((p) => p.info.dn), ['40', '40', '40']);
      expect(after.map((p) => p.info.flowMark!.source), [
        PidFlowSource.user,
        PidFlowSource.unreadable,
        PidFlowSource.drawing
      ]);
      expect(after.map((p) => p.info.flowMark!.forward), [false, false, true]);
      expect(after.map((p) => p.info.flowMark!.fraction), [.35, .35, .5]);
      await PidStore.refreshXml(revision(true, offset: 5), 3, owner,
          registeredPhoto: registered);
      expect(await PidStore.xmlRevision(id, owner), registered ? 3 : 2);
      final retained = (await PidStore.get(id, owner))!;
      expect(retained.retainedArrows, 2);
      final shifted = retained.drawing.traces;
      for (final i in [0, 1]) {
        expect(
            PidStore.photoAnchor(shifted[i]), PidStore.photoAnchor(after[i]));
        expect(
            shifted[i].info.flowMark!.json(), after[i].info.flowMark!.json());
      }
    }
  });
  test(
      'late recognition cannot overwrite an arrow, DN or a legend saved while reading',
      () async {
    final owner = await LocalRecordOwner.capture();
    final db = await PidStore.db(owner);
    addTearDown(db.close);
    final bytes = sheet(105);
    final id = sha256.convert(bytes).toString();
    final original = PidProject(
        id,
        'Checked',
        PidDrawing(
            520,
            380,
            bytes,
            [
              section(0,
                  dn: '32',
                  flow: const PidPipeFlowMark(.33, false, PidFlowSource.user))
            ],
            bytes),
        [],
        'image');
    final legend = sheet(45);
    late Future<void> concurrent;
    final opened = await scanPid(bytes, 'late.jpg', onStage: (s) {
      if (s == PidReadStage.image) {
        concurrent = () async {
          await PidStore.put(original, owner);
          await PidStore.savePhoto(id, null, legend, owner);
        }();
      }
    });
    await concurrent;
    final saved = await PidStore.get(id, owner);
    expect(saved!.name, 'Checked');
    expect(opened.name, 'Checked');
    expect(opened.drawing.traces.single.info.dn, '32');
    expect(opened.drawing.traces.single.info.flowMark!.forward, isFalse);
    expect(
        opened.drawing.traces.single.info.flowMark!.source, PidFlowSource.user);
    final old = opened.drawing.traces;
    final next = [
      section(0,
          dn: '32', flow: const PidPipeFlowMark(.33, true, PidFlowSource.user))
    ];
    final replacement = sheet(75);
    await PidStore.savePhoto(id, null, replacement, owner);
    expect(
        await PidStore.applyReference(id, old, next, owner,
            legend: (legend, 0), drawing: opened.drawing),
        isFalse);
    expect(
        await PidStore.applyReference(id, old, next, owner,
            legend: (replacement, 0), drawing: opened.drawing),
        isTrue);
    final again = await scanPid(bytes, 'another-name.jpg');
    expect(again.drawing.traces.single.info.flowMark!.forward, isTrue);
    expect((await PidStore.photo(id, null, owner))!.$1, replacement);
    final other = await scanPid(sheet(115), 'late.jpg');
    expect(other.id, isNot(id));
    expect(await PidStore.photo(other.id, null, owner), isNull);
    expect(
        other.drawing.traces
            .any((p) => p.info.flowMark?.source == PidFlowSource.user),
        isFalse);
    expect(
        (await PidStore.get(id, owner))!
            .drawing
            .traces
            .single
            .info
            .flowMark!
            .forward,
        isTrue);
  });
}
