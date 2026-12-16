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

import 'dart:async';
import 'dart:ui' as ui;
import 'dart:io';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/config/backend_config.dart';

final sample = File('assets/workshop/kolnierz.jpg').readAsBytesSync();
Future<void> seedPhoto(WidgetTester t) async {
  final key =
      NetworkImage('${BackendConfig.baseUrl}/api/fitter/chat/board/17/photo');
  PaintingBinding.instance.imageCache.evict(key);
  final image = await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(sample);
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  });
  PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () =>
          OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image!))));
}

void missingPhoto() {
  final key =
      NetworkImage('${BackendConfig.baseUrl}/api/fitter/chat/board/17/photo');
  final cache = PaintingBinding.instance.imageCache;
  cache.evict(key);
  cache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Future<ImageInfo>.delayed(
          const Duration(milliseconds: 300),
          () => throw StateError('offline'))),
      onError: (_, __) {});
}

class GameFixture {
  bool mine = false;
  bool played = false, fail = false, old = false, blocked = false;
  Completer<void>? wait;
  final sends = <http.Request>[];
  int guesses = 0;
  bool loseConfirmation = false;
  final published = <String>{};
  Map<String, dynamic> message({bool mine = false}) => {
        'room': 'board',
        'id': 17,
        'device_id': 'd17',
        'author_id': 'a_17',
        'mine': mine,
        'nickname': 'Anna Kowalska',
        'text': 'TIG',
        'created_at': '2026-12-15T10:00:00Z',
        'has_photo': true,
        'is_weld': true
      };
  Map<String, dynamic> get item => {
        'post': message(),
        'process': 'TIG',
        'attempts': played ? 9 : 8,
        if (played) ...{'guess': 126, 'answer': 120, 'points': 10}
      };
  Map<String, dynamic> get score => {
        'posts': 3,
        'answers': 10,
        'guesses': played ? 10 : 0,
        'total': played ? 23 : 13,
        'played': played ? 1 : 0,
        'exact': 0
      };
  http.Response ok(Object o, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(o)), status,
          headers: {'content-type': 'application/json; charset=utf-8'});
  Future<void> start(WidgetTester t) async {
    SharedPreferences.setMockInitialValues({});
    PremiumService.instance.resetForTest();
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    LegalConsent.instance.resetForTest();
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    if (blocked) await BlockedUsers.instance.block('a_17', 'Anna');
    await seedPhoto(t);
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final p = r.url.path;
      if (p.endsWith('/device/register')) {
        return ok({'registered': true, 'author_id': 'a_me'}, 201);
      }
      if (p.endsWith('/chat/messages')) {
        return ok({
          'messages': [message()],
          'score': score
        });
      }
      if (p.endsWith('/board/welds')) {
        if (r.method == 'POST') {
          sends.add(r);
          if (old) return ok({}, 404);
          final key = r.headers['idempotency-key']!;
          if (published.isNotEmpty && !published.contains(key)) {
            return ok({}, 409);
          }
          published.add(key);
          if (loseConfirmation) return ok({}, 503);
          return ok({'message': message(mine: true)});
        }
        final v = r.url.queryParameters['view'];
        return ok({
          'score': score,
          'items': [
            if (v == 'mine' && mine)
              {
                'post': message(mine: true),
                'answer': 120,
                'process': 'TIG',
                'attempts': 11
              }
            else if (v == null || v == (played ? 'played' : 'pending'))
              item
          ]
        });
      }
      if (p.endsWith('/board/17/guess')) {
        guesses++;
        final barrier = wait;
        if (barrier != null) await barrier.future;
        played = true;
        if (fail) return ok({}, 429);
        return ok({'item': item, 'score': score});
      }
      throw StateError('Unexpected endpoint: $p');
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
  }
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 7; i++) {
    await t.pump(const Duration(milliseconds: 110));
  }
}

Finder by(String key) => find.byKey(Key(key));
Future<void> press(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await settle(t);
  await t.tap(f);
  await settle(t);
}

Future<void> open(WidgetTester t, Widget page) async {
  await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(theme: buildAppTheme(), home: page)));
  await settle(t);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
      'board to guess, failed acknowledgement, retry, results and score refresh',
      (t) async {
    final fx = GameFixture()..fail = true;
    await fx.start(t);
    await open(t, const CommunityBoardScreen());
    expect(find.textContaining('13 pkt'), findsOneWidget);
    await press(t, by('weld-play'));
    expect(find.textContaining('120 A'), findsNothing);
    for (final invalid in ['0', '-120', '120,5', '12.8', '12000', '0xFF']) {
      await t.enterText(by('weld-amps'), invalid);
      await press(t, by('guess-17'));
      expect(fx.guesses, 0);
    }
    await t.enterText(by('weld-amps'), '126');
    await press(t, by('guess-17'));
    expect(find.textContaining('Nie udało się potwierdzić'), findsOneWidget);
    fx.fail = false;
    await press(t, by('guess-17'));
    expect(fx.guesses, 2);
    expect(find.textContaining('120 A'), findsOneWidget);
    expect(find.textContaining('Różnica 6 A'), findsOneWidget);
    expect(by('weld-amps'), findsNothing);
    await t.drag(find.byType(ListView), const Offset(0, 700));
    await settle(t);
    await press(t, by('weld-played'));
    expect(find.textContaining('126 A'), findsOneWidget);
    t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await settle(t);
    await press(t, by('weld-rules'));
    expect(find.textContaining('Gra 10'), findsOneWidget);
    await t.pageBack();
    await settle(t);
    expect(find.textContaining('23 pkt'), findsOneWidget);
    await t.drag(find.byType(ListView), const Offset(0, -420));
    await settle(t);
    await press(t, find.text('Ile amperów? · TIG'));
    expect(by('result-17'), findsOneWidget);
  });
  testWidgets('no publication without a photo and no ordinary post fallback',
      (t) async {
    final fx = GameFixture()..old = true;
    await fx.start(t);
    await open(
        t,
        Builder(
            builder: (c) => TextButton(
                onPressed: () => Navigator.push(
                    c,
                    MaterialPageRoute(
                        builder: (_) =>
                            WeldComposer(choosePhoto: () async => sample))),
                child: const Text('start'))));
    await press(t, find.text('start'));
    await press(t, by('weld-publish'));
    expect(fx.sends, isEmpty);
    await press(t, by('weld-pick'));
    await press(t, by('process-TIG'));
    await t.enterText(by('weld-amps'), '2001');
    await press(t, by('weld-publish'));
    expect(fx.sends, isEmpty);
    await t.enterText(by('weld-amps'), '120');
    await press(t, by('weld-publish'));
    expect(
        find.textContaining('Gra jest chwilowo niedostępna'), findsOneWidget);
    final body = jsonDecode(utf8.decode(fx.sends.single.bodyBytes));
    expect(body['amps'], 120);
    expect(body['process'], 'TIG');
    expect(body['text'], '');
    expect(body['photo'], base64Encode(sample));
    fx.old = false;
    await press(t, by('weld-publish'));
    expect(fx.sends.length, 2);
    expect(fx.sends.last.headers['idempotency-key'], isNotNull);
    expect(fx.sends.last.headers['idempotency-key'],
        fx.sends.first.headers['idempotency-key']);
    expect(find.text('start'), findsOneWidget);
  });
  testWidgets(
      'a lost confirmation can be recovered after reselecting a method, amending and restoring amperage',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    final fx = GameFixture()..loseConfirmation = true;
    await fx.start(t);
    await open(
        t,
        Builder(
            builder: (c) => TextButton(
                onPressed: () => Navigator.push(
                    c,
                    MaterialPageRoute(
                        builder: (_) => WeldComposer(recoveredPhoto: sample))),
                child: const Text('start'))));
    await press(t, find.text('start'));
    await press(t, by('process-TIG'));
    await t.enterText(by('weld-amps'), '120');
    await press(t, by('weld-publish'));
    await settle(t);
    expect(fx.published, hasLength(1));
    expect(find.textContaining('Nie potwierdzono publikacji'), findsOneWidget);
    expect(find.text('Ponów publikację'), findsOneWidget);
    expect(by('weld-publish').hitTestable(), findsOneWidget);
    await press(t, by('process-TIG'));
    await t.enterText(by('weld-amps'), '121');
    await press(t, by('weld-publish'));
    expect(fx.sends.last.headers['idempotency-key'],
        isNot(fx.sends.first.headers['idempotency-key']));
    expect(find.textContaining('„Moje”'), findsOneWidget);
    expect(by('weld-publish').hitTestable(), findsOneWidget);
    await press(t, by('process-MIG'));
    await press(t, by('process-TIG'));
    await t.enterText(by('weld-amps'), '0120');
    await settle(t);
    expect(find.text('Ponów publikację'), findsOneWidget);
    fx.loseConfirmation = false;
    await press(t, by('weld-publish'));
    expect(fx.sends.last.headers['idempotency-key'],
        fx.sends.first.headers['idempotency-key']);
    expect(fx.sends.last.bodyBytes, fx.sends.first.bodyBytes);
    expect(fx.published, hasLength(1));
    expect(find.text('start'), findsOneWidget);
  });
  testWidgets('inspect, zoom, fit and return without submitting a guess',
      (t) async {
    final fx = GameFixture();
    await fx.start(t);
    await open(t, const WeldGameScreen());
    await t.enterText(by('weld-amps'), '133');
    await press(t, find.byType(Image).first);
    final viewport = by('board-photo-view');
    final controller =
        t.widget<InteractiveViewer>(viewport).transformationController!;
    await t.tap(viewport);
    await t.pump(const Duration(milliseconds: 90));
    await t.tap(viewport);
    await settle(t);
    expect(controller.value.getMaxScaleOnAxis(), closeTo(2.5, 0.001));
    await press(t, by('board-photo-fit'));
    expect(controller.value, Matrix4.identity());
    for (final factor in [2, 4, 6, 6]) {
      await press(t, by('board-photo-zoom'));
      expect(controller.value.getMaxScaleOnAxis(), closeTo(factor, 0.001));
    }
    await press(t, by('board-photo-fit'));
    expect(controller.value, Matrix4.identity());
    await press(t, find.byType(CloseButton));
    expect(find.text('133'), findsOneWidget);
    expect(t.testTextInput.isVisible, isFalse);
    expect(fx.guesses, 0);
    expect(fx.sends, isEmpty);
  });

  testWidgets(
      'closing the challenge photo keeps amperage and the keypad dismissed',
      (t) async {
    final fx = GameFixture();
    await fx.start(t);
    await open(t, WeldComposer(recoveredPhoto: sample));
    final position = t.getTopLeft(by('process-TIG'));
    await t.runAsync(() async {
      await precacheImage(MemoryImage(sample), t.element(by('weld-preview')));
    });
    await settle(t);
    expect(t.getTopLeft(by('process-TIG')), position);
    await t.enterText(by('weld-amps'), '120');
    await settle(t);
    expect(t.testTextInput.isVisible, isTrue);
    await press(t, by('weld-preview'));
    await press(t, find.byType(CloseButton));
    expect(t.testTextInput.isVisible, isFalse);
    expect(find.text('120'), findsOneWidget);
    expect(fx.sends, isEmpty);
  });
  testWidgets('an unpublished photo is hidden even with the preview open',
      (t) async {
    final fx = GameFixture();
    await fx.start(t);
    await open(t, WeldComposer(choosePhoto: () async => sample));
    await press(t, by('weld-pick'));
    await press(t, by('weld-preview'));
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await AccountService.instance.forgetSession();
    await settle(t);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(InteractiveViewer), findsNothing);
    await press(t, find.byType(CloseButton));
    expect(find.byType(Image), findsNothing);
    expect(by('weld-publish'), findsNothing);
    expect(fx.sends, isEmpty);
  });

  testWidgets('a missing picture must load before zoom or a guess is possible',
      (t) async {
    final fx = GameFixture();
    await fx.start(t);
    missingPhoto();
    await open(t, const WeldGameScreen());
    final retry = find.text('Wczytaj zdjęcie ponownie');
    expect(retry, findsOneWidget);
    expect(t.widget<FilledButton>(by('guess-17')).onPressed, isNull);
    expect(find.bySemanticsLabel('Powiększ zdjęcie'), findsNothing);
    await seedPhoto(t);
    await press(t, retry);
    expect(retry, findsNothing);
    await press(t, find.byType(Image).first);
    expect(by('board-photo-view'), findsOneWidget);
    expect(fx.guesses, 0);
  });

  testWidgets('changing account hides the enlarged challenge photo', (t) async {
    final fx = GameFixture();
    await fx.start(t);
    await open(t, const WeldGameScreen());
    await press(t, find.byType(Image).first);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await AccountService.instance.forgetSession();
    await settle(t);
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(find.byType(Image), findsNothing);
  });
  testWidgets('own challenge shows the answer and count but cannot be played',
      (t) async {
    final fx = GameFixture()..mine = true;
    await fx.start(t);
    await open(t, const WeldGameScreen());
    await press(t, by('weld-mine'));
    expect(find.textContaining('Twoja zagadka · 120 A'), findsOneWidget);
    expect(find.textContaining('Liczba prób · 11'), findsOneWidget);
    expect(by('weld-amps'), findsNothing);
    expect(by('guess-17'), findsNothing);
  });
  testWidgets('blocked author does not appear in the game', (t) async {
    final fx = GameFixture()..blocked = true;
    await fx.start(t);
    await open(t, const WeldGameScreen());
    expect(find.textContaining('Na razie nie ma'), findsOneWidget);
    expect(by('guess-17'), findsNothing);
  });
  testWidgets('late response after account change cannot reveal the result',
      (t) async {
    final fx = GameFixture()..wait = Completer<void>();
    await fx.start(t);
    await open(t, const WeldGameScreen());
    await t.enterText(by('weld-amps'), '126');
    await press(t, by('guess-17'));
    expect(fx.guesses, 1);
    await AccountService.instance.forgetSession();
    fx.wait!.complete();
    await settle(t);
    expect(by('result-17'), findsNothing);
    expect(find.textContaining('Konto się zmieniło'), findsOneWidget);
  });
}
