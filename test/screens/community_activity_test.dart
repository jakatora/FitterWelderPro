import 'dart:convert';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/community_activity_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/community_push.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';

void main() {
  test('numer zdarzenia w wiadomości systemowej', () {
    expect(CommunityPush.activityId({'activity_id': '42'}), 42);
    for (final value in [null, '', -1, 0, '42x', '9007199254740991']) {
      expect(CommunityPush.activityId({'activity_id': value}), isNull);
    }
  });

  for (final scenario in [
    'bieżące',
    'starsze',
    'usunięte',
    'zablokowane',
    'zgłoszone'
  ]) {
    testWidgets('otwarcie z powiadomienia systemowego: $scenario', (t) async {
      SharedPreferences.setMockInitialValues({});
      BlockedUsers.instance.resetForTest();
      ReportedMessages.instance.resetForTest();
      await seedSignedInAccount();
      if (scenario == 'zablokowane') {
        await BlockedUsers.instance.block('a2', 'Jan');
      }
      if (scenario == 'zgłoszone') await ReportedMessages.instance.add(91);
      final opened = <int>[], read = <int>[], cursors = <String?>[];
      Map<String, dynamic> item(int id, int post) => {
            'id': id,
            'kind': 'comment',
            'created_at': 1,
            'author_id': 'a2',
            'name': 'Jan',
            'post_id': post,
            'seen': false,
          };
      ApiClient.instance.debugSetClient(MockClient((request) async {
        if (request.url.path.endsWith('/read')) {
          read.addAll((jsonDecode(request.body)['ids'] as List).cast<int>());
          return http.Response('{}', 200);
        }
        final cursor = request.url.queryParameters['before'];
        cursors.add(cursor);
        return http.Response(
            jsonEncode({
              'items': cursor == null
                  ? [item(50, 90), if (scenario == 'bieżące') item(42, 91)]
                  : [if (scenario != 'usunięte') item(42, 91), item(41, 92)],
              'next': cursor == null && scenario != 'bieżące' ? 50 : null,
            }),
            200);
      }));
      addTearDown(() => ApiClient.instance.debugSetClient(null));
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              home: CommunityActivityScreen(
            initialActivityId: 42,
            openPost: (id) async => opened.add(id),
          ))));
      await t.pumpAndSettle();
      expect(cursors, [null, if (scenario != 'bieżące') '43']);
      final visible = scenario == 'starsze' || scenario == 'bieżące';
      expect(opened, visible ? [91] : isEmpty);
      expect(read, visible ? [42] : isEmpty);
      if (!visible) {
        expect(find.text('To powiadomienie jest już niedostępne.'),
            findsOneWidget);
      }
    });
  }

  testWidgets('zaproszenie otwiera aktualną relację z właściwym autorem',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    await seedSignedInAccount();
    var accepted = false, removed = false;
    ApiClient.instance.debugSetClient(MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/activity')) {
        return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 42,
                  'kind': 'invite',
                  'author_id': 'a2',
                  'name': 'Jan Kowal',
                  'seen': true,
                  'created_at': 1
                }
              ]
            }),
            200);
      }
      if (path.endsWith('/contacts')) {
        return http.Response(
            jsonEncode({
              'contacts': [
                for (final id in ['a1', if (!removed) 'a2'])
                  {
                    'id': 'rel-$id',
                    'author_id': id,
                    'name': 'Jan Kowal',
                    'profession': id == 'a1' ? 'Monter' : 'Spawacz TIG',
                    'outgoing': false,
                    'state': id == 'a2' && accepted ? 'accepted' : 'pending'
                  }
              ]
            }),
            200);
      }
      expect(path, endsWith('/contacts/rel-a2/reply'));
      expect(jsonDecode(request.body)['action'], 'accept');
      accepted = true;
      return http.Response('{}', 200);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: CommunityActivityScreen(
                openPost: (_) async => fail('Unexpected post')))));
    await t.pumpAndSettle();
    final notification = find.text('Jan Kowal wysyła zaproszenie do kontaktów');
    await t.tap(notification);
    await t.pumpAndSettle();
    expect(find.text('Spawacz TIG'), findsOneWidget);
    expect(find.text('Monter'), findsNothing);
    await t.tap(find.text('Akceptuj'));
    await t.pumpAndSettle();
    expect(accepted, isTrue);
    expect(find.text('Kontakty'), findsOneWidget);
    expect(find.text('Akceptuj'), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    removed = true;
    await t.tap(notification);
    await t.pumpAndSettle();
    expect(find.text('Kontakt niedostępny'), findsOneWidget);
    expect(find.text('Monter'), findsNothing);
    expect(find.text('Akceptuj'), findsNothing);
  });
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
    expect(
        find.text('Jan Kowal wysyła zaproszenie do kontaktów'), findsOneWidget);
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
  testWidgets('filtr i odczyt do granicy zachowują nowe powiadomienie',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    await seedSignedInAccount();
    var marked = false;
    ApiClient.instance.debugSetClient(MockClient((r) async {
      if (r.url.path.endsWith('/read-through')) {
        expect(jsonDecode(r.body)['through'], 7);
        marked = true;
        return http.Response('{}', 200);
      }
      final onlyUnread = r.url.queryParameters['filter'] == 'unread';
      final rows = [
        if (marked) (8, 'Nowy', false),
        (7, 'Starszy', marked),
        (6, 'Dawny', true),
      ];
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'unread': 1,
            'through': marked ? 8 : 7,
            'items': [
              for (final (id, name, seen) in rows)
                if (!onlyUnread || !seen)
                  {
                    'id': id,
                    'name': name,
                    'author_id': name,
                    'created_at': 1,
                    'kind': 'comment',
                    'seen': seen,
                    'post_id': 3
                  }
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: CommunityActivityScreen(openPost: (_) async {}))));
    await t.pumpAndSettle();
    expect(find.textContaining('Dawny komentuje'), findsOneWidget);
    await t.tap(find.text('Nieprzeczytane (1)'));
    await t.pumpAndSettle();
    expect(find.textContaining('Dawny komentuje'), findsNothing);
    await t.tap(find.text('Odczytaj wszystkie'));
    await t.pumpAndSettle();
    expect(marked, isTrue);
    expect(find.textContaining('Starszy komentuje'), findsNothing);
    expect(find.textContaining('Nowy komentuje'), findsOneWidget);
    await t.tap(find.text('Wszystkie'));
    await t.pumpAndSettle();
    expect(find.textContaining('Starszy komentuje'), findsOneWidget);
  });

  testWidgets('Ukryte powiadomienia i błąd strony nie oznaczają końca listy',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    await seedSignedInAccount();
    await BlockedUsers.instance.block('a9', 'Adam');
    var offline = true;
    final cursors = <String?>[];
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final cursor = r.url.queryParameters['before'];
      cursors.add(cursor);
      if (cursor == '8' && offline) return http.Response('{}', 503);
      final id = cursor == null ? 9 : int.parse(cursor) - 1;
      return http.Response(
          jsonEncode({
            'items': [
              {
                'id': id,
                'kind': 'like',
                'name': 'Autor$id',
                'author_id': 'a$id',
                'post_id': 48,
                'created_at':
                    DateTime(2026, 12, 15, 7, 5).millisecondsSinceEpoch,
                'seen': false
              }
            ],
            if (id > 7) 'next': id,
          }),
          200);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: CommunityActivityScreen(openPost: (_) async {}))));
    await t.pumpAndSettle();
    expect(find.text('Brak powiadomień'), findsNothing);
    expect(find.textContaining('Autor9'), findsNothing);
    await t.tap(find.text('Starsze powiadomienia'));
    await t.pumpAndSettle();
    expect(find.text('15.12.2026 · 07:05'), findsOneWidget);
    await t.tap(find.text('Starsze powiadomienia'));
    await t.pumpAndSettle();
    expect(find.textContaining('Autor8'), findsOneWidget);
    offline = false;
    await t.tap(find.text('Ponów pobieranie'));
    await t.pumpAndSettle();
    // The client retries transient GET failures once before showing the button.
    expect(cursors, [null, '9', '8', '8', '8']);
    expect(find.textContaining('Autor7'), findsOneWidget);
    expect(find.textContaining('Autor8'), findsOneWidget);
    await AccountService.instance.forgetSession();
    await t.pumpAndSettle();
    expect(find.textContaining('Autor8'), findsNothing);
    expect(find.textContaining('Sesja się zmieniła'), findsOneWidget);
  });
  testWidgets(
      'Odmowa zapisu preferencji nie zmienia przełącznika, wylogowanie usuwa ustawienia',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    await seedSignedInAccount();
    ApiClient.instance.debugSetClient(MockClient((r) async => r.method == 'POST'
        ? http.Response('{}', 503)
        : http.Response('{"settings":{"like":true}}', 200)));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: CommunityNotificationSettings())));
    await t.pumpAndSettle();
    final tile = find.widgetWithText(SwitchListTile, 'Polubienia moich wpisów');
    await t.tap(tile);
    await t.pumpAndSettle();
    expect(t.widget<SwitchListTile>(tile).value, isTrue);
    expect(find.textContaining('Nie zapisano ustawienia'), findsOneWidget);
    await AccountService.instance.forgetSession();
    await t.pumpAndSettle();
    expect(tile, findsNothing);
    expect(find.textContaining('Sesja się zmieniła'), findsOneWidget);
  });
}
