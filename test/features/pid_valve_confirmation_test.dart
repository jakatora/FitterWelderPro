import 'package:image/image.dart' as img;
import 'dart:convert';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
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

import 'package:cut_list_app/features/pid_model/pid_detail_photo.dart';
import 'package:cut_list_app/features/pid_model/pid_editor.dart';
import 'pid_legend_reading_test.dart' show sampleLegend, waitForLegend, row;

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
    final owner = await LocalRecordOwner.capture();
    final artwork = img.decodePng(sampleLegend())!;
    final bytes = img
        .encodePng(img.copyCrop(artwork, x: 0, y: 0, width: 420, height: 220));
    final sheet = PidDrawing(420, 220, bytes, [
      const PipeTrace(
          98,
          70,
          182,
          70,
          TraceInk.symbol,
          PidInfo(
              kind: PidKind.valve,
              tag: 'V-27',
              route: 'A-10',
              dn: '15',
              original: 'Block 27',
              from: 'N1',
              to: 'N2',
              evidence: Rect.fromLTWH(96, 48, 88, 44))),
      const PipeTrace(
          98,
          150,
          182,
          150,
          TraceInk.symbol,
          PidInfo(
              kind: PidKind.valve,
              tag: 'V-28',
              dn: '20',
              evidence: Rect.fromLTWH(96, 128, 88, 44))),
    ]);
    await PidStore.put(
        PidProject('QA-valve', 'ISO 27', sheet, [], 'photo'), owner);
    await PidStore.savePhoto('QA-valve', null, sampleLegend(), owner);
  });
  tearDownAll(() async {
    await guestDatabase.close();
    await databaseFactory.setDatabasesPath(oldPath);
    folder.deleteSync(recursive: true);
  });

  testWidgets(
      'choose a legend row, cancel, save, reopen and check the same valve',
      (t) async {
    t.view.physicalSize = const Size(720, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final owner = await LocalRecordOwner.capture();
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

    Future<void> choose() async {
      await tap(find.text('Szczegóły'));
      await tap(find.text('Porównaj z legendą'));
      await t.tap(find.text('Przeglądaj symbole z legendy'));
      await t.pump();
      await waitForLegend(t);
      await tap(row(0));
      await t.enterText(key('legend-caption'), 'Kugelhahn');
      await t.pumpAndSettle();
      await tap(key('legend-use'));
    }

    await open('V-27');
    final before = (await PidStore.get('QA-valve', owner))!.drawing.traces;
    await choose();
    expect(key('legend-confirm-type'), findsOneWidget);
    await tap(find.text('Anuluj'));
    expect(
        (await PidStore.get('QA-valve', owner))!
            .drawing
            .traces
            .first
            .info
            .valveType,
        ValveType.unknown);
    await choose();
    await tap(key('legend-confirm-type'));
    expect(key('pid-reader-legend'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final loaded = (await PidStore.get('QA-valve', owner))!.drawing.traces;
    expect(loaded.last.toJson(), before.last.toJson());
    expect(loaded.first.info.toJson(), {
      ...before.first.info.toJson(),
      'valveType': 'ball',
      'legendCaption': 'Kugelhahn'
    });
    expect(loaded.first.info.needsReview, isTrue);
    await open('Kugelhahn');
    expect(key('pid-reader-legend'), findsOneWidget);
    await tap(find.text('Szczegóły'));
    expect(find.text('Porównaj z legendą'), findsOneWidget);
    final compare = t
        .widgetList<PidDetailPhoto>(find.byType(PidDetailPhoto))
        .singleWhere((p) => p.onIdentify != null);
    compare.onIdentify!((original: 'Rückschlagventil', type: ValveType.check));
    await t.pumpAndSettle();
    // A newer change in a second view must survive the old confirmation.
    final updated = [
      loaded.first,
      loaded.last
          .withInfo(const PidInfo(kind: PidKind.valve, tag: 'V-28', dn: '25'))
    ];
    await PidStore.edit('QA-valve', updated, owner);
    await tap(key('legend-confirm-type'));
    expect(find.textContaining('Arkusz się zmienił'), findsOneWidget);
    final restored = (await PidStore.get('QA-valve', owner))!.drawing.traces;
    expect(restored.first.info.legendCaption, 'Kugelhahn');
    expect(restored.last.info.dn, '25');
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
  });

  testWidgets(
      'a manual type change removes the old caption but not the original description',
      (t) async {
    t.view.physicalSize = const Size(720, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    PidInfo? changed;
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: Builder(
                builder: (ctx) => Scaffold(
                    body: TextButton(
                        onPressed: () async {
                          changed = await showDialog<PidInfo>(
                              context: ctx,
                              builder: (_) => const PidEditor(PidInfo(
                                  kind: PidKind.valve,
                                  valveType: ValveType.ball,
                                  original: 'Block 27',
                                  legendCaption: 'Kugelhahn')));
                        },
                        child: const Text('Edit')))))));
    await t.tap(find.text('Edit'));
    await t.pumpAndSettle();
    await t.tap(find.byType(DropdownButtonFormField<ValveType>));
    await t.pumpAndSettle();
    await t.tap(find.text('Check valve').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(changed?.valveType, ValveType.check);
    expect(changed?.original, 'Block 27');
    expect(changed?.legendCaption, '');
  });
}
