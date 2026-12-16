import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_work_log.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'pid_personal_title_test.dart' show seedDrawings, hit, keyOf;

const sheetName = 'QA-PIPE-732';
Future<void> seedReader() async {
  await seedDrawings();
  final owner = await LocalRecordOwner.capture();
  final drawing = PidDrawing(1000, 700,
      File('test/fixtures/pid_monochrome.png').readAsBytesSync(), []);
  final notes = [
    PidNote('DN 40', const Rect.fromLTRB(59, 374, 110, 391)),
    PidNote('DN 40', const Rect.fromLTRB(688, 384, 741, 402)),
    PidNote('11.24.06', const Rect.fromLTRB(403, 338, 472, 356))
  ];
  await PidStore.put(
      PidProject('viewport', sheetName, drawing, notes, 'photo'), owner);
  await PidWorkLog('viewport', owner).write(PidWorkLog.labelKey(notes.last),
      notes.last.text, PidWorkState.started, 'QA',
      expected: null);
}

Future<void> openReader(WidgetTester t) async {
  await hit(t, find.textContaining(sheetName).first);
  for (int i = 0; i < 5; i++) {
    await t.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 35)));
    await t.pump(const Duration(milliseconds: 100));
  }
  await t.pumpAndSettle();
  expect(keyOf('pid-work-list'), findsOneWidget);
}

Future<void> searchReader(WidgetTester t, String query) async {
  final search = keyOf('pid-photo-search');
  if (search.hitTestable().evaluate().isEmpty) await t.ensureVisible(search);
  await t.pumpAndSettle();
  await t.tap(search);
  await t.pumpAndSettle();
  await t.enterText(find.byType(TextField), query);
  await t.pumpAndSettle();
  await t.tap(find.byType(ListTile).first);
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(seedReader);
  for (final size in [
    const Size(320, 530),
    const Size(360, 480),
    const Size(640, 320)
  ]) {
    testWidgets('P&ID sheet controls and repeated search results at $size',
        (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              theme: buildAppTheme(),
              builder: (c, child) => MediaQuery(
                  data: MediaQuery.of(c)
                      .copyWith(textScaler: TextScaler.linear(1.4)),
                  child: child!),
              home: const PidModelPage())));
      await t.pumpAndSettle();
      await openReader(t);
      final title = t.getRect(keyOf('pid-edit-title'));
      final top = t.getBottomLeft(find.byType(AppBar)).dy;
      expect(title.bottom <= top || title.top >= top, isTrue,
          reason: 'partly hidden title $title below $top');
      await searchReader(t, 'DN 40');
      final next = find.byTooltip('Następny wynik');
      expect(next.hitTestable(), findsOneWidget);
      final viewer = find.byType(InteractiveViewer);
      expect(t.getCenter(viewer).dy, inInclusiveRange(top, size.height));
      final transform =
          t.widget<InteractiveViewer>(viewer).transformationController!;
      final original = transform.value.clone();
      await t.tap(next);
      await t.pumpAndSettle();
      expect(transform.value, isNot(original));
      if (size.width < size.height) {
        t.view.physicalSize = const Size(640, 320);
        await t.pumpAndSettle();
      }
      expect(t.getCenter(viewer).dy, inInclusiveRange(top, 320));
      expect(next.hitTestable(), findsOneWidget);
    });
  }
}
