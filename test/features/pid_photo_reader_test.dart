import 'package:image/image.dart' as img;
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/features/pid_model/pid_guide.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'matches complete codes, distinguishes the reference drawing and covers every legend row',
      () async {
    final entries = await GuideEntry.load();
    final schema = jsonDecode(
        await rootBundle.loadString('assets/pid/reviewed_legend.json')) as Map;
    final legends = entries.where((e) => e.source == 'legend').toList();
    expect(legends.map((e) => e.original),
        (schema['rows'] as List).map((r) => (r['label'] as List).join(' ')));
    for (final e in legends) {
      expect(
          (await rootBundle.load('assets/pid/guide/${e.image}')).lengthInBytes,
          greaterThan(30));
      expect(e.title(true), isNotEmpty);
      expect(e.body(false), isNotEmpty);
    }
    expect(guideForMark('PIC 27.04.05', entries)?.original, 'PIC');
    expect(guideForMark('P', entries)?.body(true), contains('pompę'));
    expect(guideForMark('XPI-12', entries), isNull);
    expect(guideForMark('P-101', entries), isNull);
    expect(guideForMark('27.04.03', entries), isNull);
    expect(guideForMark('DN 150', entries)?.original, 'DN');
    expect(
        guideForPart(
                const PidInfo(kind: PidKind.pump, source: PidSource.reviewed),
                entries)
            ?.original,
        'Pumpe allg.');
    expect(guideForPart(const PidInfo(kind: PidKind.pump), entries), isNull);
  });
  test(
      'letter boxes take precedence over crossing pipes; empty areas stay unknown',
      () {
    final n = PidNote('P', const Rect.fromLTWH(10, 10, 12, 12));
    const p = PipeTrace(1, 15, 40, 15, TraceInk.red);
    expect(markAt(const Offset(15, 15), [n], [p], 2)?.note, same(n));
    expect(markAt(const Offset(35, 15), [n], [p], 2)?.part, same(p));
    expect(markAt(const Offset(37, 32), [n], [p], 2), isNull);
    final equipmentTag = PidNote('P-101', n.box);
    const pump = PipeTrace(20, 25, 40, 25, TraceInk.symbol,
        PidInfo(tag: 'P-101', kind: PidKind.pump, source: PidSource.reviewed));
    expect(markAt(n.box.center, [equipmentTag], [pump], 2)?.part, same(pump));
    expect(markAt(n.box.center, [equipmentTag], [pump, pump], 2)?.part, isNull);
  });
  test('powtórzony numer urządzenia wiąże tylko miejscowy jednoznaczny symbol', () {
    final note = PidNote('P-101', const Rect.fromLTWH(20, 20, 10, 10));
    final left = PipeTrace(20, 20, 30, 30, TraceInk.symbol,
        PidInfo(tag:'P-101', source:PidSource.reviewed, kind:PidKind.pump, evidence:note.box));
    final right = PipeTrace(80, 80, 90, 90, TraceInk.symbol,
        PidInfo(tag:'P-101', source:PidSource.reviewed, kind:PidKind.pump, evidence:note.box.shift(const Offset(60,60))));
    expect(markAt(note.box.center,[note],[right,left],2)?.part,same(left));
    final far = PidNote('P-101',note.box.shift(const Offset(300,0)));
    expect(markAt(far.box.center,[far],[right,left],2)?.part,isNull);
  });

  test('na przecięciu dwóch tras kolejność odczytu nie wyznacza wskazanej rury', () {
    const horizontal = PipeTrace(10, 50, 90, 50, TraceInk.red,
        PidInfo(route: 'HV00-200', dn: '200', source: PidSource.reviewed));
    const vertical = PipeTrace(50, 10, 50, 90, TraceInk.red,
        PidInfo(route: 'HR00-80', dn: '80', source: PidSource.reviewed));
    for (final parts in [[horizontal, vertical], [vertical, horizontal]]) {
      expect(markAt(const Offset(50,50), [], parts, 5), isNull);
      expect(markAt(const Offset(53,50), [], parts, 5)?.part, same(horizontal));
      expect(markAt(const Offset(50,60), [], parts, 5)?.part, same(vertical));
    }
  });

  testWidgets('powtórzony napis na zdjęciu bez geometrii wskazuje wybrane wystąpienie',
      (t) async {
    final bytes = img.encodePng(img.Image(width: 300, height: 225));
    final notes = [
      PidNote('P-17', const Rect.fromLTWH(10, 10, 20, 10)),
      PidNote('P-17', const Rect.fromLTWH(225, 160, 20, 10)),
    ];
    PidNote? opened;
    await t.pumpWidget(AppLanguageScope(controller: AppLanguageController(),
        child: MaterialApp(home: Scaffold(body: ListView(children: [
          PidPhotoReader(drawing: PidDrawing(300, 225, bytes, const []),
              notes: notes, parts: const [], onPart: (_) {}, onUnknown: (_) {},
              onNote: (n) => opened = n),
        ])))));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'p17');
    await t.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'P-17'), findsNWidgets(2));
    await t.tap(find.text('dół po prawej'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Szczegóły'));
    await t.pumpAndSettle();
    await t.tap(find.text('Szczegóły'));
    expect(opened, same(notes.last));
  });

  testWidgets('DN to pełny wymiar, również dla odcinków bez numeru linii', (t) async {
    const short = PipeTrace(10, 30, 95, 30, TraceInk.red,
        PidInfo(dn: '15', source: PidSource.reviewed));
    const large = PipeTrace(10, 70, 95, 70, TraceInk.red,
        PidInfo(dn: '150', route: 'HV00-150', source: PidSource.reviewed));
    const conflict = PipeTrace(10, 120, 95, 120, TraceInk.red,
        PidInfo(dn: '15', dnOrigin: 'conflict', route: 'HV00-15', source: PidSource.reviewed));
    const second = PipeTrace(120, 160, 235, 160, TraceInk.red,
        PidInfo(dn: '15', route: 'B-10', source: PidSource.reviewed));
    final bytes = img.encodePng(img.Image(width: 300, height: 225));
    PipeTrace? opened;
    await t.pumpWidget(AppLanguageScope(controller: AppLanguageController(),
        child: MaterialApp(home: Scaffold(body: ListView(children: [
          PidPhotoReader(drawing: PidDrawing(300, 225, bytes, const []),
              notes: const [], parts: const [short, large, conflict, second],
              onPart: (p) => opened = p, onUnknown: (_) {}, onNote: (_) {}),
        ])))));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    for (final query in ['DN 15', 'rura dn15', 'DN-15']) {
      await t.enterText(find.byType(TextField), query);
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(2), reason: query);
      expect(find.text('HV00-150'), findsNothing);
      expect(find.text('HV00-15'), findsNothing);
    }
    await t.tap(find.text('B-10'));
    await t.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    await t.tap(find.byTooltip('Poprzedni wynik'));
    await t.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    await t.ensureVisible(find.text('Szczegóły'));
    await t.pumpAndSettle();
    await t.tap(find.text('Szczegóły'));
    expect(opened, same(short));
    await t.ensureVisible(find.byTooltip('Następny wynik'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Następny wynik'));
    await t.pumpAndSettle();
    expect(find.text('Linia · B-10'), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, 'DN-15');
    await t.tap(find.byTooltip('Wyczyść wyszukiwanie'));
    await t.pumpAndSettle();
    expect(find.byType(ListTile), findsNWidgets(4));
    await t.enterText(find.byType(TextField), 'pipe DN 150');
    await t.pumpAndSettle();
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text('DN 150'), findsOneWidget);
    expect(find.byTooltip('Następny wynik'), findsNothing);
  });

  testWidgets('EVRB group is found by each member ID without inventing separate valves', (t) async {
    final schema = jsonDecode(File('assets/pid/reviewed_sheet.json').readAsStringSync()) as Map;
    final assembly = (schema['parts'] as List).cast<Map>().map(PipeTrace.read)
        .singleWhere((p) => p.info.kind == PidKind.evrb && p.info.evrbTags.isNotEmpty);
    const other = PipeTrace(4, 4, 56, 4, TraceInk.symbol,
        PidInfo(kind: PidKind.evrb, article: '032F6348', source: PidSource.reviewed));
    final bytes = img.encodePng(img.Image(width: 1024, height: 473));
    PipeTrace? opened;
    await t.pumpWidget(AppLanguageScope(controller: AppLanguageController(),
        child: MaterialApp(home: Scaffold(body: ListView(children: [
          PidPhotoReader(drawing: PidDrawing(1024, 473, bytes, const []),
              notes: const [], parts: [assembly, other], onPart: (p) => opened = p,
              onUnknown: (_) {}, onNote: (_) {}),
        ])))));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    Future<void> check(String query, int count) async {
      await t.enterText(find.byType(TextField), query);
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(count), reason: query);
    }
    await check('EVRB', 2);
    await check('032F3282', 0);
    await check('032F6348', 1);
    await check('032 f 6348', 1);
    await check('02.00.1', 0);
    await check('02.00.150', 0);
    for (final tag in assembly.info.evrbTags) {
      await check(tag.tag, 1);
      expect(find.textContaining(tag.tag, findRichText: false), findsWidgets);
    }
    await check('EVRB 02-00-15', 1);
    await check('020014', 1);
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    expect(find.textContaining('02.00.14'), findsWidgets);
    await t.ensureVisible(find.text('Szczegóły'));
    await t.pumpAndSettle();
    await t.tap(find.text('Szczegóły'));
    expect(opened, same(assembly));
  });

  testWidgets('BG 27.04 hover, tap, zoom and look up a mark', (t) async {
    const photo = String.fromEnvironment('PID_QA_PHOTO');
    const qa = String.fromEnvironment('PID_QA_DIR');
    final bytes = photo.isNotEmpty
        ? File(photo).readAsBytesSync()
        : base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAGAAAABICAIAAACGBWc0AAABGklEQVR4nO3cwY6CQBAGYTX73uR/cjx4cXeFUhScma46kTCnL01fJuE8z/PJlrusvDOBOCcIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBIIEggSCBLocUluDz8LB0qj3FcdKL9Rpmn6c6AoUO5c/qMUBQoNS0WgbEIZHChvowwIlI+ijAOUp3dtIaDsNiwdA+VYlD6A8j2UpoGy/1rpDyiNoTQBlDa+oLaA0gnKoUDpEOUIoDS8Vr4GlM6HZRegjIjyLlBGR9kClEooLwBllF37SaCyw7IGJApPUPFJWersP8zW8+oZEggS6LTeFc7JUD7i8dghAAAAAElFTkSuQmCC');
    final schema =
        jsonDecode(await rootBundle.loadString('assets/pid/reviewed_bg27.json'))
            as Map;
    final parts =
        (schema['parts'] as List).cast<Map>().map(PipeTrace.read).toList();
    final notes =
        (schema['notes'] as List).cast<Map>().map(PidNote.read).toList();
    await (FontLoader('WorkshopRoboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
    final language = AppLanguageController();
    final shotKey = GlobalKey();
    PipeTrace? inspected;
    final draw = PidDrawing(1024, 768, bytes, parts);
    final sheet = PidPhotoReader(
        drawing: draw,
        parts: parts,
        notes: notes,
        onPart: (p) => inspected = p,
        onUnknown: (_) {},
        onNote: (_) {});
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(415, 820);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: language,
        child: RepaintBoundary(
            key: shotKey,
            child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(),
                home: Scaffold(
                    appBar: AppBar(title: const Text('Czytnik P&ID')),
                    body: ListView(
                        padding: const EdgeInsets.all(14),
                        children: [sheet]))))));
    await t.pumpAndSettle();
    Future<void> capture(String name) async {
      if (qa.isEmpty) return;
      await t.runAsync(() async {
        final image = await (shotKey.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage(pixelRatio: 1.5);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$qa/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    await t.runAsync(() async {
      await precacheImage(
          MemoryImage(bytes), t.element(find.byType(PidPhotoReader)));
    });
    await t.pumpAndSettle();
    final viewer = find.byType(InteractiveViewer);
    final rect = t.getRect(viewer);
    final pic = parts.firstWhere(
        (p) => p.info.tag == '27.04.05' && p.info.kind == PidKind.instrument);
    final point = pic.info.evidence!.center;
    final target = rect.topLeft + point * (rect.width / 1024);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(target);
    await t.pumpAndSettle();
    await t.runAsync(() async {
      await GuideEntry.load();
    });
    await t.pumpAndSettle();
    expect(find.text('PIC 27.04.05'), findsOneWidget);
    expect(find.text('Regulator ciśnienia ze wskazaniem'), findsOneWidget);
    await mouse.removePointer();
    await t.pumpAndSettle();
    await t.tapAt(target);
    await t.pumpAndSettle();
    await capture('Czytnik-flutter');
    final pumpLabel = notes.firstWhere((note) => note.text == 'P ..');
    await t.tapAt(rect.topLeft + pumpLabel.box.center * (rect.width / 1024));
    await t.pumpAndSettle();
    expect(find.textContaining('Dokładne znaczenie sprawdź'), findsWidgets);
    await t.tapAt(target);
    await t.pumpAndSettle();
    await t.tap(find.text('Szczegóły'));
    expect(inspected, same(pic));
    final ctrl = t.widget<InteractiveViewer>(viewer).transformationController!;
    ctrl.value = Matrix4.identity()..scaleByDouble(1.5, 1.5, 1, 1);
    await t.pumpAndSettle();
    await t.tapAt(rect.topLeft + point * (1.5 * rect.width / 1024));
    await t.pumpAndSettle();
    expect(find.text('PIC 27.04.05'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'zawor DN15');
    await t.pumpAndSettle();
    expect(find.text('Wyniki · 17'), findsOneWidget);
    await capture('PID-zawory');
    // A letter in an English alias (e.g. "pipe") is not a printed mark.
    for (final (query, count) in [('P', 3), ('pi', 2), ('PIC', 4)]) {
      await t.enterText(find.byType(TextField), query);
      await t.pumpAndSettle();
      expect(find.text('Wyniki · $count'), findsOneWidget, reason: query);
      if (query == 'pi') {
        expect(find.text('PI 27.04.33'), findsOneWidget);
        expect(find.text('PI 27.04.37'), findsOneWidget);
        expect(find.text('PIC 27.04.05'), findsNothing);
      }
    }
    await t.enterText(find.byType(TextField), 'PI 27.04.05');
    await t.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
    await t.enterText(find.byType(TextField), 'regulator cisnienia');
    await t.pumpAndSettle();
    expect(find.text('Wyniki · 4'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'PIC'), findsOneWidget);
    await t.tap(find.widgetWithText(ListTile, 'PIC 27.04.05'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Następny wynik'));
    await t.pumpAndSettle();
    expect(find.text('1 / 4'), findsOneWidget);
    expect(find.textContaining('27.04.05'), findsNothing);
    await capture('PID-przegladanie');
    await t.tap(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'PIC270405');
    await t.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'PIC 27.04.05'), findsOneWidget);
    await capture('PID-wyszukiwanie');
    await t.enterText(find.byType(TextField), 'zzzz');
    await t.pumpAndSettle();
    expect(find.text('Brak takiego oznaczenia na rysunku.'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'pic 27 04 05');
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ListTile, 'PIC 27.04.05'));
    await t.pumpAndSettle();
    expect(ctrl.value.getMaxScaleOnAxis(), greaterThan(1.5));
    expect(find.text('Regulator ciśnienia ze wskazaniem'), findsOneWidget);
    final local = MatrixUtils.transformPoint(ctrl.value, point * (rect.width / 1024));
    expect((local - rect.size.center(Offset.zero)).distance, lessThan(1));
    await capture('PID-odnaleziony-PIC');
    // A window resize must keep the actual point under the centre at
    // the same magnification. This also covers a device orientation change.
    final previousZoom = ctrl.value.getMaxScaleOnAxis();
    t.view.physicalSize = const Size(720, 650);
    await t.pumpAndSettle();
    final wide = t.getSize(viewer);
    final afterResize =
        MatrixUtils.transformPoint(ctrl.value, point * (wide.width / 1024));
    expect((afterResize - wide.center(Offset.zero)).distance, lessThan(1));
    expect(ctrl.value.getMaxScaleOnAxis(), closeTo(previousZoom, 1e-6));
    t.view.physicalSize = const Size(740, 370);
    await t.pumpAndSettle();
    final landscape = t.getSize(viewer);
    expect(landscape.height, lessThan(300));
    final offset = Offset((landscape.width - landscape.height * 4 / 3) / 2, 0);
    final resized = MatrixUtils.transformPoint(
        ctrl.value, offset + point * (landscape.height / 768));
    expect((resized - landscape.center(Offset.zero)).distance, lessThan(1));
    t.view.physicalSize = const Size(415, 820);
    await t.pumpAndSettle();
    await t.tap(find.text('Cały arkusz'));
    await t.pumpAndSettle();
    expect(ctrl.value.getMaxScaleOnAxis(), 1);
    // On the supplied BG 27.04 sheet the DN 32 branch crosses header B.
    final crossing = rect.topLeft + const Offset(775.2,205.73) * (rect.width / 1024);
    await t.tapAt(crossing);
    await t.pumpAndSettle();
    expect(find.text('Którą linię chcesz sprawdzić?'),findsOneWidget);
    expect(find.widgetWithText(ListTile, 'HV00-200-VA-6 · B'),findsOneWidget);
    final branch=find.widgetWithText(ListTile,'HV00-32-VA-6');
    expect(branch,findsOneWidget);
    await capture('PID-wybor-przewodu');
    await t.tap(branch);await t.pumpAndSettle();
    expect(ctrl.value.getMaxScaleOnAxis(),greaterThanOrEqualTo(2.5));
    expect(find.text('DN 32'),findsOneWidget);
    expect(find.text('Linia · HV00-32-VA-6'),findsOneWidget);
    await capture('PID-wybrana-linia');
    await t.ensureVisible(find.text('Szczegóły'));await t.pumpAndSettle();
    await t.tap(find.text('Szczegóły'));expect(inspected?.info.route,'HV00-32-VA-6');
    await t.tap(find.text('Słownik oznaczeń'));
    await t.pumpAndSettle();
    expect(find.text('Oznaczenia P&ID'), findsOneWidget);
    final entries = await GuideEntry.load();
    for (final tag in ['P', 'PIC 27.04.05', 'DN 150']) {
      await t.enterText(find.byType(TextField), tag);
      await t.pumpAndSettle();
      expect(find.text(guideForMark(tag, entries)!.body(true)), findsOneWidget);
      expect(find.text('Zawór kulowy'), findsNothing);
      if (tag == 'P') await capture('PID-litera-P');
    }
    await t.enterText(find.byType(TextField), 'P-101');
    await t.pumpAndSettle();
    expect(find.text(guideForMark('P', entries)!.body(true)), findsNothing);
    await t.enterText(find.byType(TextField), 'Kugelhahn');
    await t.pumpAndSettle();
    expect(find.textContaining('kula z otworem'), findsOneWidget);
    await t.runAsync(() async {
      await precacheImage(const AssetImage('assets/pid/guide/symbol_11.png'),
          t.element(find.byType(PidGuidePage)));
    });
    await t.pumpAndSettle();
    await capture('Slownik-flutter');
    await t.enterText(find.byType(TextField), 'zzzz');
    await t.pumpAndSettle();
    expect(find.textContaining('Brak wpisu'), findsOneWidget);
  });
}
