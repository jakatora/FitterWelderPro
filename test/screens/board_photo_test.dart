import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/services/board_post_draft.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/board_photo.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('licznik wpisu uwzględnia emoji, zachowuje wklejony tekst i pozwala go poprawić', (t) async {
    SharedPreferences.setMockInitialValues({});
    await seedSignedInAccount();
    var requests = 0;
    ApiClient.instance.debugSetClient(MockClient((_) async {
      requests++;
      return http.Response('{}', 500);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(theme: buildAppTheme(), home: const BoardPostComposer()),
    ));
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    final excess = '🧤' * 201;
    await t.enterText(field, excess);
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text, excess);
    expect(find.text('402 / 400'), findsOneWidget);
    await t.tap(find.text('Opublikuj'));
    await t.pumpAndSettle();
    expect(find.textContaining('Skróć wpis'), findsOneWidget);
    await t.enterText(field, '  ${'🧤' * 200}  ');
    await t.pumpAndSettle();
    expect(find.text('400 / 400'), findsOneWidget);
    expect(find.textContaining('Skróć wpis'), findsNothing);
    expect(requests, 0);
  });
  test('szkic konta i gościa są osobne, równoległy poprzedni widok nie kasuje nowszej treści', () async {
    SharedPreferences.setMockInitialValues({});
    await seedGuestAccount();
    final guest = await LocalRecordOwner.capture();
    final first = BoardPostDraft(text: 'Pytanie montera', requestId: 'w1');
    await BoardPostDraft.replace(guest, null, first);
    final edited = BoardPostDraft(text: 'Pytanie po pomiarze', requestId: 'w2');
    await BoardPostDraft.replace(guest, first, edited);
    await expectLater(BoardPostDraft.replace(guest, first, null), throwsStateError);
    expect((await BoardPostDraft.read(guest))!.text, edited.text);
    await seedSignedInAccount();
    final owner = await LocalRecordOwner.capture();
    expect(await BoardPostDraft.read(owner), isNull);
    await expectLater(BoardPostDraft.replace(guest, edited, null), throwsException);
    await BoardPostDraft.replace(owner, null, const BoardPostDraft(text: 'Moja spoina', requestId: 's1'));
    await BoardPostDraft.clear(owner);
    expect(await BoardPostDraft.read(owner), isNull);
    await seedGuestAccount();
    expect((await BoardPostDraft.read(await LocalRecordOwner.capture()))!.requestId, 'w2');
  });

  group('Edycja zapisanego wpisu', () {
    late LocalRecordOwner owner;
    late BoardPostDraft original;
    late List<http.Request> attempts;

    Future<void> prepare() async {
      SharedPreferences.setMockInitialValues({});
      PremiumService.instance.resetForTest();
      await seedSignedInAccount();
      await LegalConsent.instance.accept();
      owner = await LocalRecordOwner.capture();
      original = BoardPostDraft(
        text: 'Kołnierz DN 50',
        requestId: 'original',
        photo: img.encodeJpg(img.Image(width: 8, height: 8)),
      );
      await BoardPostDraft.replace(owner, null, original);
      attempts = [];
      ApiClient.instance.debugSetClient(MockClient((request) async {
        attempts.add(request);
        return http.Response('{}', 429);
      }));
    }

    tearDown(() => ApiClient.instance.debugSetClient(null));

    Future<void> open(WidgetTester t) async {
      await prepare();
      await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('Otwórz'),
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const BoardPostComposer())),
              ),
            ),
          ),
        ),
      ));
      await t.tap(find.text('Otwórz'));
      await t.pumpAndSettle();
    }

    testWidgets('odrzucenie zmian zachowuje poprzednie zdjęcie i tekst',
        (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), 'Kołnierz DN 80');
      await t.tap(find.text('Usuń zdjęcie'));
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.tap(find.text('Odrzuć zmiany'));
      await t.pumpAndSettle();
      final restored = await BoardPostDraft.read(owner);
      expect(restored!.text, original.text);
      expect(restored.photo, original.photo);
      expect(restored.requestId, original.requestId);
      await t.tap(find.text('Otwórz'));
      await t.pumpAndSettle();
      expect(find.text(original.text), findsOneWidget);
      expect(find.text('Usuń zdjęcie'), findsOneWidget);
      expect(attempts, isEmpty);
    });

    testWidgets('zapis bez publikacji, kontrola treści i limit wysyłki',
        (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), 'Kołnierz DN 80');
      await t.pumpAndSettle();
      await t.tap(find.text('Zapisz szkic'));
      await t.pumpAndSettle();
      expect(attempts, isEmpty);
      final saved = await BoardPostDraft.read(owner);
      expect(saved!.text, 'Kołnierz DN 80');
      expect(saved.photo, original.photo);
      expect(saved.requestId, isNot(original.requestId));
      await t.tap(find.text('Otwórz'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'idiota');
      await t.tap(find.text('Opublikuj'));
      await t.pumpAndSettle();
      expect(find.textContaining('Usuń obraźliwe słowa'), findsOneWidget);
      expect(attempts, isEmpty);
      await t.enterText(find.byType(TextField), saved.text);
      await t.pump();
      await t.tap(find.text('Opublikuj'));
      await t.pumpAndSettle();
      expect(attempts.single.headers[kIdempotencyKeyHeader], saved.requestId);
      expect(find.textContaining('Limit publikacji'), findsOneWidget);
      expect((await BoardPostDraft.read(owner))!.requestId, saved.requestId);
      expect(find.text('Usuń zdjęcie'), findsOneWidget);
    });

    for (final change in ['usunięcie', 'edycja', 'zmiana zdjęcia', 'odstęp']) {
      testWidgets('nie wysyła otwartego szkicu po zmianie w tle — $change',
          (t) async {
        await open(t);
        final next = switch (change) {
          'usunięcie' => null,
          'edycja' => const BoardPostDraft(text: 'DN 100', requestId: 'newer'),
          'odstęp' => BoardPostDraft(
              text: '${original.text} ',
              requestId: original.requestId,
              photo: original.photo),
          _ => BoardPostDraft(text: original.text, requestId: original.requestId),
        };
        await BoardPostDraft.replace(owner, original, next);
        await t.tap(find.text('Opublikuj'));
        await t.pumpAndSettle();
        expect(attempts, isEmpty);
        expect(find.textContaining('Wpis nie został wysłany'), findsOneWidget);
        expect(find.text(original.text), findsOneWidget);
        final current = await BoardPostDraft.read(owner);
        expect(current?.text, next?.text);
        expect(current?.photo, next?.photo);
        expect(current?.requestId, next?.requestId);
        expect(find.text('Opublikuj'), findsNothing);
        expect(t.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
        expect(find.text('Usuń zdjęcie'), findsNothing);
        await t.tap(find.text('Wczytaj ponownie'));
        await t.pumpAndSettle();
        expect(find.text('Opublikuj'), findsOneWidget);
        expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
            next?.text ?? '');
        expect(find.text('Usuń zdjęcie'),
            next?.photo == null ? findsNothing : findsOneWidget);
        expect(attempts, isEmpty);
      });
    }

    test('ten sam klucz nie pozwala zastąpić ani usunąć nowszej wersji',
        () async {
      await prepare();
      final updated = BoardPostDraft(
          text: '${original.text} ',
          photo: original.photo,
          requestId: original.requestId);
      await BoardPostDraft.replace(owner, original, updated);
      expect(await original.isSaved(owner), isFalse);
      await expectLater(BoardPostDraft.replace(owner, original, null),
          throwsStateError);
      await expectLater(BoardPostDraft.replace(owner, original, original),
          throwsStateError);
      expect(await updated.isSaved(owner), isTrue);
      await BoardPostDraft.replace(owner, updated, null);
      expect(await BoardPostDraft.read(owner), isNull);
    });

    for (final concurrent in [false, true]) {
      testWidgets('publikacja kasuje tylko wysłaną wersję (zmiana: $concurrent)',
          (t) async {
        await open(t);
        ApiClient.instance.debugSetClient(MockClient((request) async {
          attempts.add(request);
          if (concurrent) {
            await BoardPostDraft.replace(owner, original,
                BoardPostDraft(text: 'DN 100', requestId: original.requestId));
          }
          return http.Response.bytes(
              utf8.encode(jsonEncode({
                'message': {
                  'id': 42,
                  'room': 'board',
                  'device_id': 'test',
                  'nickname': 'Jan',
                  'text': original.text,
                  'has_photo': true,
                }
              })),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }));
        await t.tap(find.text('Opublikuj'));
        await t.pumpAndSettle();
        expect(find.text('Otwórz'), findsOneWidget);
        final body = jsonDecode(utf8.decode(attempts.single.bodyBytes));
        expect(body['text'], original.text);
        expect(base64Decode(body['photo']), original.photo);
        final current = await BoardPostDraft.read(owner);
        expect(current?.text, concurrent ? 'DN 100' : null);
        expect(current?.photo, isNull);
      });
    }

    testWidgets('ponowienie tego samego szkicu zachowuje klucz i zdjęcie',
        (t) async {
      await open(t);
      for (var i = 1; i <= 2; i++) {
        await t.tap(find.text('Opublikuj'));
        await t.pumpAndSettle();
        expect(attempts, hasLength(i));
        expect(attempts.last.headers[kIdempotencyKeyHeader], original.requestId);
        expect(find.textContaining('Limit publikacji'), findsOneWidget);
        expect((await BoardPostDraft.read(owner))!.photo, original.photo);
      }
    });

    testWidgets('nowszy szkic blokuje nadpisanie i wysyłkę starych zmian',
        (t) async {
      await open(t);
      await BoardPostDraft.replace(owner, original,
          const BoardPostDraft(text: 'DN 100', requestId: 'newer'));
      await t.enterText(find.byType(TextField), 'DN 80');
      await t.pump();
      await t.tap(find.text('Zapisz szkic'));
      await t.pumpAndSettle();
      expect(find.textContaining('Nie zapisano szkicu'), findsOneWidget);
      expect(find.text('DN 80'), findsOneWidget);
      await t.tap(find.text('Opublikuj'));
      await t.pumpAndSettle();
      expect(find.textContaining('Wpis nie został wysłany'), findsOneWidget);
      expect(attempts, isEmpty);
      expect((await BoardPostDraft.read(owner))!.text, 'DN 100');
    });

    testWidgets('po zmianie konta znika treść, zdjęcie i przyciski edycji',
        (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), 'Zmieniony tekst');
      await t.pump();
      await AccountService.instance.invalidateSession();
      await t.pumpAndSettle();
      expect(find.textContaining('Zmieniono konto'), findsOneWidget);
      expect(find.text('Zmieniony tekst'), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.text('Zapisz szkic'), findsNothing);
      expect(find.text('Opublikuj'), findsNothing);
      expect(await BoardPostDraft.read(await LocalRecordOwner.capture()), isNull);
      expect(attempts, isEmpty);
    });
  });

  testWidgets(
      'zdjęcie bez opisu: podgląd, usunięcie, zachowanie po błędzie, ponowienie tym samym kluczem',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    PremiumService.instance.resetForTest();
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    final converted = await t.runAsync(() => prepareBoardPhoto(
        XFile(File('assets/workshop/kolnierz.jpg').absolute.path)));
    expect(converted, isNotNull);
    final jpeg = converted!;
    final decoded = img.decodeJpg(jpeg)!;
    expect(decoded.width, lessThanOrEqualTo(1400));
    expect(decoded.height, lessThanOrEqualTo(1400));
    expect(jpeg.length, lessThanOrEqualTo(360000));
    var cameraCalls = 0;
    final keys = <String?>[];
    ApiClient.instance.debugSetClient(MockClient((request) async {
      expect(request.url.path, '/api/fitter/chat/board/photo-posts');
      final body = jsonDecode(request.body);
      expect(body['text'], '');
      expect(base64Decode(body['photo']), jpeg);
      keys.add(request.headers['Idempotency-Key']);
      if (keys.length == 1) return http.Response('{}', 400);
      return http.Response(
          jsonEncode({
            'message': {
              'id': 8,
              'room': 'board',
              'device_id': 'test',
              'nickname': 'Jan',
              'text': '',
              'has_photo': true
            }
          }),
          200);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: Builder(
                builder: (c) => Scaffold(
                    body: TextButton(
                        child: const Text('Otwórz'),
                        onPressed: () => Navigator.push(
                            c,
                            MaterialPageRoute(
                                builder: (_) => BoardPostComposer(
                                    capturePhoto: () async => ++cameraCalls == 1 ? null : jpeg,
                                    choosePhoto: () async => jpeg)))))))));
    await t.tap(find.text('Otwórz'));
    await t.pumpAndSettle();
    await t.tap(find.text('Wybierz zdjęcie'));
    await t.pumpAndSettle();
    expect(find.text('Usuń zdjęcie'), findsOneWidget);
    await t.tap(find.text('Usuń zdjęcie'));
    await t.pumpAndSettle();
    expect(find.text('Wybierz zdjęcie'), findsOneWidget);
    await t.tap(find.text('Zrób zdjęcie'));
    await t.pumpAndSettle();
    expect(find.text('Usuń zdjęcie'), findsNothing);
    await t.tap(find.text('Zrób zdjęcie'));
    await t.pumpAndSettle();
    expect(find.text('Opublikuj').hitTestable(), findsOneWidget);
    await t.tap(find.text('Opublikuj'));
    await t.pumpAndSettle();
    expect(find.textContaining('Nie potwierdzono publikacji'), findsOneWidget);
    expect(find.text('Usuń zdjęcie'), findsOneWidget);
    await t.binding.handlePopRoute(); await t.pumpAndSettle();
    expect(find.text('Zamknąć wpis?'), findsOneWidget);
    await t.tap(find.text('Wróć do edycji')); await t.pumpAndSettle();
    expect(find.text('Usuń zdjęcie'), findsOneWidget);
    await t.tap(find.byType(BackButton)); await t.pumpAndSettle();
    await t.tap(find.text('Zachowaj szkic')); await t.pumpAndSettle();
    expect(keys, hasLength(1));
    await t.tap(find.text('Otwórz')); await t.pumpAndSettle();
    expect(find.text('Szkic wpisu'), findsOneWidget);
    expect(find.text('Usuń zdjęcie'), findsOneWidget);
    expect(find.text('Opublikuj').hitTestable(), findsOneWidget);
    await t.tap(find.text('Opublikuj'));
    await t.pumpAndSettle();
    expect(find.text('Otwórz'), findsOneWidget);
    expect(keys, hasLength(2));
    expect(keys.first, isNotEmpty);
    expect(keys.last, keys.first);
    await t.tap(find.text('Otwórz')); await t.pumpAndSettle();
    expect(find.text('Nowy wpis'), findsOneWidget);
    expect(find.text('Wybierz zdjęcie'), findsOneWidget);
  });
}
