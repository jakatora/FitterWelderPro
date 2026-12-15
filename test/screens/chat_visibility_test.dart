import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/services/chat_service.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import '../support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const original = '0000000000000000',
      hidden = 'aaaaaaaaaaaaaaaa',
      restored = 'bbbbbbbbbbbbbbbb';
  const phrase = 'Kugelhahn DN50', second = 'Flansch DN80';
  const chat = ChatRoom(
      id: 'general',
      namePl: 'Ogólny',
      nameEn: 'General',
      descPl: 'Wszystko',
      descEn: 'Anything');
  Widget room() => ChatScreen(loadRooms: () async => [chat]);
  final reads = <http.Request>[], reports = <http.Request>[];
  late String version;
  int reportCode = 200;
  bool failedRead = false;
  bool selected = false;
  Completer<http.Response>? delayed;
  Map<String, dynamic> message(String room, int id) => {
        'room': room,
        'id': id,
        'device_id': 'd$id',
        'author_id': 'a_$id',
        'mine': false,
        'nickname': id == 1 ? 'Adam' : 'Marek',
        'text': id == 1
            ? phrase
            : id == 2
                ? second
                : 'Test',
        'comments': 2,
        'created_at': '2026-12-15T10:0$id:00.000Z'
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
    reads.clear();
    reports.clear();
    version = original;
    reportCode = 200;
    failedRead = false;
    selected = false;
    delayed = null;
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final path = r.url.path;
      if (path.endsWith('/device/register')) {
        return response({'registered': true, 'author_id': 'a_me'}, 201);
      }
      if (path.endsWith('/chat/report')) {
        reports.add(r);
        return response({'ok': reportCode == 200}, reportCode);
      }
      if (!path.endsWith('/chat/messages')) return response({});
      final query = r.url.queryParameters;
      final id = query['room'] ?? 'general';
      if (id == 'board') {
        return response({
          'messages': [message('board', 9)]
        });
      }
      if (r.method == 'POST') {
        return response({
          'message': message('general', 3)
            ..['text'] = 'New'
            ..['mine'] = true
        });
      }
      reads.add(r);
      final gate = delayed;
      if (gate != null) {
        delayed = null;
        return gate.future;
      }
      if (failedRead) return response({}, 503);
      final prior = query['visibility'];
      final replace = prior != null && prior != version;
      return response({
        'cursor_version': 1,
        'visibility': version,
        if (selected) 'question': {'answer': message(id, 1)},
        if (replace) 'replace_history': true,
        'messages': [
          if (prior == null || replace) ...[
            if (version != hidden) message(id, 1),
            message(id, 2)
          ]
        ]
      });
    }));
  }

  tearDown(() => ApiClient.instance.debugSetClient(null));
  final first = find.byKey(const ValueKey('chat-actions-1'));
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 110));
    }
  }

  Future<void> press(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await settle(t);
  }

  Future<void> tick(WidgetTester t) async {
    await t.pump(const Duration(seconds: 9));
    await settle(t);
  }

  Future<void> open(WidgetTester t, {bool thread = false}) async {
    await prepare();
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: thread ? const CommunityBoardScreen() : room())));
    await settle(t);
    await press(t, find.text(thread ? 'Komentarze · 2' : 'Ogólny'));
    expect(find.text(phrase), findsOneWidget);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t);
  }

  Future<void> report(WidgetTester t) async {
    await press(t, first);
    await press(t, find.text('Zgłoś wiadomość'));
    await press(t, find.widgetWithText(ElevatedButton, 'Zgłoś'));
  }

  for (final thread in [false, true]) {
    testWidgets('hide, restore and keep draft across polls in thread=$thread',
        (t) async {
      await open(t, thread: thread);
      await t.enterText(find.byType(TextField), 'Własny tekst');
      version = hidden;
      await tick(t);
      expect(reads.last.url.queryParameters['after_id'], '2');
      expect(reads.last.url.queryParameters['visibility'], original);
      expect(find.text(phrase), findsNothing);
      expect(find.text(second), findsOneWidget);
      expect(find.text('Własny tekst'), findsOneWidget);
      version = restored;
      await tick(t);
      expect(reads.last.url.queryParameters['visibility'], hidden);
      expect(find.text(phrase), findsOneWidget);
      expect(find.text(second), findsOneWidget);
      await tick(t);
      expect(reads.last.url.queryParameters['visibility'], restored);
      expect(find.text(phrase), findsOneWidget);
      await close(t);
    });
  }
  testWidgets('open glossary is invalidated only when its source disappears',
      (t) async {
    await open(t, thread: true);
    await press(t, first);
    await press(t, find.text('Przetłumacz terminy'));
    version = restored;
    await tick(t);
    expect(find.text('Zawór kulowy'), findsOneWidget);
    version = hidden;
    await tick(t);
    expect(find.text('Wiadomość jest niedostępna.'), findsOneWidget);
    expect(find.text('Zawór kulowy'), findsNothing);
    await close(t);
  });
  testWidgets('sign out retires the open glossary even for a selected reply',
      (t) async {
    await open(t, thread: true);
    selected = true;
    await tick(t);
    await press(t, first.first);
    await press(t, find.text('Przetłumacz terminy'));
    expect(find.text('Zawór kulowy'), findsOneWidget);
    await AccountService.instance.forgetSession();
    await settle(t);
    expect(find.text('Zawór kulowy'), findsNothing);
    await close(t);
  });
  testWidgets('an older response cannot resurrect a removed message',
      (t) async {
    await open(t);
    final gate = Completer<http.Response>();
    delayed = gate;
    await t.pump(const Duration(seconds: 7));
    await settle(t);
    expect(delayed, isNull);
    version = hidden;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t);
    expect(find.text(phrase), findsNothing);
    gate.complete(response({
      'messages': [message('general', 1)],
      'cursor_version': 1,
      'visibility': original
    }));
    await settle(t);
    expect(find.text(phrase), findsNothing);
    await close(t);
  });
  testWidgets('a confirmed local send survives an earlier in-flight resync',
      (t) async {
    await open(t);
    final gate = Completer<http.Response>();
    delayed = gate;
    await t.pump(const Duration(seconds: 7));
    await settle(t);
    expect(delayed, isNull);
    await t.enterText(find.byType(TextField), 'New');
    await press(t, find.byIcon(Icons.send_rounded));
    version = hidden;
    gate.complete(response({
      'messages': [message('general', 2)],
      'cursor_version': 1,
      'visibility': hidden,
      'replace_history': true
    }));
    await settle(t);
    expect(find.text(phrase), findsNothing);
    expect(find.text('New'), findsOneWidget);
    await close(t);
  });
  testWidgets('offline report retries with its original key and persisted hide',
      (t) async {
    await open(t);
    reportCode = 503;
    await report(t);
    await settle(t);
    expect(find.text(phrase), findsOneWidget);
    expect(ReportedMessages.instance.isReported(1), isFalse);
    reportCode = 200;
    await press(t, find.text('Ponów'));
    expect(find.text(phrase), findsNothing);
    expect(reports.length, greaterThan(1));
    expect(reports.map((r) => r.headers[kIdempotencyKeyHeader]).toSet(),
        {reports.first.headers[kIdempotencyKeyHeader]});
    expect(reports.first.headers[kIdempotencyKeyHeader], isNotEmpty);
    await close(t);
    ReportedMessages.instance.resetForTest();
    await ReportedMessages.instance.load();
    expect(ReportedMessages.instance.isReported(1), isTrue);
  });
  testWidgets('failed report cannot be retried under a new login', (t) async {
    await open(t);
    reportCode = 503;
    await report(t);
    await settle(t);
    final count = reports.length;
    expect(find.text('Ponów'), findsOneWidget);
    await AccountService.instance.forgetSession();
    await settle(t);
    if (find.text('Ponów').evaluate().isNotEmpty) {
      await press(t, find.text('Ponów'));
    }
    expect(reports, hasLength(count));
    await close(t);
  });
  testWidgets(
      'blocking an author works entirely offline and survives reopening',
      (t) async {
    await open(t);
    failedRead = true;
    await press(t, first);
    await press(t, find.text('Zablokuj autora'));
    await press(t, find.widgetWithText(ElevatedButton, 'Zablokuj'));
    expect(find.text(phrase), findsNothing);
    expect(find.text(second), findsOneWidget);
    expect(reports, isEmpty);
    await close(t);
    BlockedUsers.instance.resetForTest();
    await BlockedUsers.instance.load();
    expect(BlockedUsers.instance.isBlocked('a_1'), isTrue);
  });
}
