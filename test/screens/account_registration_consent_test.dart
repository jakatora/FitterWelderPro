import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cut_list_app/screens/account_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/chat_service.dart';
import 'package:cut_list_app/services/user_profile.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/widgets/community_gate.dart';
import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/legal/legal_texts.dart';
import 'package:cut_list_app/i18n/app_language.dart';

void main() {
  for (final chosenName in ['', 'Łucja Nowak']) {
    testWidgets('registration and chat share the same name ($chosenName)',
        (t) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});

      FeedbackConsent.instance.resetForTest();
      final requests = <http.Request>[];
      final account = AccountService.forTesting(MockClient((r) async {
        requests.add(r);
        return http.Response(
            jsonEncode({
              'token': 'fixture-token',
              'account': {
                'id': 'fixture-account',
                'email': 'fixture@example.com',
                'displayName': jsonDecode(r.body)['displayName'],
                'role': 'user'
              }
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }));
      AccountService.instance = account;
      await t.runAsync(() async {
        await account.load();

        await FeedbackConsent.instance.isGranted();
      });
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child:
              const MaterialApp(home: AccountScreen(initialRegister: true))));
      await t.pumpAndSettle();
      Finder field(String label) => find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label);
      await t.enterText(field('E-mail'), 'fixture@example.com');
      await t.enterText(field('Hasło'), 'fixture-password');
      expect(find.byType(TextFormField), findsNWidgets(3));
      if (chosenName.isNotEmpty) {
        await t.enterText(field('Podpis na czacie (opcjonalnie)'), chosenName);
      }
      final create = find.widgetWithText(FilledButton, 'Załóż konto');
      await t.ensureVisible(create);
      await t.tap(create);
      await t.pumpAndSettle();
      expect(requests, isEmpty);
      expect(
          find.text('Przeczytaj i zaakceptuj zasady konta.'), findsOneWidget);
      await t.ensureVisible(find.text('Regulamin'));
      await t.tap(find.text('Regulamin'));
      await t.pumpAndSettle();
      expect(find.text('Aktualizacja: $kLegalUpdated'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await t.ensureVisible(find.byType(CheckboxListTile));
      await t.tap(find.byType(CheckboxListTile));
      await t.pump();
      await t.ensureVisible(create);
      await t.tap(create);
      for (var i = 0; i < 10 && account.account == null; i++) {
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(requests, hasLength(1));
      expect(requests.single.url.path, endsWith('/register'));
      final stored = jsonDecode(requests.single.body)['displayName'];
      expect(
          stored,
          chosenName.isEmpty
              ? matches(RegExp(r'^FWP-[0-9a-f]{12}$'))
              : equals(chosenName));
      expect(await ChatService.instance.getNickname(), stored);
      expect(await UserProfileService.instance.get(), isNull);
      await LegalConsent.instance.accept();
      final accountContext = t.element(find.byType(AccountScreen));
      expect(await ensureCommunityAccess(accountContext), isTrue);
      expect(find.byType(AccountScreen), findsOneWidget);
      expect(jsonDecode(requests.single.body)['legalVersion'], kLegalVersion);
      expect(account.account!['id'], 'fixture-account');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
      'Zgoda dotyczy jednej rejestracji, po wylogowaniu brak danych poprzednika',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    FeedbackConsent.instance.resetForTest();
    final actions = <String>[];
    final account = AccountService.forTesting(MockClient((r) async {
      actions.add(r.url.pathSegments.last);
      return http.Response(
          jsonEncode({
            'token': 'fixture-token',
            'account': {
              'id': 'abc',
              'email': 'fixture@example.com',
              'displayName': 'Zofia',
              'role': 'user'
            }
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    AccountService.instance = account;
    await account.load();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 740);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: AccountScreen(initialRegister: true))));
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextFormField).at(0), 'fixture@example.com');
    await t.enterText(find.byType(TextFormField).at(1), 'fixture-password');
    await t.enterText(find.byType(TextFormField).at(2), 'Zofia');
    final create = find.widgetWithText(FilledButton, 'Załóż konto');
    await tap(create);
    expect(actions, isEmpty);
    final policy = find.byType(CheckboxListTile);
    final notice = find.text('Przeczytaj i zaakceptuj zasady konta.');
    expect(find.descendant(of: policy, matching: notice), findsOneWidget);
    expect(t.getBottomLeft(notice).dy, lessThan(740));
    await tap(policy);
    expect(notice, findsNothing);
    await tap(create);
    expect(find.text('Zalogowano').hitTestable(), findsOneWidget);
    await tap(find.text('Wyloguj się'));
    expect(actions, ['register', 'logout']);
    expect(find.text('Logowanie').hitTestable(), findsOneWidget);
    expect(find.byType(TextFormField), findsNWidgets(2));
    await tap(find.text('Utwórz konto'));
    expect(t.widget<CheckboxListTile>(policy).value, isFalse);
    for (final field in t.widgetList<TextField>(find.byType(TextField))) {
      expect(field.controller!.text, isEmpty);
    }
    expect(notice, findsNothing);
  });

  testWidgets(
      'Zapis profilu po utracie sieci zachowuje zawód, proces i widoczność',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    FeedbackConsent.instance.resetForTest();
    final saved = <Map<String, dynamic>>[];
    final account = AccountService.forTesting(MockClient((r) async {
      if (r.method == 'PUT') {
        saved.add(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
        if (saved.length == 1) throw http.ClientException('offline');
      }
      return http.Response(
          jsonEncode({
            'token': 'fixture-token',
            'account': {
              'id': 'abc',
              'email': 'abc@example.com',
              'displayName': 'Test',
              'role': 'user',
              if (saved.isNotEmpty) ...saved.last
            }
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    AccountService.instance = account;
    await account.signIn('abc@example.com', 'fixture-password');
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: AccountScreen())));
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextFormField).at(1), 'Monter');
    await tap(find.text('141 · TIG'));
    await tap(find.byType(SwitchListTile).last);
    await tap(find.text('Zapisz profil'));
    expect(find.text('Monter'), findsOneWidget);
    expect(find.text('Profil zapisany'), findsNothing);
    expect(find.text('Ponów zapis profilu').hitTestable(), findsOneWidget);
    await tap(find.text('Ponów zapis profilu'));
    expect(saved, hasLength(2));
    expect(saved[0], saved[1]);
    expect(account.account!['processes'], ['141']);
    expect(account.account!['publicProfile'], true);
    expect(account.account!['profession'], 'Monter');
    expect(find.text('Profil zapisany'), findsOneWidget);
    expect(find.text('Ponów zapis profilu'), findsNothing);
  });
}
