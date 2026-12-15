import 'dart:convert';
import 'package:cut_list_app/feedback/feedback_uploader.dart';
import 'package:cut_list_app/feedback/feedback_store.dart';
import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/screens/product_feedback_screen.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final lang in AppLanguage.values) {
    testWidgets('Unsent feedback survives Back until discarded ($lang)',
        (tester) async {
      FeedbackStore.instance.resetForTest();
      SharedPreferences.setMockInitialValues({});
      final pl = lang == AppLanguage.pl;
      await tester.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(lang),
          child: const MaterialApp(home: Scaffold(body: ProductFeedbackTile()))));
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.byType(ProductFeedbackTile));
      final field = find.byType(TextFormField);
      await tester.enterText(field, 'FN 30,5');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tap(find.text(pl ? 'Pisz dalej' : 'Keep writing'));
      expect(find.text('FN 30,5'), findsOneWidget);
      await tap(find.byType(BackButton));
      await tap(find.text(pl ? 'Porzuć' : 'Discard'));
      expect(find.byType(ProductFeedbackTile), findsOneWidget);
      await tap(find.byType(ProductFeedbackTile));
      expect(find.text('FN 30,5'), findsNothing);
      await tester.enterText(field, '   ');
      await tester.pumpAndSettle();
      await tap(find.byType(BackButton));
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ProductFeedbackTile), findsOneWidget);
      expect(await FeedbackStore.instance.list(), isEmpty);
    });
  }

  testWidgets(
      'module feedback includes its name once and keeps the mail category on retry',
      (tester) async {
    FeedbackStore.instance.resetForTest();
    FeedbackConsent.instance.resetForTest();
    FeedbackUploader.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    final items = <Map<String, dynamic>>[];
    final client = MockClient((req) async {
      items.add((jsonDecode(req.body)['items'] as List).single
          as Map<String, dynamic>);
      return items.length == 1
          ? http.Response('{}', 503)
          : http.Response('{"accepted":1,"duplicates":0}', 200);
    });
    final lang = AppLanguageController(AppLanguage.pl);
    await tester.pumpWidget(AppLanguageScope(
        controller: lang,
        child: MaterialApp(
            home: ProductFeedbackScreen(
                module: (id: 'iso_notebook', name: 'Zeszyt ISO'),
                initialProblem: true,
                sendReport: (id) => FeedbackUploader.instance
                    .sendExplicit(id, client: client)))));
    await tester.pumpAndSettle();
    expect(find.text('Zeszyt ISO'), findsOneWidget);
    expect(find.text('Co działa źle?'), findsOneWidget);
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.enterText(
        find.byType(TextFormField), 'Brak kolana. test@example.org');
    await tap(find.text('Wyślij prywatnie'));
    expect(items.single['text'], '[Zeszyt ISO]\nBrak kolana. ***');
    expect(items.single['skill'], 'iso_notebook');
    expect(items.single['tool'], 'home.problem');
    await tap(find.text('Pomysł'));
    await tap(find.byTooltip('Ponów wysyłkę'));
    expect(items.last, items.first);
    await tester.enterText(find.byType(TextFormField), 'Dodaj obrót.');
    await tap(find.text('Wyślij prywatnie'));
    expect(items.last['text'], '[Zeszyt ISO]\nDodaj obrót.');
    expect(items.last['tool'], 'home.idea');
    expect(items.length, 3);
  });

  testWidgets(
      'a private report survives failed delivery and reopening; retry uses the same ID',
      (tester) async {
    FeedbackStore.instance.resetForTest();
    FeedbackConsent.instance.resetForTest();
    FeedbackUploader.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    final ids = <String>[];
    final client = MockClient((req) async {
      final item = (jsonDecode(req.body)['items'] as List).single;
      expect(req.url.path, '/api/fitter/feedback');
      expect(item['tool'], 'home.problem');
      expect(item['text'], 'Zapis projektu nie działa.');
      ids.add(item['id'] as String);
      return ids.length == 1
          ? http.Response('{}', 503)
          : http.Response('{"accepted":1,"duplicates":0}', 200);
    });
    final lang = AppLanguageController(AppLanguage.pl);
    Future<void> open() async {
      await tester.pumpWidget(AppLanguageScope(
          controller: lang,
          child: MaterialApp(
              home: ProductFeedbackScreen(
                  sendReport: (id) => FeedbackUploader.instance
                      .sendExplicit(id, client: client)))));
      await tester.pumpAndSettle();
    }

    await open();
    await tester.tap(find.text('Wyślij prywatnie'));
    await tester.pumpAndSettle();
    expect(find.text('Wpisz treść zgłoszenia.'), findsOneWidget);
    await tester.tap(find.text('Problem'));
    await tester.enterText(
        find.byType(TextFormField), 'Zapis projektu nie działa.');
    await tester.pumpAndSettle();
    expect(find.text('Wpisz treść zgłoszenia.'), findsNothing);
    await tester.tap(find.text('Wyślij prywatnie'));
    await tester.pumpAndSettle();
    expect(find.text('Oczekujące na wysłanie'), findsOneWidget);
    expect(find.text('Zgłoszenie przyjęte'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await open();
    await tester.tap(find.byTooltip('Ponów wysyłkę'));
    await tester.pumpAndSettle();
    expect(find.text('Zgłoszenie przyjęte'), findsOneWidget);
    expect(find.text('Oczekujące na wysłanie'), findsNothing);
    expect(ids.length, 2);
    expect(ids[1], ids[0]);
  });
  testWidgets(
      'reviewing and removing one pending report makes no network request',
      (tester) async {
    FeedbackStore.instance.resetForTest();
    FeedbackConsent.instance.resetForTest();
    FeedbackUploader.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    var requests = 0;
    final client = MockClient((req) async {
      requests++;
      return http.Response('{}', 429);
    });
    final lang = AppLanguageController(AppLanguage.pl);
    Future<void> open() async {
      await tester.pumpWidget(AppLanguageScope(
          controller: lang,
          child: MaterialApp(
              home: ProductFeedbackScreen(
                  sendReport: (id) => FeedbackUploader.instance
                      .sendExplicit(id, client: client)))));
      await tester.pumpAndSettle();
    }

    await open();
    const first = 'Opisy rur na małym ekranie';
    const second = 'Eksport listy projektu';
    for (final body in [first, second]) {
      await tester.enterText(find.byType(TextFormField), body);
      final send = find.text('Wyślij prywatnie');
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.textContaining('dzienny limit'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
    await open();
    Future<void> details() async {
      final item = find.text(first);
      await tester.scrollUntilVisible(item, 180,
          scrollable: find
              .descendant(
                  of: find.byType(ListView), matching: find.byType(Scrollable))
              .first);
      await tester.tap(item);
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsOneWidget);
      expect(tester.widget<SelectableText>(find.byType(SelectableText)).data,
          first);
    }

    await details();
    await tester.tap(find.text('Zamknij'));
    await tester.pumpAndSettle();
    expect((await FeedbackStore.instance.list()).length, 2);
    await details();
    await tester.tap(find.text('Usuń z kolejki'));
    await tester.pumpAndSettle();
    expect((await FeedbackStore.instance.list()).map((item) => item.text),
        [second]);
    expect(requests, 2);
  });

  testWidgets('Szybkie ponowienie używa tego samego ID po zerwaniu połączenia',
      (t) async {
    FeedbackStore.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    final ids = <String>[];
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: ProductFeedbackScreen(sendReport: (id) async {
          ids.add(id);
          if (ids.length == 1) throw http.ClientException('offline');
          await FeedbackStore.instance.markSent([id]);
          return const UploadOutcome(status: UploadStatus.done, sent: 1);
        }))));
    await t.pumpAndSettle();
    await t.enterText(
        find.byType(TextFormField), 'Proszę o filtr po materiale.');
    await t.tap(find.text('Wyślij prywatnie'));
    await t.pumpAndSettle();
    expect(find.text('Zgłoszenie przyjęte'), findsNothing);
    expect(find.text('Ponów teraz').hitTestable(), findsOneWidget);
    await t.tap(find.text('Ponów teraz'));
    await t.pumpAndSettle();
    expect(ids, hasLength(2));
    expect(ids.first, ids.last);
    expect(find.text('Zgłoszenie przyjęte'), findsOneWidget);
    expect(find.text('Ponów teraz'), findsNothing);
    expect(await FeedbackStore.instance.list(), isEmpty);
  });
  testWidgets(
      'Odrzucone zgłoszenie można poprawić bez utraty oryginału ani powielenia nazwy modułu',
      (t) async {
    FeedbackStore.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    final ids = <String>[];
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: ProductFeedbackScreen(
                module: (id: 'iso_notebook', name: 'Zeszyt ISO'),
                initialProblem: true,
                sendReport: (id) async {
                  ids.add(id);
                  await FeedbackStore.instance.markBlocked([id]);
                  return const UploadOutcome(
                      status: UploadStatus.blocked, blocked: 1);
                }))));
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextFormField), 'Brak kolana.');
    await tap(find.text('Wyślij prywatnie'));
    expect(find.byTooltip('Ponów wysyłkę'), findsNothing);
    expect(find.text('Ponów teraz'), findsNothing);
    await tap(find.text('Treść odrzucona'));
    await tap(find.text('Popraw kopię'));
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Brak kolana.');
    expect(ids, hasLength(1));
    await t.enterText(find.byType(TextFormField), 'Brak drugiego kolana.');
    await tap(find.text('Wyślij prywatnie'));
    expect(ids, hasLength(2));
    expect(ids.first, isNot(ids.last));
    final queue = await FeedbackStore.instance.list();
    expect(queue.map((e) => e.text),
        ['[Zeszyt ISO]\nBrak kolana.', '[Zeszyt ISO]\nBrak drugiego kolana.']);
    expect(queue.every((e) => e.tool == 'home.problem'), isTrue);
  });
}
