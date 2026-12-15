import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/features/pid_model/pid_guide.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/i18n/app_language.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AccountService account;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final previous = AccountService.instance;
    final client = MockClient((r) async {
      final id = jsonDecode(r.body)['email'];
      return http.Response(
          jsonEncode({
            'token': 'fixture-$id',
            'account': {'id': id}
          }),
          200);
    });
    account = AccountService.forTesting(client);
    AccountService.instance = account;
    addTearDown(() {
      AccountService.instance = previous;
      account.dispose();
      client.close();
    });
  });
  const center = Offset(150, 112.5);
  const box = Rect.fromLTWH(130, 100, 40, 25);
  const pump = PipeTrace(
      140,
      112,
      160,
      112,
      TraceInk.symbol,
      PidInfo(
          tag: 'P-101',
          kind: PidKind.pump,
          source: PidSource.reviewed,
          evidence: box));
  const valve = PipeTrace(
      140,
      112,
      160,
      112,
      TraceInk.symbol,
      PidInfo(
          tag: 'V-12',
          kind: PidKind.valve,
          source: PidSource.reviewed,
          dn: '80',
          dnOrigin: 'conflict',
          route: 'UNKNOWN-999',
          routeConflict: true,
          evidence: Rect.fromLTWH(140, 110, 15, 10)));
  final bare = PidNote('P', box);
  final tag = PidNote('P-101', box);
  final search = find.byKey(const ValueKey('pid-photo-search'));
  Future<List<Object>> open(
      WidgetTester t, List<PidNote> notes, List<PipeTrace> parts,
      {bool pl = true}) async {
    await t.runAsync(() async {
      await account.load();
      await GuideEntry.load();
    });
    final events = <Object>[];
    final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(pl ? AppLanguage.pl : AppLanguage.en),
        child: MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          PidPhotoReader(
              drawing: PidDrawing(300, 225, bytes, parts),
              notes: notes,
              parts: parts,
              onPart: events.add,
              onNote: events.add,
              onUnknown: events.add)
        ])))));
    await t.pumpAndSettle();
    return events;
  }

  Future<void> point(WidgetTester t) async {
    await t.tapAt(t.getCenter(find.byType(InteractiveViewer)));
    await t.pumpAndSettle();
  }

  test('hover never resolves a tie by order, OCR box size or an empty label',
      () {
    for (final parts in [
      [pump, valve],
      [valve, pump]
    ]) {
      expect(markAt(center, [], parts, 5), isNull);
      expect(markAt(center, [tag], parts, 5), isNull);
    }
    expect(markAt(center, [bare, tag], [], 5), isNull);
    expect(
        markAt(center, [tag, PidNote(' P-101 ', box), PidNote(' ', box)],
            [pump], 5),
        (note: tag, part: pump));
    expect(markAt(center, [PidNote('  ', box)], [pump], 5)?.part, same(pump));
    const a = PipeTrace(
        140, 112, 160, 112, TraceInk.symbol, PidInfo(kind: PidKind.pump));
    const b = PipeTrace(
        140, 113, 160, 113, TraceInk.symbol, PidInfo(kind: PidKind.valve));
    expect(markAt(center, [], [a, b], 5), isNull);
    expect(markAt(center, [], [b, a], 5), isNull);
  });

  testWidgets(
      'choose one symbol, no hidden conflicting data or duplicate linked label',
      (t) async {
    final opened = await open(t, [tag], [pump, valve]);
    await point(t);
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.textContaining('DN 80'), findsNothing);
    expect(find.textContaining('UNKNOWN-999'), findsNothing);
    await t.tap(find.widgetWithText(ListTile, 'V-12'));
    await t.pumpAndSettle();
    final details = find.text('Szczegóły');
    await t.ensureVisible(details);
    await t.pumpAndSettle();
    await t.tap(details);
    expect(opened.single, same(valve));
  });

  testWidgets(
      'overlapping printed P and P-101 can be cancelled or opened independently',
      (t) async {
    final opened = await open(t, [tag, bare], [pump], pl: false);
    await point(t);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(find.text('Details'), findsNothing);
    expect(opened, isEmpty);
    await point(t);
    await t.tap(find.widgetWithText(ListTile, 'P'));
    await t.pumpAndSettle();
    final details = find.text('Details');
    await t.ensureVisible(details);
    await t.pumpAndSettle();
    await t.tap(details);
    expect(opened.single, same(bare));
  });

  testWidgets('switching account closes the chooser without opening a record',
      (t) async {
    final opened = await open(t, [], [valve, pump]);
    await point(t);
    expect(find.byType(ListTile), findsNWidgets(2));
    await t.runAsync(() => account.signIn('B', 'fixture-password'));
    await t.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
    expect(find.text('Szczegóły'), findsNothing);
    expect(opened, isEmpty);
  });

  testWidgets(
      'search matches whole printed IDs, not prefixes or disputed routes',
      (t) async {
    final opened = await open(t, [
      bare,
      tag,
      for (final text in [
        'P-10',
        'P-1010',
        'V-120',
        'PIC 27.04.15',
        'PIC 27.04.1'
      ])
        PidNote(text, box)
    ], [
      pump,
      valve
    ]);
    await t.tap(search);
    await t.pumpAndSettle();
    for (final pair in [
      ('P', 'P'),
      ('P-10', 'P-10'),
      ('P101', 'P-101'),
      ('V-12', 'V-12'),
      ('27.04.1', 'PIC 27.04.1'),
      ('pic27041', 'PIC 27.04.1'),
      ('PIC 27.04.15', 'PIC 27.04.15')
    ]) {
      await t.enterText(find.byType(TextField), pair.$1);
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsOneWidget, reason: pair.$1);
      expect(find.widgetWithText(ListTile, pair.$2), findsOneWidget);
    }
    for (final query in ['P-100', 'UNKNOWN-999', 'DN 80', 'V-1']) {
      await t.enterText(find.byType(TextField), query);
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsNothing, reason: query);
    }
    expect(opened, isEmpty);
  });

  testWidgets('a complete diameter in a route stops at a field boundary',
      (t) async {
    await open(t, [], [
      for (final size in [32, 320])
        PipeTrace(30, 40, 120, 40, TraceInk.red,
            PidInfo(route: 'HV00-$size-VA-6', source: PidSource.reviewed)),
    ]);
    await t.tap(search);
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'HV00-32');
    await t.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'HV00-32-VA-6'), findsOneWidget);
    expect(find.byType(ListTile), findsOneWidget);
  });
}
