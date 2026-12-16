import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_valve_source_view.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('camera close-up preserves the printed ID and both valve ports',
      (t) async {
    const evidence = Rect.fromLTRB(614.4, 208, 716.8, 348.8);
    const valve = PipeTrace(636.8, 326, 716.8, 326, TraceInk.symbol,
        PidInfo(kind: PidKind.valve, tag: 'V-41', evidence: evidence));
    late Rect crop;
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: Scaffold(
                body: PidValveSourceView(
                    part: valve,
                    preview: (box, turns, height) {
                      crop = box;
                      return SizedBox(height: height);
                    })))));
    for (var i = 0; i < 4; i++) {
      expect(crop.contains(evidence.inflate(5).topLeft), isTrue);
      expect(crop.contains(evidence.inflate(5).bottomRight), isTrue);
      expect(crop.contains(const Offset(600, 326)), isTrue);
      expect(crop.contains(const Offset(748, 326)), isTrue);
      await t.tap(find.byIcon(Icons.rotate_right));
      await t.pumpAndSettle();
    }
  });
  for (final vertical in [false, true]) {
    testWidgets(
        'Entire printed tag remains in the crop after turning a valve (vertical $vertical)',
        (t) async {
      final valve = vertical
          ? const PipeTrace(500, 300, 500, 340, TraceInk.symbol)
          : const PipeTrace(480, 320, 520, 320, TraceInk.symbol);
      // The 1000 x 700 gallery sheet places the label about one symbol
      // length away. Check the outside corners, not only the text centre.
      final corners = vertical
          ? const [Offset(454, 289), Offset(546, 351)]
          : const [Offset(469, 274), Offset(531, 366)];
      late Rect crop;
      late int rotation;
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.en),
          child: MaterialApp(
              home: Scaffold(
                  body: PidValveSourceView(
            part: valve,
            preview: (box, turns, height) {
              crop = box;
              rotation = turns;
              return SizedBox(height: height);
            },
          )))));
      final first = crop;
      for (var i = 0; i < 4; i++) {
        expect(crop, first);
        expect(rotation, ((vertical ? 1 : 0) + i) % 4);
        for (final corner in corners) {
          expect(crop.contains(corner), isTrue,
              reason: '$corner clipped by $crop');
        }
        await t.tap(find.byIcon(Icons.rotate_right));
        await t.pumpAndSettle();
      }
    });
  }
}
