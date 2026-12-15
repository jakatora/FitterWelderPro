// Polityka w aplikacji musi mówić to samo, co strona /privacy backendu
// (backend/src/routes/publicPages.js) — i to, co aplikacja naprawdę robi po
// zmianie z 2026-09-24: sekret instalacji, skróty IP, rejestracja dopiero przy
// czacie, usuwanie danych z serwera przyciskiem w profilu.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/config/app_links.dart';
import 'package:cut_list_app/config/backend_config.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/legal/legal_texts.dart';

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

void main() {
  testWidgets('Prywatny załącznik jest opisany osobno od tablicy w obu językach', (t) async {
    final pl = _all(await _build(t, AppLanguage.pl, privacyPolicy));
    final en = _all(await _build(t, AppLanguage.en, privacyPolicy));
    expect(pl, contains('Zdjęcie zobaczy tylko administrator'));
    expect(pl, contains('po 180 dniach'));
    expect(en, contains('It stays out of email and Community ideas'));
    expect(en, contains('after 180 days'));
  });

  test('wersja i data zasad przekazywanych przy rejestracji', () {
    expect(kLegalVersion, 8);
    expect(kLegalUpdated, '2026-12-16');
  });

  testWidgets('polityka PL: skaner rysunków — serwer, Anthropic, bez zapisu',
      (tester) async {
    final text = _all(await _build(tester, AppLanguage.pl, privacyPolicy));
    expect(text, contains('Skaner rysunków'));
    expect(text, contains('Anthropic'));
    expect(text, contains('Serwer nie zapisuje zdjęcia ani wyniku'));
    expect(text, contains('dzienny limit'));
    // Dawna polityka twierdziła, że skaner jest wyłączony — już nie jest.
    expect(text, isNot(contains('skaner rysunków są w tej wersji WYŁĄCZONE')));
  });

  testWidgets('polityka PL opisuje widoczność wpisów i powiadomienia', (tester) async {
    final text = _all(await _build(tester, AppLanguage.pl, privacyPolicy));
    expect(text, contains('Wpisy, dołączone zdjęcia i komentarze z nazwą z konta są publiczne'));
    expect(text, contains('Powiadomienia i zaproszenia są widoczne na Twoim koncie'));
    expect(text, contains('Jeśli włączysz powiadomienia telefonu, serwer zapisze token urządzenia'));
    expect(text, contains('wyłączenie powiadomień'));
    expect(text, contains('prywatnie właścicielowi'));
    expect(text, contains('po Twojej zgodzie i ocenie administratora'));
    expect(text, contains('starsze niż miesiąc kalendarzowy'));
    expect(text, contains('nie obejmuje wpisów na tablicy ani komentarzy'));
  });

  testWidgets('polityka EN opisuje skaner, widoczność zdjęć i dobrowolny push', (tester) async {
    final text = _all(await _build(tester, AppLanguage.en, privacyPolicy));
    expect(text, contains('The server does not store the photo or the result'));
    expect(text, contains('daily limit'));
    expect(text, contains('Posts, attached photos and comments are public'));
    expect(text, contains('after your consent and administrator approval'));
    expect(text, contains('Notifications and contact invitations appear in your account'));
    expect(text, contains('If you enable phone notifications, the server stores a device token'));
    expect(text, contains('turn off phone notifications'));
    expect(text, contains('privately to the owner'));
    expect(text, contains('older than one calendar month'));
    expect(text, contains('does not apply to board posts or comments'));
  });

  testWidgets('regulamin: wyniki skanera i asystenta trzeba sprawdzić',
      (tester) async {
    final pl = _all(await _build(tester, AppLanguage.pl, termsOfUse));
    expect(pl, contains('Skaner rysunków'));
    expect(pl, contains('niepewne wartości'));
    final en = _all(await _build(tester, AppLanguage.en, termsOfUse));
    expect(en, contains('Drawing scanner'));
  });

  test('adresy dla sklepów wskazują dedykowany backend', () {
    expect(AppLinks.privacyPolicyUrl, '${BackendConfig.baseUrl}/privacy');
    expect(AppLinks.dataDeletionUrl, '${BackendConfig.baseUrl}/data-deletion');
    expect(AppLinks.privacyPolicyUrl, startsWith('https://'));
  });

  testWidgets('polityka PL: dane techniczne, sekret, rejestracja, usuwanie',
      (tester) async {
    final text = _all(await _build(tester, AppLanguage.pl, privacyPolicy));
    expect(text, contains('Dane techniczne na serwerze'));
    expect(text, contains('skrót (HMAC)'));
    expect(text, contains('usuwane po 2 dobach'));
    expect(text, contains('sekret instalacji'));
    expect(text, contains('nieodwracalny skrót'));
    expect(text, contains('dopiero wtedy, gdy'));
    expect(text, contains('Profil → „Usuń moje dane"'));
    expect(text, contains(AppLinks.supportEmail));
    expect(text, contains('art. 6 ust. 1 lit. f RODO'));
  });

  testWidgets('polityka EN mówi to samo', (tester) async {
    final text = _all(await _build(tester, AppLanguage.en, privacyPolicy));
    expect(text, contains('Technical data on the server'));
    expect(text, contains('one-way hash (HMAC)'));
    expect(text, contains('installation secret'));
    expect(text, contains('only when you'));
    expect(text, contains('Profile → "Delete my data"'));
    expect(text, contains('Art. 6(1)(f) GDPR'));
  });

  testWidgets('regulamin: „Usuń moje dane" usuwa też z serwera',
      (tester) async {
    final pl = _all(await _build(tester, AppLanguage.pl, termsOfUse));
    expect(pl, contains('usuwa Twoje dane z serwera'));
    final en = _all(await _build(tester, AppLanguage.en, termsOfUse));
    expect(en, contains('deletes your data from the server'));
  });
}
