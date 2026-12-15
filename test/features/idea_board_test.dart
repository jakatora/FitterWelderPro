import 'dart:convert';
import 'package:cut_list_app/screens/account_screen.dart';
import 'package:cut_list_app/features/ideas/idea_board.dart';
import 'package:cut_list_app/features/ideas/idea_service.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/product_feedback_screen.dart';
import 'package:cut_list_app/feedback/feedback_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';

const id = 'c89b3a5a-51db-4db4-b6ec-28f745432158';
const titlePl = 'Powiększenie wymiaru na zdjęciu ISO';
const bodyPl =
    'Przy sprawdzaniu cięcia chcę widzieć obok wymiaru powiększony fragment zdjęcia.';

class IdeasFixture {
  bool offline = false;
  final posts = <Map<String, dynamic>>[];
  final paths = <Uri>[];
  final Map<String, dynamic> item;
  Map<String, dynamic>? proposal;
  IdeasFixture({bool pl = true})
      : item = {
          'id': id,
          'kind': 'improvement',
          'area': 'iso',
          'title': pl ? titlePl : 'Zoom in on ISO dimensions',
          'description': pl
              ? bodyPl
              : 'Show the original photo detail alongside each dimension when checking a cut.',
          'status': 'planned',
          'response': pl
              ? 'Pracujemy nad widokiem porównania.'
              : 'We are working on a comparison view.',
          'votes': 17,
          'revision': 1,
          'own': 0,
          'supported': 0,
        };
  Future<void> start(
      {bool admin = false, bool guest = false, String user = 'creator'}) async {
    FlutterSecureStorage.setMockInitialValues({});
    final client = MockClient((r) async {
      paths.add(r.url);
      http.Response reply(dynamic data) => http.Response(jsonEncode(data), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
      if (r.url.path.endsWith('/login') || r.url.path.endsWith('/me')) {
        return reply({
          'token': 'local-test',
          'account': {
            'id': user,
            'displayName': 'Test',
            'role': admin ? 'admin' : 'user'
          }
        });
      }
      if (r.url.path.endsWith('/logout')) return reply({'ok': true});
      if (r.url.path.endsWith('/reports') && admin) {
        return reply({
          'items': [],
          'pendingIdeas': proposal?['status'] == 'pending' ? 1 : 0
        });
      }
      if (!r.url.path.contains('/account/ideas')) {
        throw StateError('Unexpected route');
      }
      if (r.method == 'POST') {
        final p = jsonDecode(r.body) as Map<String, dynamic>;
        posts.add(p);
        proposal = {
          ...item,
          ...p,
          'id': '14fff8b6-725b-4ce8-980a-ea6500249640',
          'status': 'pending',
          'own': 1,
          'votes': 0,
          'response': ''
        };
        if (offline) throw http.ClientException('Lost reply');
        return reply({'item': proposal});
      }
      if (r.method == 'DELETE') {
        proposal = null;
        return reply({'ok': true});
      }
      if (r.url.path.endsWith('/vote')) {
        final yes = jsonDecode(r.body)['supported'] == true;
        item['supported'] = yes ? 1 : 0;
        item['votes'] = yes ? 18 : 17;
        return reply({'item': item});
      }
      if (r.url.path.endsWith('/status')) {
        final decision = jsonDecode(r.body);
        proposal!.addAll(
            {'status': decision['status'], 'response': decision['response']});
        return reply({'item': proposal});
      }
      final items = switch (r.url.queryParameters['view']) {
        'mine' => [if (proposal != null) proposal],
        'supported' => [if (item['supported'] == 1) item],
        'pending' => [if (proposal?['status'] == 'pending') proposal],
        'done' => [],
        _ => [item],
      };
      return reply({
        'items': items,
        'hasMore': false,
        'pending': proposal?['status'] == 'pending' ? 1 : 0
      });
    });
    AccountService.instance = AccountService.forTesting(client);
    if (!guest) {
      await AccountService.instance
          .signIn('$user@example.invalid', 'fixture-password');
    }
    await AccountService.instance.load();
  }
}

Future<void> press(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useGuestAccount();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FeedbackStore.instance.resetForTest();
  });
  test(
      'Lost acknowledgement stays with its account. Retry uses original request ID.',
      () async {
    final f = IdeasFixture()..offline = true;
    await f.start();
    final api = IdeaService(LocalRecordSession.capture());
    final draft = IdeaDraft(titlePl, bodyPl, 'iso', 'improvement');
    await expectLater(api.submit(draft), throwsA(anything));
    expect((await api.waiting())!.id, draft.id);
    await f.start(user: 'second');
    await expectLater(api.submit(draft), throwsA(isA<AccountException>()));
    expect(await IdeaService(LocalRecordSession.capture()).waiting(), isNull);
    expect(f.posts, hasLength(1));
    await f.start();
    f.offline = false;
    final again = IdeaService(LocalRecordSession.capture());
    expect((await again.submit((await again.waiting())!)).status, 'pending');
    expect(f.posts.last, f.posts.first);
    expect(await again.waiting(), isNull);
  });
  test('Search cannot add parameters or change views', () async {
    final f = IdeasFixture();
    await f.start(guest: true);
    await IdeaService(LocalRecordSession.capture())
        .list('new', 'P&ID + łuk &view=pending');
    expect(f.paths.last.queryParameters,
        {'view': 'new', 'offset': '0', 'q': 'P&ID + łuk &view=pending'});
  });
  Widget wrap(Widget home) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(home: home));
  Finder k(String key) => find.byKey(Key(key));
  testWidgets(
      'Admin inbox includes ideas with no private reports and refreshes after publishing',
      (t) async {
    final f = IdeasFixture();
    await f.start(admin: true);
    f.proposal = {...f.item, 'status': 'pending', 'response': ''};
    await t.pumpWidget(wrap(const AdminReportsScreen()));
    await t.pumpAndSettle();
    expect(find.text('Oceń pomysły (1)'), findsOneWidget);
    expect(find.text(titlePl), findsNothing);
    await press(t, k('admin-review-ideas'));
    expect(f.paths.last.queryParameters['view'], 'pending');
    await press(t, find.text('Oceń'));
    await press(t, k('decision-open'));
    await press(t, k('decision-save'));
    await t.pageBack();
    await t.pumpAndSettle();
    expect(f.proposal!['status'], 'open');
    expect(k('admin-review-ideas'), findsNothing);
    expect(find.text('Brak raportów'), findsOneWidget);
  });
  testWidgets(
      'Private report never published. Separate opt-in, verify Mine and withdraw.',
      (t) async {
    final f = IdeasFixture();
    await f.start();
    await t.pumpWidget(wrap(const ProductFeedbackScreen(
        module: (id: 'iso_notebook', name: 'Zeszyt ISO'))));
    await t.pumpAndSettle();
    await t.enterText(
        find.byType(TextFormField).first, 'Poufna notatka na budowie');
    await press(t, k('community-ideas'));
    await press(t, k('idea-add'));
    expect(find.text('Poufna notatka na budowie'), findsNothing);
    expect(t.widget<FilledButton>(k('idea-submit')).onPressed, isNull);
    await t.enterText(k('idea-title'), titlePl);
    await t.enterText(k('idea-details'), bodyPl);
    await press(t, k('idea-consent'));
    expect(f.posts, isEmpty);
    await press(t, k('idea-submit'));
    expect(f.posts.single['publishAfterReview'], true);
    expect(f.posts.single['area'], 'iso');
    expect(f.posts.single.keys.toSet(), {
      'requestId',
      'publishAfterReview',
      'kind',
      'area',
      'description',
      'title'
    });
    expect(jsonEncode(f.posts), isNot(contains('Poufna')));
    expect(find.text('Do oceny'), findsOneWidget);
    await press(t, find.text('Wycofaj'));
    await press(t, find.text('Wycofaj').last);
    expect(f.proposal, isNull);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Poufna notatka na budowie'), findsOneWidget);
  });
  testWidgets('One-tap support, find supported ideas and undo', (t) async {
    final f = IdeasFixture();
    await f.start();
    await t.pumpWidget(wrap(const IdeaBoard()));
    await t.pumpAndSettle();
    await press(t, k('vote-$id'));
    expect(find.text('Cofnij głos · 18'), findsOneWidget);
    await press(t, k('ideas-supported'));
    expect(find.text(titlePl), findsOneWidget);
    await press(t, k('vote-$id'));
    expect(find.text(titlePl), findsNothing);
    expect(f.item['votes'], 17);
  });
  testWidgets(
      'Review requires an explicit decision. Declining requires a reason.',
      (t) async {
    final f = IdeasFixture();
    await f.start(admin: true);
    f.proposal = {...f.item, 'status': 'pending', 'response': ''};
    await t.pumpWidget(wrap(const IdeaBoard()));
    await t.pumpAndSettle();
    await press(t, k('ideas-pending'));
    await press(t, find.text('Oceń'));
    expect(t.widget<FilledButton>(k('decision-save')).onPressed, isNull);
    await press(t, k('decision-declined'));
    expect(t.widget<FilledButton>(k('decision-save')).onPressed, isNull);
    await t.enterText(find.byType(TextField), 'Już dostępne w skanerze ISO.');
    await press(t, k('decision-save'));
    expect(f.proposal!['status'], 'declined');
    expect(find.text(titlePl), findsNothing);
  });
  testWidgets('Editor closes on sign out. Guest sees no account filters.',
      (t) async {
    final f = IdeasFixture();
    await f.start();
    await t.pumpWidget(wrap(const IdeaBoard()));
    await t.pumpAndSettle();
    await press(t, k('idea-add'));
    await t.enterText(k('idea-title'), 'Unpublished');
    await AccountService.instance.signOut();
    await t.pumpAndSettle();
    expect(find.text('Unpublished'), findsNothing);
    expect(k('ideas-mine'), findsNothing);
    expect(f.posts, isEmpty);
  });

  testWidgets(
      'A lost reply is recovered only by an explicit retry, even after reopening',
      (t) async {
    final f = IdeasFixture()..offline = true;
    await f.start();
    final api = IdeaService(LocalRecordSession.capture());
    await expectLater(
        api.submit(IdeaDraft(titlePl, bodyPl, 'iso', 'improvement')),
        throwsA(anything));
    await t.pumpWidget(wrap(const IdeaBoard()));
    await t.pumpAndSettle();
    expect(find.text('Sprawdź wysyłkę'), findsOneWidget);
    expect(k('idea-add'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    f.offline = false;
    await t.pumpWidget(wrap(const IdeaBoard()));
    await t.pumpAndSettle();
    expect(f.posts, hasLength(1));
    await press(t, find.text('Ponów wysyłkę'));
    expect(f.posts, hasLength(2));
    expect(f.posts.first, f.posts.last);
    expect(find.text('Sprawdź wysyłkę'), findsNothing);
    expect(find.text(titlePl), findsOneWidget);
    expect(await api.waiting(), isNull);
  });
}
