import 'package:cut_list_app/features/pid_model/pid_editor.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/theme/app_theme.dart';
import '../support/workshop_fonts.dart';

void main() {
  setUpAll(loadWorkshopFonts);
  for (final lang in [AppLanguage.pl, AppLanguage.en]) {
    testWidgets(
        'large labels and invalid DN stay readable on a short phone, $lang',
        (t) async {
      final pl = lang == AppLanguage.pl;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 556);
      addTearDown(t.view.reset);
      PidInfo? saved;
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(lang),
          child: MaterialApp(
              theme: buildAppTheme(),
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(1.5)),
                  child: child!),
              home: Builder(
                  builder: (ctx) => Scaffold(
                      body: TextButton(
                          onPressed: () async {
                            saved = await showDialog<PidInfo>(
                                context: ctx,
                                builder: (_) => const PidEditor(
                                    PidInfo(kind: PidKind.valve, tag: 'V41')));
                          },
                          child: const Text('edit')))))));
      await t.tap(find.text('edit'));
      await t.pumpAndSettle();
      final fields = find.byType(TextFormField);
      final dn = fields.at(3);
      final errors = <String>[];
      for (final p in t.renderObjectList<RenderParagraph>(
          find.descendant(of: fields, matching: find.byType(RichText)))) {
        if (p.didExceedMaxLines) errors.add(p.text.toPlainText());
      }
      expect(errors, isEmpty);
      Future<void> put(Finder f, String text) async {
        await t.ensureVisible(f);
        await t.enterText(f, text);
        await t.pumpAndSettle();
      }

      await put(fields.at(0), '010-X');
      await put(fields.at(1), 'V-41');
      await put(dn, '5O');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(
          t.element(find.byType(DropdownButtonFormField<PidKind>)),
          alignment: 0);
      await t.pumpAndSettle();
      expect(dn.hitTestable(), findsNothing);
      final save = find.text(pl ? 'Zapisz' : 'Save');
      await t.tap(save);
      await t.pumpAndSettle();
      expect(saved, isNull);
      final error = find
          .text(pl ? 'Wpisz rozmiar DN, np. 50.' : 'Enter a DN size, e.g. 50.');
      expect(error.hitTestable(), findsOneWidget);
      await put(dn, '50');
      await t.tap(save);
      await t.pumpAndSettle();
      expect([saved?.article, saved?.tag, saved?.dn], ['010-X', 'V-41', '50']);
      expect(saved?.valveType, ValveType.unknown);
      expect(t.takeException(), isNull);
    });
  }
}
