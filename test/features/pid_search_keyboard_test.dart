import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

Widget keyboardReader() {
  final pixels = img.encodePng(img.Image(width: 640, height: 480));
  return Scaffold(
      body: ListView(children: [
    PidPhotoReader(
        drawing: PidDrawing(640, 480, pixels, const []),
        parts: const [],
        notes: [
          PidNote('PUMP 26', const Rect.fromLTRB(19, 15, 160, 40)),
          PidNote('CW-731', const Rect.fromLTRB(90, 85, 180, 115)),
          PidNote('CW-731', const Rect.fromLTRB(470, 410, 590, 440)),
        ],
        onPart: (_) {},
        onUnknown: (_) {},
        onNote: (_) {})
  ]));
}

Future<void> typeCode(WidgetTester t, double inset) async {
  await t.pumpAndSettle();
  await t.tap(find.byKey(const Key('pid-photo-search')));
  await t.pumpAndSettle();
  t.view.viewInsets = FakeViewPadding(bottom: inset);
  await t.pumpAndSettle();
  await t.enterText(find.byType(TextField), 'CW731');
  await t.pumpAndSettle();
}

void main() {
  for (final size in [const Size(320, 580), const Size(640, 320)]) {
    testWidgets(
        'a fitter can see the first repeated label above the keyboard at $size',
        (t) async {
      SharedPreferences.setMockInitialValues({});
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              theme: buildAppTheme(),
              builder: (c, child) => MediaQuery(
                  data: MediaQuery.of(c)
                      .copyWith(textScaler: TextScaler.linear(1.45)),
                  child: child!),
              home: keyboardReader())));
      final bottom = size.height > 400 ? 340.0 : 170.0;
      await typeCode(t, bottom);
      expect(find.text('CW-731').first.hitTestable(), findsOneWidget);
      expect(t.getBottomLeft(find.text('CW-731').first).dy,
          lessThanOrEqualTo(size.height - bottom));
      expect(t.testTextInput.isVisible, isTrue);
      await t.tap(find.byTooltip('Schowaj klawiaturę'));
      await t.pumpAndSettle();
      expect(t.testTextInput.isVisible, isFalse);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(find.text('CW-731'), findsNWidgets(2));
      expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
          'CW731');
      await t.tap(find.text('CW-731').last);
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
    });
  }
}
