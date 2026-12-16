import 'package:image/image.dart' as img;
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
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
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
      {bool pl = true, int turns = 0}) async {
    await t.runAsync(() async {
      await account.load();
      await GuideEntry.load();
    });
    final events = <Object>[];
    final bytes = img.encodePng(img.Image(width: 300, height: 225));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(pl ? AppLanguage.pl : AppLanguage.en),
        child: MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          PidPhotoReader(
              drawing: PidDrawing(300, 225, bytes, parts),
              turns: turns,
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

  for (final (turns, place) in [
    (0, 'top left'),
    (1, 'top right'),
    (2, 'bottom right'),
    (3, 'bottom left')
  ]) {
    testWidgets(
        'tap and find a printed mark in the displayed quadrant after $turns turns',
        (t) async {
      final label = PidNote('P-824', const Rect.fromLTWH(45, 34, 30, 22));
      final opened = await open(t, [label], [], turns: turns, pl: false);
      final viewer = find.byType(InteractiveViewer);
      final screen = t.getRect(viewer);
      final size = turns.isOdd ? const Size(225, 300) : const Size(300, 225);
      final fitted = applyBoxFit(BoxFit.contain, size, screen.size).destination;
      final shift = Offset(fitted.width * .3, fitted.height * .3);
      final point = screen.center +
          switch (turns) {
            1 => Offset(shift.dx, -shift.dy),
            2 => shift,
            3 => Offset(-shift.dx, shift.dy),
            _ => -shift,
          };
      await t.tapAt(point);
      await t.pumpAndSettle();
      final details = find.text('Details');
      await t.ensureVisible(details);
      await t.pumpAndSettle();
      await t.tap(details);
      expect(opened.single, same(label));
      await t.ensureVisible(search);
      await t.pumpAndSettle();
      await t.tap(search);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'P-824');
      await t.pumpAndSettle();
      expect(find.textContaining(place), findsOneWidget);
      await t.tap(find.byType(ListTile));
      await t.pumpAndSettle();
      final matrix =
          t.widget<InteractiveViewer>(viewer).transformationController!.value;
      expect(matrix.getMaxScaleOnAxis(), greaterThan(1));
      final mapped = MatrixUtils.transformPoint(matrix, point - screen.topLeft);
      expect((Offset.zero & screen.size).deflate(8).contains(mapped), isTrue);
    });
  }

  testWidgets('a turned pipe reports direction relative to the visible sheet',
      (t) async {
    const pipe = PipeTrace(
        30,
        112.5,
        258,
        112.5,
        TraceInk.red,
        PidInfo(
            route: 'CW-32',
            dn: '32',
            flowMark: PidPipeFlowMark(.3, true, PidFlowSource.user)));
    for (final q in [3, 0, 1, 2]) {
      await open(t, [], [pipe], turns: q, pl: false);
      await point(t);
      final dir = ['right', 'down', 'left', 'up'][q];
      expect(
          find.text('Direction on sheet · $dir · user entry'), findsOneWidget);
      expect(pipe.info.flowMark!.forward, isTrue);
    }
  });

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
    expect(find.textContaining(RegExp(r'DN\s+80')), findsNothing);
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

  testWidgets(
      'compare a spurious OCR reading with the original assembly before choosing',
      (t) async {
    final raw = PidNote('OKN', const Rect.fromLTWH(144, 106, 12, 12));
    const assembly = PipeTrace(134, 112, 166, 112, TraceInk.symbol,
        PidInfo(kind: PidKind.evrb, evidence: box));
    final opened = await open(t, [raw], [assembly]);
    await point(t);
    final crop = find.byKey(const ValueKey('pid-overlap-source'));
    expect(crop, findsOneWidget);
    final photo = t
        .widget<Image>(find.descendant(of: crop, matching: find.byType(Image)));
    expect(
        (photo.image as MemoryImage).bytes,
        same(t
            .widget<PidPhotoReader>(find.byType(PidPhotoReader))
            .drawing
            .displayImage));
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(t.getTopLeft(find.text('Zespół EVRB')).dy,
        lessThan(t.getTopLeft(find.text('OKN')).dy));
    expect(find.text('Sprawdź odczyt tekstu'), findsOneWidget);
    expect(opened, isEmpty);
    await t.ensureVisible(find.text('OKN'));
    await t.pumpAndSettle();
    await t.tap(find.text('OKN'));
    await t.pumpAndSettle();
    expect(crop, findsNothing);
    final details = find.text('Szczegóły');
    await t.ensureVisible(details);
    await t.pumpAndSettle();
    await t.tap(details);
    expect(opened.single, same(raw));
  });

  testWidgets(
      'keep both ends of a wide assembly in view after an off-centre tap',
      (t) async {
    const wide = Rect.fromLTWH(38, 92, 130, 40);
    const assembly = PipeTrace(38, 110, 168, 110, TraceInk.symbol,
        PidInfo(kind: PidKind.evrb, evidence: wide));
    await open(t, [PidNote('OKN', box)], [assembly]);
    await point(t);
    await t.tap(find.byType(ListTile).first);
    await t.pumpAndSettle();
    final finder = find.byType(InteractiveViewer);
    final matrix =
        t.widget<InteractiveViewer>(finder).transformationController!.value;
    final view = t.getSize(finder);
    final page =
        applyBoxFit(BoxFit.contain, const Size(300, 225), view).destination;
    final corner = (view.center(Offset.zero) - page.center(Offset.zero));
    for (final p in [wide.topLeft, wide.bottomRight]) {
      final shown =
          MatrixUtils.transformPoint(matrix, corner + p * (page.width / 300));
      expect((Offset.zero & view).deflate(4).contains(shown), isTrue);
    }
    expect(matrix.getMaxScaleOnAxis(), greaterThan(1));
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
      'switching account hides the photo crop and closes the chooser without opening a record',
      (t) async {
    final opened = await open(t, [PidNote('OKN', box)], [pump], pl: false);
    await point(t);
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('Check text against drawing'), findsOneWidget);
    expect(find.byKey(const ValueKey('pid-overlap-source')), findsOneWidget);
    await t.runAsync(() => account.signIn('B', 'fixture-password'));
    await t.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
    expect(find.byKey(const ValueKey('pid-overlap-source')), findsNothing);
    expect(find.text('Details'), findsNothing);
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
