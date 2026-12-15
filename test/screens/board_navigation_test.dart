import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'dart:convert';
import '../support/test_account.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/board_bookmarks.dart';
import 'package:cut_list_app/services/board_post_draft.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/screens/root_gate.dart';
import 'package:cut_list_app/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<Uri> reads;
  final post = {
    'id': 17,
    'room': 'board',
    'device_id': 'test-device',
    'author_id': 'test-author',
    'nickname': 'Anna Mazur',
    'text': 'Przykładowy wpis o kołnierzu',
    'created_at': '2026-12-01T10:00:00Z',
    'professional_profile': {
      'profession': 'Monterka',
      'processes': ['TIG', 'MIG'],
      'experienceYears': 7,
      'qualifications': 'Spawanie rur'
    }
  };
  setUp(() {
    reads = [];
    PremiumService.instance.resetForTest();
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    AccountService.instance = AccountService.forTesting(
        MockClient((_) async => http.Response('{}', 401)));
    ApiClient.instance.debugSetClient(MockClient((r) async {
      reads.add(r.url);
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'messages': [post]
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
  });
  tearDown(() => ApiClient.instance.debugSetClient(null));
  Widget app(Widget child) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(theme: buildAppTheme(), home: child));
  testWidgets('podpisy dolnego paska mieszczą się na wąskim ekranie',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    t.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(app(const RootGate()));
    await t.pumpAndSettle();
    for (final label in [
      'Tablica',
      'Narzędzia',
      'Projekty',
      'Społeczność',
      'Profil'
    ]) {
      final finder = find.descendant(
          of: find.byType(NavigationBar), matching: find.text(label));
      final paragraph = t.renderObject<RenderParagraph>(finder);
      final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: label.length));
      expect(boxes.map((box) => box.top).toSet(), hasLength(1), reason: label);
    }
  });
  testWidgets(
      'systemowe Wstecz chroni wpis wewnątrz zakładki, szkic przeżywa ponowne otwarcie',
      (t) async {
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    await t.pumpWidget(app(const RootGate()));
    await t.pumpAndSettle();
    await t.tap(find.text('Dodaj wpis'));
    await t.pumpAndSettle();
    final editor = find.widgetWithText(TextField, 'Treść wpisu');
    await t.enterText(editor, 'TIG 141 · rura 2 mm. Jak ustawić szczelinę?');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Zamknąć wpis?'), findsOneWidget);
    await t.tap(find.text('Zachowaj szkic'));
    await t.pumpAndSettle();
    final owner = await LocalRecordOwner.capture();
    final draft = await BoardPostDraft.read(owner);
    expect(draft!.text, contains('TIG 141'));
    final requestsBefore = reads.length;
    await t.pumpWidget(const SizedBox());
    await t.pump();
    await t.pumpWidget(app(const RootGate()));
    await t.pumpAndSettle();
    await t.tap(find.text('Dodaj wpis'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(editor).controller!.text, draft.text);
    await t.tap(find.byTooltip('Usuń szkic'));
    await t.pumpAndSettle();
    await t.tap(find.text('Usuń szkic'));
    await t.pumpAndSettle();
    expect(await BoardPostDraft.read(owner), isNull);
    expect(
        reads
            .skip(requestsBefore)
            .where((url) => url.path.contains('photo-posts')),
        isEmpty);
  });

  testWidgets('Narzędzia dostępne z dołu bez zgody na społeczność', (t) async {
    await t.pumpWidget(app(const RootGate()));
    await t.pumpAndSettle();
    expect(find.text('Otwórz społeczność'), findsOneWidget);
    expect(find.widgetWithText(NavigationDestination, 'Narzędzia'),
        findsOneWidget);
    expect(reads, isEmpty);
    await t.tap(find.widgetWithText(NavigationDestination, 'Społeczność'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, 'Ludzie'), findsOneWidget);
    await t.tap(find.widgetWithText(ChoiceChip, 'Zapisane'));
    await t.pumpAndSettle();
    expect(find.text('Zapisane wpisy'), findsOneWidget);
    expect(reads, isEmpty);
  });
  testWidgets(
      'prywatny formularz otwiera się z tablicy obok publicznych wpisów',
      (t) async {
    await t.pumpWidget(app(const CommunityBoardScreen()));
    await t.pumpAndSettle();
    expect(find.text('Przykładowy wpis o kołnierzu'), findsOneWidget);
    await t.tap(find.text('Pomysł lub problem'));
    await t.pumpAndSettle();
    expect(find.text('Wyślij prywatnie'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Przykładowy wpis o kołnierzu'), findsOneWidget);
  });

  testWidgets('zakładka pobiera aktualny wpis i usuwa zapis', (t) async {
    await t.pumpWidget(app(const CommunityBoardScreen()));
    await t.pumpAndSettle();
    expect(find.text('Przykładowy wpis o kołnierzu'), findsOneWidget);
    await t.tap(find.byTooltip('Zapisz wpis'));
    await t.pumpAndSettle();
    final owner = await LocalRecordOwner.capture();
    expect(await BoardBookmarks.read(owner), [17]);
    await t.pumpWidget(const SizedBox());
    await t.pump();
    await t.pumpWidget(
        app(const CommunityBoardScreen(section: BoardSection.saved)));
    await t.pumpAndSettle();
    expect(reads.any((u) => u.queryParameters['before_id'] == '18'), isTrue);
    expect(find.text('Przykładowy wpis o kołnierzu'), findsOneWidget);
    await t.tap(find.byTooltip('Usuń z zapisanych'));
    await t.pumpAndSettle();
    expect(find.text('Brak zapisanych wpisów'), findsOneWidget);
    expect(await BoardBookmarks.read(owner), isEmpty);
  });
  testWidgets('katalog pokazuje rzeczywiste wpisy wyszukanego autora',
      (t) async {
    await t.pumpWidget(
        app(const CommunityBoardScreen(section: BoardSection.people)));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'tig');
    await t.pump();
    await t.tap(find.text('Anna Mazur'));
    await t.pumpAndSettle();
    expect(find.text('Spawanie rur'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('TIG'), findsOneWidget);
    expect(find.text('Przykładowy wpis o kołnierzu'), findsOneWidget);
  });
  testWidgets(
      'kontakty bez wpisu są wyszukiwalne, przyjęcie zaproszenia odświeża widok',
      (t) async {
    await seedSignedInAccount();
    var following = false;
    var accepted = false;
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final path = r.url.path;
      if (path.endsWith('/following/f1') && r.method == 'DELETE') {
        following = false;
        return http.Response('{}', 200);
      }
      if (path.endsWith('/following')) {
        if (r.method == 'POST') {
          expect(jsonDecode(r.body)['post_id'], 17);
          following = true;
          return http.Response('{"id":"f1"}', 201);
        }
        return http.Response(
            jsonEncode({
              'following': [
                if (following)
                  {
                    'id': 'f1',
                    'author_id': 'test-author',
                    'name': 'Anna Mazur',
                    'profession': 'Monterka'
                  }
              ]
            }),
            200);
      }
      if (path.endsWith('/reply')) {
        expect(jsonDecode(r.body)['action'], 'accept');
        accepted = true;
        return http.Response('{}', 200);
      }
      final data = path.endsWith('/contacts')
          ? {
              'contacts': [
                {
                  'id': 'c1',
                  'author_id': 'u2',
                  'name': 'Jan Lis',
                  'profession': 'Spawacz TIG',
                  'state': 'accepted'
                },
                {
                  'id': 'c2',
                  'author_id': 'u3',
                  'name': 'Ola Wrona',
                  'profession': 'Kontrolerka jakości',
                  'state': accepted ? 'accepted' : 'pending'
                },
              ]
            }
          : {
              'messages': [post]
            };
      return http.Response.bytes(utf8.encode(jsonEncode(data)), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    await t.pumpWidget(
        app(const CommunityBoardScreen(section: BoardSection.people)));
    await t.pumpAndSettle();
    expect(find.text('Anna Mazur'), findsOneWidget);
    expect(find.text('Jan Lis'), findsOneWidget);
    expect(find.text('Ola Wrona'), findsNothing);
    await t.tap(find.text('Anna Mazur'));
    await t.pumpAndSettle();
    expect(find.text('Profil fachowca'), findsOneWidget);
    await t.tap(find.text('Obserwuj'));
    await t.pumpAndSettle();
    expect(find.text('Przestań obserwować'), findsOneWidget);
    await t.tap(find.byTooltip(
        MaterialLocalizations.of(t.element(find.text('Profil fachowca')))
            .backButtonTooltip));
    await t.pumpAndSettle();
    await t.tap(find.text('Obserwowani'));
    await t.pumpAndSettle();
    expect(find.text('Anna Mazur'), findsOneWidget);
    await t.tap(find.byTooltip('Przestań obserwować'));
    await t.pumpAndSettle();
    expect(find.text('Jeszcze nikogo nie obserwujesz.'), findsOneWidget);
    await t.tap(find.byTooltip(MaterialLocalizations.of(
            t.element(find.text('Jeszcze nikogo nie obserwujesz.')))
        .backButtonTooltip));
    await t.pumpAndSettle();
    await t.tap(find.text('Moje kontakty'));
    await t.pumpAndSettle();
    expect(find.text('Anna Mazur'), findsNothing);
    await t.enterText(find.byType(TextField), 'TIG');
    await t.pump();
    expect(find.text('Jan Lis'), findsOneWidget);
    await t.enterText(find.byType(TextField), '');
    await t.tap(find.text('Zaproszenia'));
    await t.pumpAndSettle();
    expect(find.text('Jan Lis'), findsNothing);
    expect(find.text('Ola Wrona'), findsOneWidget);
    await t.tap(find.text('Akceptuj'));
    await t.pumpAndSettle();
    expect(find.text('Brak zaproszeń'), findsOneWidget);
    await t.tap(find.byTooltip(
        MaterialLocalizations.of(t.element(find.text('Brak zaproszeń')))
            .backButtonTooltip));
    await t.pumpAndSettle();
    expect(find.text('Ola Wrona'), findsOneWidget);
    expect(find.text('Jan Lis'), findsOneWidget);
    expect(accepted, isTrue);
  });
  testWidgets(
      'profil pozwala przyjąć istniejące zaproszenie bez ponownego wysłania',
      (t) async {
    await seedSignedInAccount();
    var accepted = false;
    ApiClient.instance.debugSetClient(MockClient((request) async {
      final path = request.url.path;
      Map<String, dynamic> result;
      if (path.endsWith('/contacts')) {
        expect(request.method, 'GET');
        result = {
          'contacts': [
            {
              'id': 'incoming',
              'author_id': 'test-author',
              'name': 'Anna Mazur',
              'outgoing': false,
              'state': accepted ? 'accepted' : 'pending'
            }
          ]
        };
      } else if (path.endsWith('/contacts/incoming/reply')) {
        expect(jsonDecode(request.body)['action'], 'accept');
        accepted = true;
        result = {'state': 'accepted'};
      } else if (path.endsWith('/following')) {
        result = {'following': []};
      } else {
        result = {
          'messages': [post]
        };
      }
      return http.Response.bytes(utf8.encode(jsonEncode(result)), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    await t.pumpWidget(
        app(const CommunityBoardScreen(section: BoardSection.people)));
    await t.pumpAndSettle();
    await t.tap(find.text('Anna Mazur'));
    await t.pumpAndSettle();
    await t.tap(find.text('Przyjmij zaproszenie'));
    await t.pumpAndSettle();
    expect(find.text('W kontaktach'), findsOneWidget);
    expect(find.text('Zaproś do kontaktów'), findsNothing);
    expect(find.text('Obserwuj'), findsOneWidget);
    expect(accepted, isTrue);
  });

  testWidgets(
      'Zapisane filtruje po autorze i treści bez znaków PL, także na kolejnych stronach',
      (t) async {
    final owner = await LocalRecordOwner.capture();
    for (var i = 1; i <= 13; i++) {
      await BoardBookmarks.toggle(owner, i);
    }
    var offline = true;
    final requests = <int>[];
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final id = int.parse(r.url.queryParameters['before_id']!) - 1;
      requests.add(id);
      if (id == 1 && offline) return http.Response('{}', 503);
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'messages': [
              {
                ...post,
                'id': id,
                'text': id == 1 ? 'TIG 141 · kołnierz DN 80' : 'Rura $id',
                'nickname': 'Łukasz Mazur'
              }
            ]
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    await t.pumpWidget(
        app(const CommunityBoardScreen(section: BoardSection.saved)));
    await t.pumpAndSettle();
    expect(requests, hasLength(12));
    await t.tap(find.byTooltip('Usuń z zapisanych').first);
    await t.pumpAndSettle();
    expect(requests, hasLength(12));
    expect(find.text('Rura 13'), findsNothing);
    await t.enterText(find.byType(TextField), 'kolnierz lukasz tig141');
    await t.pumpAndSettle();
    expect(find.text('Brak pasujących wpisów.'), findsOneWidget);
    expect(find.text('Brak zapisanych wpisów'), findsNothing);
    await t.tap(find.text('Przeszukaj starsze wpisy'));
    await t.pumpAndSettle();
    expect(find.text('Nie udało się pobrać starszych wpisów.'), findsOneWidget);
    offline = false;
    await t.tap(find.text('Ponów pobieranie'));
    await t.pumpAndSettle();
    expect(requests.where((id) => id != 1), hasLength(12));
    expect(find.text('TIG 141 · kołnierz DN 80'), findsOneWidget);
    final beforeRemoving = requests.length;
    offline = true;
    await t.tap(find.byTooltip('Usuń z zapisanych'));
    await t.pumpAndSettle();
    expect(find.text('TIG 141 · kołnierz DN 80'), findsNothing);
    expect(requests, hasLength(beforeRemoving));
    expect(await BoardBookmarks.read(owner), isNot(contains(1)));
    await t.tap(find.byTooltip('Wyczyść wyszukiwanie'));
    await t.pumpAndSettle();
    expect(find.text('Rura 12'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Анна');
    await t.pump();
    expect(find.text('Brak pasujących wpisów.'), findsOneWidget);
  });
  testWidgets('powrót z komentarzy zachowuje starszy wynik wyszukiwania i reakcję',
      (t) async {
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    final owner = await LocalRecordOwner.capture();
    for (var i = 1; i <= 13; i++) {
      await BoardBookmarks.toggle(owner, i);
    }
    const question = 'Kołnierz DN 80 — macie zdjęcie?';
    const comment = 'Sprawdzę w warsztacie.';
    var liked = false;
    var offline = true;
    var removed = false;
    var refreshOffline = false;
    final commentKeys = <String?>[];
    final comments = <Map<String, dynamic>>[];
    final loaded = <int>[];
    http.Response json(Object data) => http.Response.bytes(
        utf8.encode(jsonEncode(data)), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final path = r.url.path;
      if (path.endsWith('/device/register')) {
        return json({'registered': true, 'author_id': 'qa-me'});
      }
      if (path.endsWith('/board/1/like')) {
        liked = jsonDecode(r.body)['liked'] as bool;
        return json({'likes': liked ? 1 : 0, 'comments': 0, 'liked': liked});
      }
      if (!path.endsWith('/chat/messages')) return http.Response('{}', 404);
      if (r.method == 'POST') {
        final body = jsonDecode(utf8.decode(r.bodyBytes));
        expect(body['room'], 'thread-1');
        expect(body['text'], comment);
        commentKeys.add(r.headers[kIdempotencyKeyHeader]);
        if (offline) return http.Response('{}', 503);
        comments.add({
          ...post, 'id': 42, 'room': 'thread-1', 'text': comment,
          'nickname': 'Jan Nowak', 'author_id': 'qa-me', 'mine': true,
        });
        return json({'message': comments.single});
      }
      final params = r.url.queryParameters;
      if (params['room'] == 'thread-1') return json({'messages': comments});
      final id = int.parse(params['before_id']!) - 1;
      loaded.add(id);
      if (refreshOffline) return http.Response('{}', 503);
      return json({
        'messages': [
          if (id != 1 || !removed)
            {
              ...post, 'id': id, 'text': id == 1 ? question : 'TIG $id',
              'liked': id == 1 && liked, 'likes': id == 1 && liked ? 1 : 0,
              'comments': id == 1 ? comments.length : 0,
            }
        ]
      });
    }));
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }
    await t.pumpWidget(
        app(const CommunityBoardScreen(section: BoardSection.saved)));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'kolnierz dn80');
    t.testTextInput.hide();
    await t.pumpAndSettle();
    await tap(find.text('Przeszukaj starsze wpisy'));
    expect(loaded, hasLength(13));
    await tap(find.text('Lubię · 0'));
    expect(find.text('Lubisz · 1'), findsOneWidget);
    await tap(find.text('Komentarze · 0'));
    await t.enterText(find.byType(TextField), comment);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Wyślij'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, comment);
    expect(commentKeys, hasLength(2));
    expect(find.text('Ponów'), findsOneWidget);
    expect(t.getBottomLeft(find.text('Ponów')).dy,
        lessThanOrEqualTo(t.getTopLeft(find.byType(TextField)).dy));
    offline = false;
    await tap(find.text('Ponów'));
    expect(commentKeys, hasLength(3));
    expect(commentKeys.first, isNotNull);
    expect(commentKeys.toSet(), hasLength(1));
    expect(comments, hasLength(1));
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text(question), findsOneWidget);
    expect(find.text('Komentarze · 1'), findsOneWidget);
    expect(find.text('Lubisz · 1'), findsOneWidget);
    expect(loaded.skip(13), [1]);
    await tap(find.text('Komentarze · 1'));
    expect(find.text(comment), findsOneWidget);
    refreshOffline = true;
    await t.pageBack();
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.text(question), findsOneWidget);
    refreshOffline = false;
    removed = true;
    await tap(find.text('Odśwież wpis'));
    expect(loaded.skip(13), [1, 1, 1, 1]);
    await t.pumpAndSettle();
    expect(find.text(question), findsNothing);
    expect(find.text('Brak pasujących wpisów.'), findsOneWidget);
  });

  testWidgets('powrót z wątku na drugiej stronie Tablicy zachowuje pozycję',
      (t) async {
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    final cursors = <String?>[];
    var updated = false;
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final params = r.url.queryParameters;
      if (params['room'] != 'board') {
        return http.Response('{"messages":[]}', 200);
      }
      final before = params['before_id'];
      cursors.add(before);
      final ids = before == null ? List.generate(25, (i) => i + 2) : [1];
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'messages': [
              for (final id in ids)
                {
                  ...post,
                  'id': id,
                  'text': 'Rura DN $id',
                  'comments': id == 1 ? (updated ? 3 : 2) : 0,
                }
            ]
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    await t.pumpWidget(app(const CommunityBoardScreen()));
    await t.pumpAndSettle();
    final scroll = find.descendant(
        of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    final older = find.text('Starsze wpisy');
    await t.scrollUntilVisible(older, 450, scrollable: scroll);
    await t.pumpAndSettle();
    await t.tap(older);
    await t.pumpAndSettle();
    final comments = find.text('Komentarze · 2');
    await t.ensureVisible(comments);
    await t.pumpAndSettle();
    final y = t.getTopLeft(comments).dy;
    await t.tap(comments);
    await t.pumpAndSettle();
    updated = true;
    await t.pageBack();
    await t.pumpAndSettle();
    expect(cursors, [null, '2', '2']);
    expect(find.text('Rura DN 1'), findsOneWidget);
    expect(t.getTopLeft(find.text('Komentarze · 3')).dy, closeTo(y, 1));
  });

  testWidgets('Ludzie wyszukują nazwisko z metodą w dowolnej kolejności',
      (t) async {
    await t.pumpWidget(
        app(const CommunityBoardScreen(section: BoardSection.people)));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Tig Mazur');
    await t.pump();
    expect(find.text('Anna Mazur'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Tig Jan');
    await t.pump();
    expect(find.text('Anna Mazur'), findsNothing);
    await t.tap(find.byTooltip('Wyczyść wyszukiwanie'));
    await t.pump();
    expect(find.text('Anna Mazur'), findsOneWidget);
  });
  testWidgets('Tablica ostrzega, gdy blokada pozostaje tylko w sesji',
      (t) async {
    await (await SharedPreferences.getInstance())
        .setString('blocked_authors_v1', '{broken');
    await t.pumpWidget(app(const CommunityBoardScreen()));
    await t.pumpAndSettle();
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Zablokuj autora'));
    await t.pumpAndSettle();
    await t.tap(find.text('Potwierdź'));
    await t.pumpAndSettle();
    expect(find.text('Anna Mazur'), findsNothing);
    expect(find.textContaining('Działa tylko w tej sesji.'), findsOneWidget);
  });
}
