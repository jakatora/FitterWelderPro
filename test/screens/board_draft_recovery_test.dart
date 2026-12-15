import 'dart:convert';

import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/board_post_draft.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../support/test_account.dart';

class _Storage extends InMemorySharedPreferencesStore {
  _Storage() : super.empty();
  bool refuse = false;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (refuse && key.startsWith('flutter.board_post_draft_v1_')) return false;
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late _Storage disk;
  late LocalRecordOwner owner;
  late String key;
  late List<http.Request> attempts;
  final jpg = img.encodeJpg(img.Image(width: 8, height: 8));
  const content = 'Kołnierz DN 50';
  final broken = jsonEncode(
      {'text': content, 'requestId': 'old-key', 'photo': 'not-base64!'});
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final previous = SharedPreferencesStorePlatform.instance;
    disk = _Storage();
    SharedPreferencesStorePlatform.instance = disk;
    addTearDown(() => SharedPreferencesStorePlatform.instance = previous);
    PremiumService.instance.resetForTest();
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    owner = await LocalRecordOwner.capture();
    key = 'board_post_draft_v1_${owner.key}';
    prefs = await SharedPreferences.getInstance();
    attempts = [];
    ApiClient.instance.debugSetClient(MockClient((request) async {
      attempts.add(request);
      return http.Response('{}', 429);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
  });

  Future<void> start(WidgetTester t) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(),
            home: Builder(
                builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const BoardPostComposer())),
                        child: const Text('Otwórz')))))));
    await t.tap(find.text('Otwórz'));
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, String label) async {
    final f = find.text(label);
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets('broken photo can be left alone, then recovered before posting',
      (t) async {
    await prefs.setString(key, broken);
    await start(t);
    expect(find.text('Tylko tekst'), findsOneWidget);
    expect(find.text('Opublikuj'), findsNothing);
    expect(find.textContaining('not-base64'), findsNothing);
    await press(t, 'Zostaw bez zmian');
    expect(prefs.getString(key), broken);
    await press(t, 'Otwórz');
    await press(t, 'Zapisz szkic');
    final saved = (await BoardPostDraft.read(owner))!;
    expect(saved.text, content);
    expect(saved.photo, isNull);
    expect(saved.requestId, isNot('old-key'));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await press(t, 'Otwórz');
    expect(find.text(content), findsOneWidget);
    expect(attempts, isEmpty);
    await press(t, 'Opublikuj');
    final body = jsonDecode(utf8.decode(attempts.single.bodyBytes)) as Map;
    expect(body['text'], content);
    expect(body.containsKey('photo'), isFalse);
    expect(attempts.single.headers[kIdempotencyKeyHeader], saved.requestId);
    expect(await saved.isSaved(owner), isTrue);
  });

  testWidgets(
      'invalid JSON requires confirmation, then a new draft can be saved',
      (t) async {
    const raw = '{"photo":"private';
    await prefs.setString(key, raw);
    await start(t);
    expect(find.textContaining('private'), findsNothing);
    expect(find.text('Zapisz szkic'), findsNothing);
    await press(t, 'Usuń szkic');
    await press(t, 'Anuluj');
    expect(prefs.getString(key), raw);
    await press(t, 'Usuń szkic');
    await press(t, 'Usuń bezpowrotnie');
    expect(prefs.containsKey(key), isFalse);
    await t.enterText(find.byType(TextField), 'Drugie podejście');
    await t.pumpAndSettle();
    await press(t, 'Zapisz szkic');
    await press(t, 'Otwórz');
    expect(find.text('Drugie podejście'), findsOneWidget);
    expect(attempts, isEmpty);
  });

  for (final photoOnly in [true, false]) {
    testWidgets(
        'keeps the intact JPEG without a usable id, photo only = $photoOnly',
        (t) async {
      await prefs.setString(
          key,
          jsonEncode({
            'text': photoOnly ? 42 : content,
            'photo': base64Encode(jpg),
            'requestId': 'invalid key',
          }));
      await start(t);
      expect(find.text(photoOnly ? 'Tylko zdjęcie' : 'Tekst i zdjęcie'),
          findsOneWidget);
      await press(t, 'Zapisz szkic');
      final draft = (await BoardPostDraft.read(owner))!;
      expect(draft.text, photoOnly ? '' : content);
      expect(draft.photo, jpg);
      expect(find.text('Usuń zdjęcie'), findsOneWidget);
      expect(attempts, isEmpty);
    });
  }

  testWidgets('account switch hides preview and invalidates recovery',
      (t) async {
    await prefs.setString(key, broken);
    await start(t);
    await t.runAsync(AccountService.instance.invalidateSession);
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsNothing);
    expect(find.text('Zapisz szkic'), findsNothing);
    expect(find.textContaining('Zmieniono konto'), findsOneWidget);
    expect(prefs.getString(key), broken);
    expect(await BoardPostDraft.read(await LocalRecordOwner.capture()), isNull);
    expect(attempts, isEmpty);
  });

  for (final deleting in [false, true]) {
    testWidgets(
        'recovery cannot overwrite a concurrent save, deleting = $deleting',
        (t) async {
      await prefs.setString(key, broken);
      await start(t);
      if (deleting) await press(t, 'Usuń szkic');
      await prefs.setString(
          key, jsonEncode({'text': 'Nowy tekst', 'requestId': 'new'}));
      await press(t, deleting ? 'Usuń bezpowrotnie' : 'Zapisz szkic');
      await press(t, 'Wczytaj ponownie');
      expect(find.text('Nowy tekst'), findsOneWidget);
      expect((await BoardPostDraft.read(owner))!.requestId, 'new');
      expect(attempts, isEmpty);
    });
  }

  testWidgets('a failed write keeps the original for retry', (t) async {
    await prefs.setString(key, broken);
    await start(t);
    disk.refuse = true;
    await press(t, 'Zapisz szkic');
    expect(prefs.getString(key), broken);
    disk.refuse = false;
    await press(t, 'Wczytaj ponownie');
    await press(t, 'Zapisz szkic');
    expect((await BoardPostDraft.read(owner))!.text, content);
    expect(attempts, isEmpty);
  });

  for (final hasId in [true, false]) {
    testWidgets(
        'broken JPEG scan is not posted even if markers look valid, id = $hasId',
        (t) async {
      final bytes = [255, 216, 255, 192, 0, 2, 255, 218, 0, 2, 255, 217];
      await prefs.setString(
          key,
          jsonEncode({
            'text': content,
            if (hasId) 'requestId': 'legacy',
            'photo': base64Encode(bytes),
          }));
      await start(t);
      for (var i = 0; i < 20; i++) {
        if (find.text('Tylko tekst').evaluate().isNotEmpty ||
            find.text('Nie udało się odczytać zdjęcia.').evaluate().isNotEmpty) {
          break;
        }
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pumpAndSettle();
      }
      if (hasId) {
        expect(find.text('Nie udało się odczytać zdjęcia.'), findsOneWidget);
        await press(t, 'Opublikuj');
        expect(find.textContaining('Usuń zdjęcie lub wybierz inne'),
            findsOneWidget);
        await press(t, 'Usuń zdjęcie');
      } else {
        expect(find.text('Tylko tekst'), findsOneWidget);
      }
      await press(t, 'Zapisz szkic');
      final saved = (await BoardPostDraft.read(owner))!;
      expect(saved.text, content);
      expect(saved.photo, isNull);
      expect(attempts, isEmpty);
    });
  }

  test('legacy JPEG accepted, truncated, too large and changed data rejected',
      () async {
    final legacy = {
      'text': content,
      'requestId': 'abcdef',
      'photo': base64Encode(jpg)
    };
    await prefs.setString(key, jsonEncode(legacy));
    expect((await BoardPostDraft.read(owner))!.photo, jpg);
    for (final damaged in [
      {...legacy, 'photo': base64Encode(jpg.sublist(0, jpg.length - 2))},
      {
        ...legacy,
        'photo': base64Encode([1, 2, 3, 4, 255, 217])
      },
      {...legacy, 'photo': 'a' * 480001},
      {...legacy, 'photoSha256': 'changed'},
      {...legacy, 'photo': 3},
      {'text': '', 'requestId': 'a'},
    ]) {
      await prefs.setString(key, jsonEncode(damaged));
      await expectLater(
          BoardPostDraft.read(owner), throwsA(isA<DamagedBoardDraft>()));
    }
    await prefs.setInt(key, 1);
    await expectLater(
        BoardPostDraft.read(owner), throwsA(isA<DamagedBoardDraft>()));
  });
}
