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
}
