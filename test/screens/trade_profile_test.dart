import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/account_screen.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final saves = <Map<String, dynamic>>[];
  late Map<String, dynamic> identity;
  late AccountService service;
  const materials = '316L, duplex';
  const languages = 'Polski, English B2';
  const work = 'Instalacje chłodnicze i rurociągi procesowe';
  const date = 'Od stycznia';
  final tag = 'a' * 64;
  int failure = 0;
  bool omit = false;
  const form = AccountScreen(professionalOnly: true);
  const people = CommunityBoardScreen(section: BoardSection.people);
  Finder key(String k) => find.byKey(ValueKey(k));
  final expand = find.byType(ExpansionTile);
  final publish = key('public-profile');
  http.Response ok(Object o) =>
      http.Response.bytes(utf8.encode(jsonEncode(o)), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
  Future<void> prepare({bool legacy = false}) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    FeedbackConsent.instance.resetForTest();
    PremiumService.instance.resetForTest();
    BlockedUsers.instance.resetForTest();
    ReportedMessages.instance.resetForTest();
    saves.clear();
    failure = 0;
    omit = false;
    identity = {
      'id': 'owner',
      'email': 'owner@example.invalid',
      'role': 'user',
      'displayName': 'Anna Mazur',
      'profession': 'Monterka',
      'qualifications': 'ISO 9606',
      'experienceYears': 7,
      'processes': ['141'],
      'stamp': 'S-123',
      'publicProfile': false,
      if (!legacy) ...{
        'trade': {'visible': []},
        'profileTag': tag
      }
    };
    service = AccountService.forTesting(MockClient((r) async {
      if (r.method == 'PUT') {
        final req =
            jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
        saves.add(req);
        if (failure != 0) return http.Response('{}', failure);
        if (!omit) identity = {...identity, ...req, 'profileTag': 'b' * 64};
      }
      return ok({'token': 'local-test-token', 'account': identity});
    }));
    AccountService.instance = service;
    await service.signIn('owner@example.invalid', 'testing-password');
    ApiClient.instance.debugSetClient(MockClient((r) async => ok({
          'contacts': [],
          'following': [],
          'messages': [
            {
              'id': 17,
              'room': 'board',
              'device_id': 'd17',
              'author_id': 'a_17',
              'nickname': 'Anna Mazur',
              'text': 'Prace warsztatowe',
              'created_at': '2026-12-01T10:00:00Z',
              'professional_profile': {
                'profession': 'Monterka',
                'processes': ['TIG'],
                'qualifications': 'ISO 9606',
                'experienceYears': 7,
                'stamp': 'SECRET_STAMP',
                'trade': {
                  'materials': materials,
                  'languages': languages,
                  'portfolio': work,
                  'availability': date,
                  'email': 'PRIVATE_EMAIL'
                }
              }
            }
          ]
        })));
  }

  tearDown(() => ApiClient.instance.debugSetClient(null));
  Future<void> show(WidgetTester t, [Widget child = form]) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(theme: buildAppTheme(), home: child)));
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, Finder f) async {
    await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> edit(WidgetTester t, String k, String v) async {
    final field = key('trade-$k');
    await t.ensureVisible(field);
    await t.enterText(field, v);
    await t.pumpAndSettle();
  }

  final save = find.text('Zapisz profil');
  testWidgets(
      'save only selected fields, reload, revoke and preserve private values',
      (t) async {
    await prepare();
    await show(t);
    await press(t, expand);
    await edit(t, 'materials', materials);
    await edit(t, 'languages', languages);
    await edit(t, 'portfolio', work);
    expect(key('share-materials'), findsNothing);
    await press(t, publish);
    expect(t.widget<CheckboxListTile>(key('share-materials')).value, false);
    await press(t, key('share-materials'));
    await press(t, save);
    expect(saves.single['profileTag'], tag);
    expect(saves.single['trade']['visible'], ['materials']);
    expect(saves.single.containsKey('email'), false);
    await show(t);
    expect(t.widget<CheckboxListTile>(key('share-materials')).value, true);
    await press(t, publish);
    await press(t, save);
    expect(saves.last['profileTag'], 'b' * 64);
    expect(saves.last['trade']['visible'], isEmpty);
    expect(saves.last['trade']['portfolio'], work);
    await show(t);
    await press(t, publish);
    expect(t.widget<CheckboxListTile>(key('share-materials')).value, false);
    await press(t, key('share-materials'));
    await press(t, expand);
    await edit(t, 'materials', '');
    expect(key('share-materials'), findsNothing);
    await edit(t, 'materials', 'other');
    expect(t.widget<CheckboxListTile>(key('share-materials')).value, false);
  });
  testWidgets(
      'private details survive offline retry, no blind overwrite after conflict',
      (t) async {
    await prepare();
    await show(t);
    await press(t, expand);
    await edit(t, 'availability', date);
    failure = 503;
    await press(t, save);
    expect(find.text(date), findsOneWidget);
    failure = 0;
    await press(t, find.text('Ponów zapis profilu'));
    expect(saves.first, saves.last);
    expect(identity['trade']['availability'], date);
    expect(identity['trade']['visible'], isEmpty);
    await edit(t, 'availability', 'later');
    failure = 409;
    await press(t, save);
    expect(find.text('Ponów zapis profilu'), findsNothing);
    expect(find.text('later'), findsOneWidget);
    await press(t, key('professional-profile-reload').first);
    expect(find.text('later'), findsNothing);
    expect(find.text(date), findsOneWidget);
    await service.forgetSession();
    await t.pumpAndSettle();
    expect(find.text(date, skipOffstage: false), findsNothing);
  });
  testWidgets(
      'forced session loss erases draft and hides editor from next account',
      (t) async {
    await prepare();
    await show(t);
    await press(t, expand);
    await edit(t, 'portfolio', work);
    await expectLater(
        service.forgetSession(), throwsA(isA<AccountException>()));
    expect(find.text(work), findsOneWidget);
    await service.invalidateSession();
    await t.pumpAndSettle();
    expect(find.text(work, skipOffstage: false), findsNothing);
    identity = {
      ...identity,
      'id': 'someone-else',
      'displayName': 'Klara',
      'email': 'klara@example.invalid'
    };
    await service.signIn('klara@example.invalid', 'testing-password');
    await t.pumpAndSettle();
    await press(t, expand);
    expect(find.text(work), findsNothing);
    expect(saves, isEmpty);
    await press(t, save);
    expect(saves.single['trade']['portfolio'], '');
  });
  testWidgets('a response omitting new fields cannot confirm a save',
      (t) async {
    await prepare();
    await show(t);
    await press(t, expand);
    await edit(t, 'portfolio', work);
    omit = true;
    await press(t, save);
    expect(find.text('Profil zapisany'), findsNothing);
    expect(find.text('Ponów zapis profilu'), findsOneWidget);
    expect(find.text(work), findsOneWidget);
  });
  testWidgets('legacy API never receives a public stamp from the new editor',
      (t) async {
    await prepare(legacy: true);
    await show(t);
    expect(expand, findsNothing);
    await press(t, publish);
    await press(t, save);
    expect(saves, isEmpty);
    await press(t, publish);
    await press(t, save);
    expect(saves.single.containsKey('trade'), false);
  });
  testWidgets(
      'people search and profile display allow only documented public fields',
      (t) async {
    await prepare();
    await show(t, people);
    final input = find.byType(TextField);
    for (final q in ['PRIVATE_EMAIL', 'SECRET_STAMP']) {
      await t.enterText(input, q);
      await t.pumpAndSettle();
      expect(find.text('Anna Mazur'), findsNothing);
    }
    await t.enterText(input, 'Duplex B2 TIG');
    await t.pumpAndSettle();
    await press(t, find.text('Anna Mazur'));
    expect(find.text('Profil fachowca'), findsOneWidget);
    await t.scrollUntilVisible(find.text(work), 240,
        scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    expect(find.text(languages), findsOneWidget);
    expect(find.text(work), findsOneWidget);
    expect(find.text('SECRET_STAMP'), findsNothing);
    expect(find.text('PRIVATE_EMAIL'), findsNothing);
  });
}
