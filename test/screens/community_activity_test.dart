import 'dart:convert';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/community_activity_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';

void main() {
  testWidgets('aktywność otwiera właściwy wpis i zapisuje wybór powiadomień',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    await seedSignedInAccount();
    var seen = false, likes = true, opened = 0;
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final path = r.url.path;
      if (path.endsWith('/read')) {
        expect(jsonDecode(r.body)['ids'], [48]);
        seen = true;
        return http.Response('{"ok":true}', 200);
      }
      if (path.endsWith('/settings')) {
        if (r.method == 'POST') {
          final body = jsonDecode(r.body);
          expect(body['kind'], 'like');
          likes = body['enabled'];
        }
        return http.Response(
            jsonEncode({
              'settings': {'like': likes}
            }),
            200);
      }
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'items': [
              {
                'id': 48,
                'kind': 'comment',
                'created_at': 1796292840000,
                'author_id': 'a1',
                'name': 'Anna Mazur',
                'post_id': 17,
                'seen': seen
              },
              {
                'id': 47,
                'kind': 'invite',
                'created_at': 1796292000000,
                'author_id': 'a2',
                'name': 'Jan Kowal',
                'post_id': null,
                'seen': false
              },
              {
                'id': 46,
                'kind': 'published',
                'created_at': 1796289720000,
                'author_id': 'a3',
                'name': 'Ola',
                'post_id': 17,
                'seen': true
              },
            ]
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: CommunityActivityScreen(openPost: (id) async {
              opened = id;
            }))));
    await t.pumpAndSettle();
    expect(find.text('Jan Kowal wysyła zaproszenie do kontaktów'), findsOneWidget);
    await t.tap(find.text('Anna Mazur komentuje Twój wpis'));
    await t.pumpAndSettle();
    expect(opened, 17);
    expect(seen, true);
    await t.tap(find.byTooltip('Ustawienia powiadomień'));
    await t.pumpAndSettle();
    await t.tap(find.text('Polubienia moich wpisów'));
    await t.pumpAndSettle();
    expect(likes, false);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Ustawienia powiadomień'));
    await t.pumpAndSettle();
    expect(
        t
            .widget<SwitchListTile>(
                find.widgetWithText(SwitchListTile, 'Polubienia moich wpisów'))
            .value,
        false);
  });
}
