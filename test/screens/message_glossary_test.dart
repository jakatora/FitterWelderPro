import 'dart:convert';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const post =
      'Kugelhahn DN50, Rohrbogen, Flansch. Die Naht ist bereit zur Abnahme.';
  final calls = <http.Request>[];
  String body = post;
  Map<String, dynamic> message(String room) => {
        'room': room,
        'id': room == 'board' ? 17 : 18,
        'nickname': 'Andreas',
        'text': room == 'board' ? body : 'De las is klaar voor inspectie.',
        'created_at': '2026-12-15T10:00:00Z',
        'device_id': 'd17',
        'author_id': 'a_17',
        'mine': false,
        'comments': 1
      };
  Future<void> prepare() async {
    SharedPreferences.setMockInitialValues({});
    PremiumService.instance.resetForTest();
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    LegalConsent.instance.resetForTest();
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    calls.clear();
    body = post;
    ApiClient.instance.debugSetClient(MockClient((r) async {
      calls.add(r);
      final room = r.url.queryParameters['room'] ?? 'board';
      return http.Response.bytes(
          utf8.encode(jsonEncode(r.url.path.endsWith('/chat/messages')
              ? {
                  'messages': [message(room)]
                }
              : {'registered': true, 'author_id': 'a_me'})),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
  }

  tearDown(() => ApiClient.instance.debugSetClient(null));
  final actions = find.byKey(const ValueKey('board-actions-17'));
  Future<void> press(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> board(WidgetTester t, {String source = post}) async {
    await prepare();
    body = source;
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(), home: const CommunityBoardScreen())));
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t) async {
    await press(t, actions);
    await press(t, find.text('Przetłumacz terminy'));
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  }

  testWidgets(
      'post glossary switches languages without uploading or storing message text',
      (t) async {
    await board(t);
    calls.clear();
    await open(t);
    expect(find.text('Zawór kulowy'), findsOneWidget);
    for (final e in {
      'en': 'Ball valve',
      'de': 'Kugelhahn',
      'nl': 'Kogelkraan',
      'no': 'Kuleventil',
      'pl': 'Zawór kulowy'
    }.entries) {
      await press(t, find.byKey(ValueKey('message-lang-${e.key}')));
      expect(find.text(e.value), findsWidgets);
    }
    expect(calls, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(
        prefs
            .getKeys()
            .any((k) => prefs.get(k).toString().contains('Kugelhahn')),
        false);
    await t.pageBack();
    await t.pumpAndSettle();
    await open(t);
    expect(find.text(post), findsOneWidget);
    await AccountService.instance.forgetSession();
    await t.pumpAndSettle();
    expect(find.text(post), findsNothing);
    expect(find.text('Zawór kulowy'), findsNothing);
    await close(t);
  });
  testWidgets('comment actions explain a complete site phrase', (t) async {
    await board(t);
    await press(t, find.text('Komentarze · 1'));
    await press(t, find.byKey(const ValueKey('chat-actions-18')));
    await press(t, find.text('Przetłumacz terminy'));
    expect(find.text('Spoina gotowa do odbioru.'), findsOneWidget);
    await close(t);
  });
  for (final block in [true, false]) {
    testWidgets('hiding a post closes its glossary content, block=$block',
        (t) async {
      await board(t);
      await open(t);
      if (block) {
        await BlockedUsers.instance.block('a_17', 'Andreas');
      } else {
        await ReportedMessages.instance.add(17);
      }
      await t.pumpAndSettle();
      expect(find.text(post), findsNothing);
      expect(find.text('Wiadomość jest niedostępna.'), findsOneWidget);
      await close(t);
    });
  }
  testWidgets('unrecognized messages can open the full dictionary', (t) async {
    await board(t, source: 'ABC123?');
    await open(t);
    expect(find.textContaining('Brak dokładnego dopasowania'), findsOneWidget);
    await press(t, find.text('Otwórz pełny słownik'));
    expect(find.byType(TextField), findsWidgets);
    await close(t);
  });
}
