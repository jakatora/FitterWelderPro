import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/services/board_post_draft.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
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
    await BoardPostDraft.replace(guest, first.requestId, edited);
    await expectLater(BoardPostDraft.replace(guest, first.requestId, null), throwsStateError);
    expect((await BoardPostDraft.read(guest))!.text, edited.text);
    await seedSignedInAccount();
    final owner = await LocalRecordOwner.capture();
    expect(await BoardPostDraft.read(owner), isNull);
    await expectLater(BoardPostDraft.replace(guest, edited.requestId, null), throwsException);
    await BoardPostDraft.replace(owner, null, const BoardPostDraft(text: 'Moja spoina', requestId: 's1'));
    await BoardPostDraft.clear(owner);
    expect(await BoardPostDraft.read(owner), isNull);
    await seedGuestAccount();
    expect((await BoardPostDraft.read(await LocalRecordOwner.capture()))!.requestId, 'w2');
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
