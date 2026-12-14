// Kolano segmentowe: ekran liczy na żywo, szablon PDF się renderuje.

import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:cut_list_app/domain/fitter/mitre_bend.dart';
import 'package:cut_list_app/features/mitre_bend/mitre_bend_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/wrap_template_pdf.dart';
import 'package:cut_list_app/widgets/readout.dart';

void main() {
  Future<void> pump(WidgetTester tester,
      {AppLanguage lang = AppLanguage.pl,
      double textScale = 1.0,
      double dpr = 1}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(lang),
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const MitreBendPage(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('domyślnie DN150, 90°, 3 spoiny → cięcie 15°', (tester) async {
    await pump(tester);
    Finder hot(String v) =>
        find.descendant(of: find.byType(Readout), matching: find.text(v));
    expect(hot('15'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mitre-welds-4')));
    await tester.pump();
    expect(hot('11,25'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mitre-welds-1')));
    await tester.pump();
    // Jedno cięcie przy odcinku prostym 0 — komunikat zamiast wyniku.
    expect(
        find.textContaining('odcinek prosty musi być dłuższy'), findsOneWidget);
  });

  testWidgets('za mały promień — komunikat, bez wyniku', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('mitre-r-mm')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('mitre-radius')), '50');
    await tester.pump();
    expect(find.textContaining('Promień musi być większy'), findsOneWidget);
    expect(find.byKey(const ValueKey('mitre-pdf')), findsNothing);
  });

  testWidgets('wąski ekran, tekst ×1,3, wersja EN — bez wyjątków',
      (tester) async {
    await pump(tester, lang: AppLanguage.en, textScale: 1.3, dpr: 3);
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('mitre-pdf')), findsOneWidget);
  });

  testWidgets('ręczny promień przejmuje wybrane 3 × OD, także po zmianie DN',
      (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('mitre-r-3.0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mitre-r-mm')));
    await tester.pumpAndSettle();
    final radius = find.byKey(const ValueKey('mitre-radius'));
    expect(tester.widget<TextField>(radius).controller!.text, '504,9');
    await tester.enterText(radius, '410');
    await tester.tap(find.byKey(const ValueKey('mitre-r-2.0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('mitre-od')), '114,3');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mitre-r-mm')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(radius).controller!.text, '228,6');
  });

  testWidgets('brak, uszkodzony lub ujemny odcinek usuwa wynik i druk',
      (tester) async {
    await pump(tester);
    final field = find.byKey(const ValueKey('mitre-tangent'));
    for (final value in ['-15', '1,,3', '']) {
      await tester.enterText(field, value);
      await tester.pumpAndSettle();
      expect(find.byType(Readout), findsNothing, reason: value);
      expect(find.byKey(const ValueKey('mitre-pdf')), findsNothing);
    }
    await tester.enterText(field, '0');
    await tester.pumpAndSettle();
    expect(find.byType(Readout), findsOneWidget);
  });

  testWidgets('liczba arkuszy przed drukiem i blokada poza limitem',
      (tester) async {
    await pump(tester);
    await tester.drag(find.byType(ListView), const Offset(0, -3200));
    await tester.pumpAndSettle();
    expect(find.textContaining('Arkusze A4 do sklejenia'), findsOneWidget);
    expect(find.textContaining('3 × 1'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, 3200));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('mitre-od')), '3000');
    await tester.drag(find.byType(ListView), const Offset(0, -3200));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mitre-pdf')), findsNothing);
    expect(find.textContaining('222'), findsOneWidget);
    expect(find.textContaining('100 arkuszy'), findsOneWidget);
  });

  testWidgets('zmiana spoiny przy otwartym zapisie PDF chroni poprzedni plik',
      (tester) async {
    // Use the real generator and delivery service, substituting only the native dialog.
    final picker = _WaitingPicker();
    final dir = Directory.systemTemp.createTempSync('mitre-save-');
    final existing = File('${dir.path}/old.pdf')..writeAsStringSync('previous');
    FilePicker.platform = picker;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pump(tester);
      tester.view.physicalSize = const Size(1024, 3800);
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('mitre-pdf'));
      await tester.tap(button);
      for (var n = 0; n < 150 && !picker.opened; n++) {
        await tester.pump(const Duration(milliseconds: 25));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)));
      }
      expect(picker.opened, isTrue);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('mitre-welds-4')));
      await tester.pump();
      picker.reply.complete(existing.path);
      await tester.pumpAndSettle();
      expect(find.textContaining('Wygeneruj PDF ponownie'), findsOneWidget);
      expect(existing.readAsStringSync(), 'previous');
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      if (!picker.reply.isCompleted) picker.reply.complete(null);
      if (existing.existsSync()) existing.deleteSync();
      dir.deleteSync();
    }
  });

  test('szablon PDF: kafle i podziałki, DN600 mieści się w limicie', () async {
    pw.Font font(String f) => pw.Font.ttf(
        ByteData.sublistView(File('assets/fonts/$f').readAsBytesSync()));
    final r = computeMitreBend(const MitreBendInput(
        odMm: 610, bendAngleDeg: 90, welds: 4, radiusMm: 915))!;
    final layout = WrapTileLayout(r.circumferenceMm, r.cutDropMm);
    expect(layout.columns, greaterThan(1));
    expect(WrapTileLayout.wrapGrid(r.circumferenceMm, r.cutDropMm),
        (columns: layout.columns, rows: layout.rows));
    final visited = <double>[];
    final bytes = await buildWrapTemplatePdf(
      WrapTemplateSpec(
        title: 'Test',
        summaryLines: const ['OD 610'],
        stripLengthMm: r.circumferenceMm,
        maxDepthMm: r.cutDropMm,
        depthAt: (x) {
          visited.add(x);
          return r.pointAt(x / r.circumferenceMm * 360).offsetMm;
        },
        tableHeaders: const ['a', 'b'],
        tableRows: const [
          ['1', '2']
        ],
        instructions: const ['x'],
        note: 'n',
        tileHint: 'h',
      ),
      font: font('Roboto-Regular.ttf'),
      bold: font('Roboto-Bold.ttf'),
      en: false,
      generatedAt: DateTime(2026, 10, 17),
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    // Last sample of the last full-scale sheet must close the seam exactly.
    expect(visited.last, r.circumferenceMm);
  });
}

class _WaitingPicker extends FilePicker {
  final reply = Completer<String?>();
  bool opened = false;

  @override
  Future<String?> saveFile(
      {String? dialogTitle,
      String? fileName,
      String? initialDirectory,
      FileType type = FileType.any,
      List<String>? allowedExtensions,
      Uint8List? bytes,
      bool lockParentWindow = false}) {
    opened = true;
    return reply.future;
  }
}
