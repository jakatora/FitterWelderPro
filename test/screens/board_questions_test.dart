import 'dart:convert';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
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
  int? picked;
  bool canSelect = true, conflict = false, oldApi = false;
  final attempts = <http.Request>[];
  Map<String, dynamic> message(int id) => {
        'room': id == 17 ? 'board' : 'thread-17',
        'id': id,
        'nickname': id == 17 ? 'Anna' : 'Monter $id',
        'text': switch (id) {
          17 => 'Jak oznaczyć odcinek?',
          18 => 'Numer linii',
          _ => 'Dodaj numer spoiny'
        },
        'created_at': '2026-12-15T10:00:00Z',
        'device_id': 'd$id',
        'author_id': 'a_$id',
        'mine': id == 17 && canSelect,
        if (id == 17) ...{
          'is_question': true,
          'answered': picked != null,
          'comments': 2
        }
      };
  Map<String, dynamic> question() => {
        'can_select': canSelect,
        'answer': picked == null ? null : message(picked!)
      };
  http.Response response(Object obj, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(obj)), status,
          headers: {'content-type': 'application/json; charset=utf-8'});
  Future<void> prepare() async {
    SharedPreferences.setMockInitialValues({});
    PremiumService.instance.resetForTest();
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    LegalConsent.instance.resetForTest();
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    picked = null;
    canSelect = true;
    conflict = oldApi = false;
    attempts.clear();
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final p = r.url.path;
      if (p.endsWith('/device/register')) {
        return response({'registered': true, 'author_id': 'a_me'}, 201);
      }
      if (p.endsWith('/board/questions')) {
        attempts.add(r);
        return response({}, oldApi ? 404 : 429);
      }
      if (p.endsWith('/board/17/answer')) {
        attempts.add(r);
        final body = jsonDecode(utf8.decode(r.bodyBytes));
        if (conflict || body['expected_id'] != picked) return response({}, 409);
        picked = body['answer_id'] as int?;
        return response({'question': question()});
      }
      if (p.endsWith('/chat/messages')) {
        final thread = r.url.queryParameters['room'] == 'thread-17';
        return response({
          'messages': thread ? [message(18), message(19)] : [message(17)],
          if (thread && !oldApi) 'question': question()
        });
      }
      return response({});
    }));
  }

  tearDown(() => ApiClient.instance.debugSetClient(null));
  final first = find.byKey(const ValueKey('select-reply-18'));
  final filter = find.byKey(const ValueKey('question-filter'));

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 110));
    }
  }

  Future<void> press(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await settle(t);
    await t.tap(f);
    await settle(t);
  }

  Future<void> show(WidgetTester t, {bool compose = false}) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: compose
                ? Builder(
                    builder: (context) => Scaffold(
                        body: TextButton(
                            onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) => const BoardPostComposer())),
                            child: const Text('Open'))))
                : const CommunityBoardScreen())));
    await settle(t);
    await press(t, find.text(compose ? 'Open' : 'Komentarze · 2'));
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t);
  }

  setUp(prepare);
  testWidgets('Autor może wybrać, pokazać, zmienić i cofnąć odpowiedź',
      (t) async {
    await show(t);
    expect(filter, findsNothing);
    await press(t, first);
    expect(picked, 18);
    await press(t, filter);
    expect(find.text('Dodaj numer spoiny'), findsNothing);
    await press(t, filter);
    await press(t, find.byKey(const ValueKey('select-reply-19')));
    expect(picked, 19);
    await press(t, find.byKey(const ValueKey('select-reply-19')));
    expect(picked, isNull);
    expect(filter, findsNothing);
    expect(attempts, hasLength(3));
    await close(t);
  });
  testWidgets('Czytelnik może odfiltrować wątek, ale nie może wybierać',
      (t) async {
    canSelect = false;
    picked = 18;
    await show(t);
    expect(first, findsNothing);
    await press(t, filter);
    expect(find.text('Dodaj numer spoiny'), findsNothing);
    expect(attempts, isEmpty);
    await close(t);
  });
  testWidgets('Zablokowany autor nie wraca przez wyróżnienie', (t) async {
    picked = 18;
    await BlockedUsers.instance.block('a_18', 'Monter');
    await show(t);
    expect(filter, findsNothing);
    expect(first, findsNothing);
    await close(t);
  });
  testWidgets('Konflikt odświeża wybór zamiast nadpisywać zmianę', (t) async {
    await show(t);
    picked = 19;
    conflict = true;
    await press(t, first);
    expect(picked, 19);
    expect(filter, findsOneWidget);
    expect(find.textContaining('Wybór zmienił się'), findsOneWidget);
    await close(t);
  });
  testWidgets('Stary serwer zachowuje zwykły wątek', (t) async {
    oldApi = true;
    await show(t);
    expect(first, findsNothing);
    expect(filter, findsNothing);
    await close(t);
  });
  testWidgets('Typ pytania wraca ze szkicu, błędy nie publikują zwykłego wpisu',
      (t) async {
    await show(t, compose: true);
    await press(t, find.text('Zadaj pytanie'));
    await t.enterText(find.byType(TextField), 'Jak oznaczyć odcinek?');
    await settle(t);
    await press(t, find.text('Zapisz szkic'));
    await press(t, find.text('Open'));
    expect(t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue);
    await press(t, find.text('Opublikuj'));
    oldApi = true;
    await press(t, find.text('Opublikuj'));
    expect(attempts, hasLength(2));
    expect(attempts.first.bodyBytes, attempts.last.bodyBytes);
    expect(find.textContaining('Ten serwer nie obsługuje jeszcze pytań'),
        findsOneWidget);
    await close(t);
  });
}
