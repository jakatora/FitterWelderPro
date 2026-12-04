// Spójność tekstów prawnych z tym, co aplikacja NAPRAWDĘ robi (przegląd G6,
// 2026-09-26):
//   • polityka nie może mówić, że imię i nazwisko „nie opuszczają
//     urządzenia", skoro czat wysyła je z każdą wiadomością;
//   • „usuwają się z odinstalowaniem" musi uwzględniać kopię zapasową
//     Androida (manifest ma allowBackup z regułami — patrz
//     test/store/privacy_manifests_test.dart);
//   • regulamin i zgoda nie obiecują moderacji, której nie ma („24 h",
//     „odbieramy dostęp") — backend ukrywa wiadomości (automatycznie po 3
//     zgłoszeniach i ręcznie w panelu) i usuwa dane, ale nie banuje;
//   • zgoda dla asystenta mówi o asystencie (treść pytań → Anthropic), a nie
//     o czacie pod nazwiskiem.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/legal/legal_texts.dart';
import 'package:cut_list_app/screens/consent_screen.dart';
import 'package:cut_list_app/services/legal_consent.dart';

Future<LegalDocument> _build(
  WidgetTester tester,
  AppLanguage language,
  LegalDocument Function(BuildContext) doc,
) async {
  late LegalDocument out;
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(language),
    child: Builder(builder: (c) {
      out = doc(c);
      return const SizedBox.shrink();
    }),
  ));
  return out;
}

String _all(LegalDocument d) =>
    [d.intro, for (final s in d.sections) '${s.heading}\n${s.body}'].join('\n');

LegalSection _section(LegalDocument d, String heading) =>
    d.sections.firstWhere((s) => s.heading == heading);

void main() {
  group('polityka: co zostaje na telefonie, a co wychodzi', () {
    testWidgets('privacy describes the scanner without offering AI chat', (tester) async {
      final pl = _all(await _build(tester, AppLanguage.pl, privacyPolicy));
      final en = _all(await _build(tester, AppLanguage.en, privacyPolicy));
      expect(pl, contains('Anthropic'));
      expect(en, contains('Anthropic'));
      expect(pl, isNot(contains('Zanim zadasz pytanie asystentowi')));
      expect(en, isNot(contains('web search query')));
    });
    testWidgets('PL: imię i nazwisko nie są na liście „nie opuszczają"',
        (tester) async {
      final doc = await _build(tester, AppLanguage.pl, privacyPolicy);
      final stays = _section(doc, 'Co zostaje na Twoim telefonie').body;
      expect(stays, isNot(contains('Te dane nie opuszczają urządzenia')));
      // Imię jest wymienione — ale z zastrzeżeniem, że czat je wysyła.
      expect(stays, contains('Wiadomości na czacie pokazują publiczny podpis z konta'));
      final chat = _section(doc, 'Co wysyłamy, gdy piszesz na czacie').body;
      expect(chat, contains('Twój publiczny podpis z konta'));
    });

    testWidgets('EN: the name is not listed as never leaving the device',
        (tester) async {
      final doc = await _build(tester, AppLanguage.en, privacyPolicy);
      final stays = _section(doc, 'What stays on your phone').body;
      expect(stays, isNot(contains('never leaves the device')));
      expect(stays, contains('Chat messages show your account display name'));
    });

    testWidgets('kopia zapasowa Androida opisana; bez tożsamości instalacji',
        (tester) async {
      final pl = _all(await _build(tester, AppLanguage.pl, privacyPolicy));
      expect(pl, contains('kopię zapasową Androida'));
      expect(pl, contains('identyfikatora ani sekretu instalacji'));
      expect(pl, isNot(contains('Usuwają się razem z odinstalowaniem')));
      final en = _all(await _build(tester, AppLanguage.en, privacyPolicy));
      expect(en, contains('Android backup'));
      expect(en, contains('installation identifier or secret'));
    });

    testWidgets('usuwanie danych wymienia zgodę skanera i historię asystenta',
        (tester) async {
      final pl = _all(await _build(tester, AppLanguage.pl, privacyPolicy));
      expect(pl, contains('zgodę na wysyłkę zdjęć do skanera'));
      expect(pl, contains('historię ze starszych wersji'));
    });
  });

  group('moderacja: bez obietnic ponad to, co jest', () {
    testWidgets('regulamin PL/EN bez „24 h" i „odbieramy dostęp"',
        (tester) async {
      final pl = _all(await _build(tester, AppLanguage.pl, termsOfUse));
      expect(pl, isNot(contains('24 godzin')));
      expect(pl, isNot(contains('odbieramy dostęp')));
      expect(pl, isNot(contains('zwrotu')));
      expect(pl, contains('po 3 zgłoszeniach'));
      final en = _all(await _build(tester, AppLanguage.en, termsOfUse));
      expect(en, isNot(contains('24 hours')));
      expect(en, isNot(contains('lose access')));
      expect(en, contains('after 3 reports'));
    });

    testWidgets('zgoda czatu bez „24 godziny"', (tester) async {
      SharedPreferences.setMockInitialValues({});
      LegalConsent.instance.resetForTest();
      await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: ConsentScreen(onAccepted: () {})),
      ));
      await tester.pump();
      expect(find.textContaining('24 godzin'), findsNothing);
      expect(find.textContaining('po 3 zgłoszeniach'), findsOneWidget);
    });
  });

  group('treść zgody zależy od funkcji', () {
    Future<void> pumpConsent(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      LegalConsent.instance.resetForTest();
      await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
          home: ConsentScreen(onAccepted: () {}),
        ),
      ));
      await tester.pump();
    }

    testWidgets('czat: publiczny pseudonim i prywatny e-mail', (tester) async {
      await pumpConsent(tester);
      expect(find.textContaining('podpis z Twojego konta'),
          findsOneWidget);
      expect(find.textContaining('Anthropic'), findsNothing);
    });
  });
}
