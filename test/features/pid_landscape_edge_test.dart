import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'pid_branch_choice_test.dart' show branch;
import 'package:cut_list_app/features/pid_model/pid_viewport.dart'
    show drawingRect;
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'pid_personal_title_test.dart' show seedDrawings, hit, keyOf;

const sheet = 'qa-edge';
const title = 'W-17';
const crossing = Offset(776, 54);
const inlet = PipeTrace(
    92,
    510,
    824,
    22,
    TraceInk.manual,
    PidInfo(
        tag: 'CW-01',
        route: 'W-731',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        flowMark: PidPipeFlowMark(.81, true, PidFlowSource.drawing)));
const outlet = PipeTrace(
    776,
    14,
    776,
    598,
    TraceInk.manual,
    PidInfo(
        tag: 'CW-01',
        route: 'W-732',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        flowMark: PidPipeFlowMark(.19, false, PidFlowSource.user)));
const third = PipeTrace(
    776,
    54,
    300,
    54,
    TraceInk.manual,
    PidInfo(
        route: 'W-733',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW'));

Future<PidProject> seedEdge(LocalRecordOwner owner,
    {bool labels = true}) async {
  final pic = img.Image(width: 840, height: 630);
  final legend = img.Image(width: 600, height: 240);
  final ink = img.ColorRgb8(19, 54, 94);
  for (final i in [pic, legend]) {
    img.fill(i, color: img.ColorRgb8(255, 255, 255));
  }
  void draw(int x, int y, int u, int v) =>
      img.drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: ink, thickness: 5);
  for (final p in [inlet, outlet, third]) {
    draw(p.x1.round(), p.y1.round(), p.x2.round(), p.y2.round());
    final f = p.info.flowMark;
    if (f == null || !f.visible) continue;
    final a = Offset(p.x1, p.y1),
        b = Offset(p.x2, p.y2),
        d = f.axis(a, b),
        tip = f.position(a, b);
    for (final n in [-14, 14]) {
      final end = tip - d * 32 + Offset(-d.dy, d.dx) * n.toDouble();
      draw(tip.dx.round(), tip.dy.round(), end.dx.round(), end.dy.round());
    }
  }
  for (final (y, name) in [(115, '731'), (520, '732')]) {
    img.drawString(pic, 'W-$name DN40',
        font: img.arial48, x: 216, y: y, color: ink);
  }
  for (final (y, name) in [(30, 'CW = COOLING WATER'), (120, 'A = AIR')]) {
    img.drawString(legend, name, font: img.arial48, x: 24, y: y, color: ink);
  }
  final drawing =
      PidDrawing(840, 630, img.encodePng(pic), const [inlet, outlet, third]);
  final p = PidProject(
      sheet,
      title,
      drawing,
      [
        if (labels) ...[
          PidNote('W-731 DN40', const Rect.fromLTWH(216, 115, 345, 52)),
          PidNote('W-732 DN40', const Rect.fromLTWH(216, 520, 345, 52)),
        ]
      ],
      'image');
  await PidStore.put(p, owner);
  await PidStore.savePhoto(sheet, null, img.encodePng(legend), owner);
  return p;
}

final viewer = find.byType(InteractiveViewer).first;
Offset screenPoint(WidgetTester t, Offset xy) {
  final box = t.renderObject<RenderBox>(
      find.descendant(of: viewer, matching: find.byType(Image)).first);
  final page = t.widget<PidPhotoReader>(find.byType(PidPhotoReader));
  final rect = drawingRect(box.size, page.drawing);
  return box.localToGlobal(rect.topLeft + xy * (rect.width / 840));
}

Rect visibleArea(WidgetTester t) {
  final top = t.getBottomLeft(find.byType(AppBar).first).dy;
  return t.getRect(viewer).intersect(Rect.fromLTRB(
      0, top, t.view.physicalSize.width, t.view.physicalSize.height));
}

Future<void> edgeTap(WidgetTester t) async {
  final spot = screenPoint(t, crossing);
  if (!visibleArea(t).contains(spot)) {
    await Scrollable.ensureVisible(t.element(viewer), alignment: .5);
    await t.pumpAndSettle();
  }
  await t.tapAt(screenPoint(t, crossing));
  await t.pumpAndSettle();
}

void expectEdge(WidgetTester t, PipeTrace pipe) {
  final visible = visibleArea(t);
  final tip = pipe.info.flowMark!
      .position(Offset(pipe.x1, pipe.y1), Offset(pipe.x2, pipe.y2));
  final axis = pipe.info.flowMark!
      .axis(Offset(pipe.x1, pipe.y1), Offset(pipe.x2, pipe.y2));
  for (final point in [
    crossing,
    tip,
    for (final sign in [-14.0, 14.0])
      tip - axis * 32 + Offset(-axis.dy, axis.dx) * sign
  ]) {
    final shown = screenPoint(t, point);
    expect(visible.deflate(4).contains(shown), isTrue,
        reason:
            'point $point at $shown outside $visible, viewer ${t.getRect(viewer)}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(seedDrawings);
  for (final turns in [0, 1, 2, 3]) {
    testWidgets(
        'short phone frame shows the crossing and the selected arrow after $turns turns',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(640, 320);
      addTearDown(t.view.reset);
      await seedEdge(await LocalRecordOwner.capture());
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child: MaterialApp(
              builder: (c, child) => MediaQuery(
                  data: MediaQuery.of(c)
                      .copyWith(textScaler: TextScaler.linear(1.5)),
                  child: child!),
              home: const PidModelPage())));
      await t.pumpAndSettle();
      await hit(t, find.text(title));
      for (var i = 0; i < turns; i++) {
        await hit(t, keyOf('pid-turn-photo'));
      }
      await edgeTap(t);
      await hit(t, branch('W-731'));
      expectEdge(t, inlet);
      expectEdge(t, outlet);
      expect(find.text('W-731 · DN 40'), findsOneWidget);
      await hit(t, keyOf('pid-turn-photo'));
      expect(
          t
              .widget<InteractiveViewer>(viewer)
              .transformationController!
              .value
              .getMaxScaleOnAxis(),
          greaterThan(2));
      expectEdge(t, inlet);
      await edgeTap(t);
      await hit(t, branch('W-732'));
      expectEdge(t, outlet);
      expectEdge(t, inlet);
      expect(find.text('W-732 · DN 40\nUser-set direction'), findsOneWidget);
      expect(find.text('W-731 · DN 40'), findsNothing);
      await edgeTap(t);
      await hit(t, branch('W-733'));
      expect(find.text('W-733 · DN 40\nCheck direction'), findsOneWidget);
      expect(find.textContaining('Direction on sheet ·'), findsNothing);
      if (turns == 0) {
        final owner = await LocalRecordOwner.capture();
        final before = (await PidStore.get(sheet, owner))!;
        await hit(t, keyOf('pid-reader-verify'));
        await hit(t, keyOf('pipe-check-legend'));
        await hit(t, find.byType(CloseButton).last);
        await t.enterText(keyOf('pipe-check-code'), 'A');
        await hit(t, keyOf('pipe-check-save'));
        expect(find.text('Pipe details saved'), findsOneWidget);
        expect(keyOf('pid-back-to-crossing').hitTestable(), findsOneWidget);
        final medium = find.textContaining('Fluid code · A');
        expect(t.getRect(medium).bottom, lessThanOrEqualTo(320));
        final after = (await PidStore.get(sheet, owner))!;
        expect(after.drawing.preview, before.drawing.preview);
        for (final index in [0, 1]) {
          expect(after.drawing.traces[index].toJson(),
              before.drawing.traces[index].toJson());
        }
        final checked = after.drawing.traces[2].info;
        expect(checked.pipeFluidCode, 'A');
        expect(checked.flowMark, isNull);
        await hit(t, keyOf('pid-reader-verify'));
        await t.enterText(keyOf('pipe-check-code'), 'NOT-SAVED');
        await hit(t, find.byType(CloseButton).last);
        expect(find.text('Pipe details saved'), findsNothing);
        expect(find.textContaining('Fluid code · A'), findsOneWidget);
        await hit(t, keyOf('pid-reader-verify'));
        await hit(t, keyOf('pipe-check-save'));
        await hit(t, keyOf('pid-back-to-crossing'));
        expect(visibleArea(t).contains(screenPoint(t, crossing)), isTrue);
        await edgeTap(t);
        await hit(t, branch('W-731'));
        expect(find.text('Pipe details saved'), findsNothing);
        await hit(t, keyOf('pid-reader-verify'));
        await t.enterText(keyOf('pipe-check-code'), 'B');
        await hit(t, find.byType(CloseButton).last);
        expect(find.text('Pipe details saved'), findsNothing);
        final cancelled = (await PidStore.get(sheet, owner))!;
        expect(cancelled.drawing.traces[0].toJson(),
            before.drawing.traces[0].toJson());
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        await t.pumpWidget(AppLanguageScope(
            controller: AppLanguageController(AppLanguage.en),
            child: const MaterialApp(home: PidModelPage())));
        await t.pumpAndSettle();
        await hit(t, find.text(title));
        expect(
            t.widget<RotatedBox>(keyOf('pid-photo-orientation')).quarterTurns,
            3);
        await edgeTap(t);
        await hit(t, branch('W-733'));
        expect(find.textContaining('Fluid code · A'), findsOneWidget);
        expect(find.text('Pipe details saved'), findsNothing);
        await edgeTap(t);
        await t.runAsync(() => AccountService.instance.signIn('B', 'test'));
        await t.pumpAndSettle();
        expect(find.textContaining('W-733'), findsNothing);
        expect(find.textContaining('Fluid code · A'), findsNothing);
        expect(find.byType(PidPhotoReader), findsNothing);
      }
    });
  }
}
