import 'dart:async';
import 'dart:convert';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/services/premium_service.dart';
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
    'zgłoszone',
    'zgłoszony komentarz'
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
      if (scenario == 'zgłoszony komentarz') {
        await ReportedMessages.instance.add(191);
      }
      final opened = <int>[], read = <int>[], cursors = <String?>[];
      Map<String, dynamic> item(int id, int post) => {
            'id': id,
            'kind': 'comment',
            'created_at': 1,
            'author_id': 'a2',
            'name': 'Jan',
            'post_id': post,
            if (scenario == 'zgłoszony komentarz') 'comment_id': 100 + post,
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

  testWidgets('reporting one comment hides only its alert, even inside a thread', (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    await seedSignedInAccount();
    final reads = <String>[];
    ApiClient.instance.debugSetClient(MockClient((request) async {
      if (request.method == 'POST') {
        reads.add(request.url.path);
        return http.Response('{}', 200);
      }
      return http.Response(jsonEncode({
        'items': [
          for (final (id, name) in [(12, 'Adam'), (11, 'Ewa')])
            {'id': id, 'name': name, 'author_id': 'a$id', 'kind': 'comment',
              'post_id': 3, 'comment_id': id + 50, 'created_at': 1, 'seen': false},
        ]
      }), 200);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: CommunityActivityScreen(openPost: (id) async {
          expect(id, 3);
          await ReportedMessages.instance.add(62);
        }))));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Adam komentuje'));
    await t.pumpAndSettle();
    expect(find.textContaining('Adam komentuje'), findsNothing);
    expect(find.textContaining('Ewa komentuje'), findsOneWidget);
    expect(reads, isEmpty);
    await BlockedUsers.instance.block('a11', 'Ewa');
    await t.pumpAndSettle();
    expect(find.textContaining('Ewa komentuje'), findsNothing);
  });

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

  testWidgets('nieudane otwarcie zachowuje nieprzeczytany wpis, ponowienie zapisu nie otwiera go drugi raz',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    PremiumService.instance.resetForTest();
    await seedSignedInAccount();
    var offline = true, failRead = false;
    final reads = <int>[], posts = <int>[];
    http.Response json(Object data) => http.Response.bytes(
        utf8.encode(jsonEncode(data)), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final path = r.url.path;
      if (path.endsWith('/activity/read')) {
        reads.addAll((jsonDecode(r.body)['ids'] as List).cast<int>());
        return http.Response('{}', failRead ? 503 : 200);
      }
      if (path.endsWith('/activity')) {
        return json({
          'unread': 1,
          'through': 92,
          'items': [
            {
              'kind': 'comment',
              'id': 92,
              'created_at': 1796292840000,
              'author_id': 'a2',
              'name': 'Wiktoria Mazur',
              'seen': false,
              'post_id': 34,
            }
          ]
        });
      }
      if (path.endsWith('/device/register')) {
        return json({'registered': true, 'author_id': 'test-device'});
      }
      final params = r.url.queryParameters;
      if (params['room'] == 'board') {
        posts.add(int.parse(params['before_id']!) - 1);
        if (offline) return http.Response('{}', 503);
        return json({
          'messages': [
            {
              'id': 34, 'room': 'board', 'author_id': 'a1',
              'device_id': 'd1', 'text': 'Rura DN 80', 'nickname': 'Jan',
            }
          ]
        });
      }
      expect(params['room'], 'thread-34');
      return json({'messages': []});
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: Builder(builder: (c) => CommunityActivityScreen(
                openPost: (id) => openActivityPost(c, id))))));
    await t.pumpAndSettle();
    final filter = find.text('Nieprzeczytane (1)');
    final row = find.text('Wiktoria Mazur komentuje Twój wpis');
    await t.tap(filter);
    await t.pumpAndSettle();
    await t.tap(row);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(posts, [34, 34]);
    expect(reads, isEmpty);
    expect(filter, findsOneWidget);
    expect(row, findsOneWidget);
    offline = false;
    failRead = true;
    await t.tap(find.text('Ponów'));
    await t.pumpAndSettle();
    expect(find.text('Rura DN 80'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(reads, [92]);
    expect(row, findsOneWidget);
    failRead = false;
    await t.tap(find.text('Ponów'));
    await t.pumpAndSettle();
    expect(reads, [92, 92]);
    expect(posts, [34, 34, 34]);
    expect(row, findsNothing);
    expect(find.text('Nieprzeczytane (0)'), findsOneWidget);
    expect(find.text('Wszystkie powiadomienia odczytane'), findsOneWidget);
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
  testWidgets('odczyt wszystkich pozostaje potwierdzony mimo awarii odświeżenia',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    await seedSignedInAccount();
    var marked = false, offline = true;
    final cutoffs = <int>[];
    ApiClient.instance.debugSetClient(MockClient((request) async {
      if (request.url.path.endsWith('/read-through')) {
        cutoffs.add(jsonDecode(request.body)['through'] as int);
        marked = true;
        return http.Response('{}', 200);
      }
      if (marked && offline) return http.Response('{}', 503);
      final id = marked ? 72 : 71;
      return http.Response(jsonEncode({
        'through': id,
        'unread': 1,
        'items': [
          {
            'id': id, 'name': 'Autor $id', 'author_id': 'a$id',
            'kind': 'comment', 'post_id': 34, 'created_at': 1796292840000,
          }
        ]
      }), 200);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: CommunityActivityScreen(openPost: (_) async {}))));
    await t.pumpAndSettle();
    await t.tap(find.text('Nieprzeczytane (1)'));
    await t.pumpAndSettle();
    await t.tap(find.text('Odczytaj wszystkie'));
    await t.pumpAndSettle();
    expect(cutoffs, [71]);
    expect(find.textContaining('Autor 71'), findsNothing);
    expect(find.text('Nieprzeczytane (1)'), findsNothing);
    expect(find.text('Odczytaj wszystkie'), findsNothing);
    expect(find.text('Wszystkie powiadomienia odczytane'), findsNothing);
    offline = false;
    await t.tap(find.byTooltip('Ponów'));
    await t.pumpAndSettle();
    expect(find.textContaining('Autor 72'), findsOneWidget);
    expect(find.text('Nieprzeczytane (1)'), findsOneWidget);
    expect(cutoffs, [71]);
  });

  testWidgets('spóźniona odpowiedź po zmianie zakładki nie otwiera wpisu w tle',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    PremiumService.instance.resetForTest();
    await seedSignedInAccount();
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final gate = Completer<http.Response>();
    var receipts = 0, lookups = 0;
    ApiClient.instance.debugSetClient(MockClient((request) async {
      if (request.url.path.endsWith('/activity')) {
        return http.Response(
            '{"items":[{"kind":"like","id":9,"name":"Jan","post_id":34,'
            '"author_id":"a2","created_at":1}],"unread":1}', 200);
      }
      if (request.url.path.endsWith('/read')) receipts++;
      if (request.url.queryParameters['room'] == 'board') {
        lookups++;
        return gate.future;
      }
      return http.Response('{"messages":[]}', 200);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        builder: (_, navigator) => ValueListenableBuilder<bool>(
          valueListenable: active,
          builder: (_, enabled, child) =>
              TickerMode(enabled: enabled, child: child!),
          child: navigator,
        ),
        home: Builder(builder: (c) => CommunityActivityScreen(
          openPost: (id) => openActivityPost(c, id),
        )),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Jan lubi Twój wpis'));
    await t.pump();
    expect(lookups, 1);
    active.value = false;
    await t.pump();
    gate.complete(http.Response(
        '{"messages":[{"id":34,"room":"board","nickname":"Jan",'
        '"device_id":"test","text":"DN 80"}]}', 200));
    await t.pump();
    active.value = true;
    await t.pumpAndSettle();
    expect(find.text('DN 80'), findsNothing);
    expect(find.text('Nieprzeczytane (1)'), findsOneWidget);
    expect(receipts, 0);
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
