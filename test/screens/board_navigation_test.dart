import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'dart:convert';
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
      'Ludzie',
      'Zapisane',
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
  testWidgets('Narzędzia dostępne z dołu bez zgody na społeczność', (t) async {
    await t.pumpWidget(app(const RootGate()));
    await t.pumpAndSettle();
    expect(find.text('Otwórz społeczność'), findsOneWidget);
    expect(find.widgetWithText(NavigationDestination, 'Narzędzia'),
        findsOneWidget);
    expect(reads, isEmpty);
    await t.tap(find.widgetWithText(NavigationDestination, 'Zapisane'));
    await t.pumpAndSettle();
    expect(find.text('Zapisane wpisy'), findsOneWidget);
    expect(reads, isEmpty);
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
}
