// This opt-in Flutter test lives under tool so ordinary test runs skip rendering PNGs.
// ignore_for_file: invalid_use_of_visible_for_testing_member
// Visual QA for account and community routes, using fixtures on this device.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/l10n/app_localizations.dart';
import 'package:cut_list_app/data/help_entries.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cut_list_app/legal/legal_texts.dart';
import 'package:cut_list_app/models/job_listing.dart';
import 'package:cut_list_app/screens/account_screen.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/screens/home_screen.dart';
import 'package:cut_list_app/screens/consent_screen.dart';
import 'package:cut_list_app/screens/help_screen.dart';
import 'package:cut_list_app/screens/job_add_screen.dart';
import 'package:cut_list_app/screens/jobs_screen.dart';
import 'package:cut_list_app/screens/legal_screen.dart';
import 'package:cut_list_app/screens/onboarding_name_screen.dart';
import 'package:cut_list_app/screens/premium_screen.dart';
import 'package:cut_list_app/screens/profile_screen.dart';
import 'package:cut_list_app/screens/register_screen.dart';
import 'package:cut_list_app/screens/welder_identity_setup_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/data_backup.dart';
import 'package:cut_list_app/services/chat_service.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:cut_list_app/screens/product_feedback_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import '../../test/support/test_account.dart';
import '../../test/support/test_database.dart';
import 'package:cut_list_app/database/welder_certificate_dao.dart';
import 'package:cut_list_app/domain/qualification/welder_certificate.dart';
import '../../test/test_prefs.dart';

const rooms = [
  ChatRoom(
      id: 'general',
      namePl: 'Ogólny',
      nameEn: 'General',
      descPl: 'Rozmowy o pracy w warsztacie i na montażu',
      descEn: 'Field and workshop conversations'),
  ChatRoom(
      id: 'welding',
      namePl: 'Spawanie',
      nameEn: 'Welding',
      descPl: 'Metody, materiały i praktyka',
      descEn: 'Methods, materials and practice'),
  ChatRoom(
      id: 'fitting',
      namePl: 'Montaż',
      nameEn: 'Fitting',
      descPl: 'Trasy, cięcia i dopasowanie rur',
      descEn: 'Pipe routes, cuts and fit-up'),
];
const offer = JobListing(
    id: 'fixture',
    title: 'Monter rurociągów przemysłowych',
    company: 'Przykładowy zakład',
    location: 'Gdańsk',
    description:
        'Montaż rurociągów ze stali nierdzewnej na podstawie dokumentacji.',
    requirementsCsv: 'TIG 141, rysunek izometryczny',
    rate: '85 zł/h',
    createdAt: 1795500000000,
    contactEmail: 'praca@example.test');

http.Response _response(int code, dynamic value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), code,
        headers: {'content-type': 'application/json; charset=utf-8'});
Future<void> frame(WidgetTester tester, [int count = 4]) async {
  for (var n = 0; n < count; n++) {
    await tester.pump(const Duration(milliseconds: 125));
  }
}

Future<void> tapVisible(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: .45);
  await frame(tester, 3);
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await frame(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useTestDatabase();
  final output = Platform.environment['FWP_COMMUNITY_RENDERS'];
  final ids = Platform.environment['FWP_COMMUNITY_FILTER']?.split(',').toSet();
  final layouts =
      Platform.environment['FWP_COMMUNITY_LAYOUTS']?.split(',').toSet();
  final language = Platform.environment['FWP_COMMUNITY_LANGUAGE'] == 'en'
      ? AppLanguage.en
      : AppLanguage.pl;
  final pl = language == AppLanguage.pl;
  final scale =
      double.tryParse(Platform.environment['FWP_COMMUNITY_SCALE'] ?? '1') ?? 1;
  final scenes = <String, Widget Function()>{
    'tablica':()=>const CommunityBoardScreen(),
    'nowy-wpis':()=>const CommunityBoardScreen(),
    'pulpit-uwagi':()=>const HomeScreen(),
    'komentarze':()=>const CommunityBoardScreen(),
    'uwagi':()=>const ProductFeedbackScreen(),
    'uwagi-problem':()=>const ProductFeedbackScreen(),
    'konto': () => const AccountScreen(),
    'konto-odmowa': () => const AccountScreen(),
    'konto-wylogowanie-offline': () => const AccountScreen(),
    'konto-zachowana-sesja': () => const AccountScreen(),
    'rejestracja': () => const RegisterScreen(),
    'konto-zalogowane': () => const AccountScreen(),
    'moderacja': () => const AdminReportsScreen(),
    'profil': () => const ProfileScreen(),
    'stempel': () => const WelderIdentitySetupScreen(),
    'przedstawienie': () => OnboardingNameScreen(onDone: () {}),
    'zgoda': () => ConsentScreen(onAccepted: () {}),
    'prywatnosc': () => LegalScreen(document: privacyPolicy),
    'regulamin': () => LegalScreen(document: termsOfUse),
    'pomoc': () => const HelpScreen(),
    'pomoc-wynik': () => const HelpScreen(),
    'pomoc-brak': () => const HelpScreen(),
    'czat-pokoje': () => ChatScreen(loadRooms: () async => rooms),
    'czat-lista-zalogowana': () => ChatScreen(loadRooms: () async => rooms),
    'czat-lista-offline': () => const ChatScreen(),
    'czat-rozmowa': () => ChatScreen(loadRooms: () async => rooms),
    'czat-blad': () => ChatScreen(
        loadRooms: () async => throw const SocketException('offline')),
    'czat-pusty': () => ChatScreen(loadRooms: () async => []),
    'oferty': () =>
        JobsScreen(loadListings: ({String? locationLike}) async => [offer]),
    'oferta-szczegoly': () =>
        JobsScreen(loadListings: ({String? locationLike}) async => [offer]),
    'oferty-puste': () =>
        JobsScreen(loadListings: ({String? locationLike}) async => []),
    'oferty-blad': () => JobsScreen(
        loadListings: ({String? locationLike}) async =>
            throw const SocketException('offline')),
    'oferta-formularz': () => const JobAddScreen(),
    'premium': () => const PremiumScreen(),
    'konto-zmiana-hasla': () => const AccountScreen(),
    'konto-usuniecie': () => const AccountScreen(),
    'profil-wycofanie': () => const ProfileScreen(),
    'profil-blokady': () => const ProfileScreen(),
    'profil-usuniecie': () => const ProfileScreen(openDeleteOnStart: true),
    'profil-usuniecie-koniec': () =>
        const ProfileScreen(openDeleteOnStart: true),
    'konto-usuniecie-koniec': () => const AccountScreen(),
    'czat-zgloszenie': () => ChatScreen(loadRooms: () async => rooms),
    'czat-blokada': () => ChatScreen(loadRooms: () async => rooms),
    'pomoc-informacja': () => const HelpScreen(),
    'oferta-publikacja': () => const JobAddScreen(),
    'stempel-bledy': () => const WelderIdentitySetupScreen(),
    'stempel-zmiana': () => const WelderIdentitySetupScreen(),
    'stempel-zmiana-koniec': () => const WelderIdentitySetupScreen(),
    'konto-blad': () => const AccountScreen(),
    'konto-zawodowy': () => const AccountScreen(professionalOnly: true),
    'profil-zgody': () => const ProfileScreen(),
    'stempel-przeniesienie': () => const WelderIdentitySetupScreen(),
    'moderacja-raport': () => const AdminReportsScreen(),
    'moderacja-brak': () => const AdminReportsScreen(),
    'moderacja-blad': () => const AdminReportsScreen(),
    'przedstawienie-aktywne': () => OnboardingNameScreen(onDone: () {}),
    'zgoda-aktywna': () => ConsentScreen(onAccepted: () {}),
    'pomoc-odpowiedz': () => const HelpScreen(),
    'czat-menu': () => ChatScreen(loadRooms: () async => rooms),
    'czat-pisanie': () => ChatScreen(loadRooms: () async => rooms),
    'czat-pokoj-blad': () => ChatScreen(loadRooms: () async => rooms),
    'czat-pokoj-pusty': () => ChatScreen(loadRooms: () async => rooms),
    'oferty-filtr': () => JobsScreen(
        loadListings: ({String? locationLike}) async =>
            locationLike == null ? [offer] : []),
    'oferta-opuszczenie': () => const JobAddScreen(),
    'czat-retencja': () => ChatScreen(loadRooms: () async => rooms),
    'czat-zablokowane': () => ChatScreen(loadRooms: () async => rooms),
    'czat-klawiatura': () => ChatScreen(loadRooms: () async => rooms),
    'czat-utrata-polaczenia': () => ChatScreen(loadRooms: () async => rooms),
    'konto-klawiatura': () => const AccountScreen(),
    'rejestracja-klawiatura': () => const RegisterScreen(),
    'profil-kopia': () => const ProfileScreen(),
    'profil-kopia-ostrzezenie': () => const ProfileScreen(),
    'profil-kopia-wiele-kont': () => const ProfileScreen(),
    'profil-kopia-przed': () => const ProfileScreen(),
    'profil-kopia-przed-koniec': () => const ProfileScreen(),
    'czat-wielowiersz': () => ChatScreen(loadRooms: () async => rooms),
    'moderacja-statusy': () => const AdminReportsScreen(),
    'oferta-ladowanie': () => JobsScreen(
        loadListings: ({String? locationLike}) =>
            Completer<List<JobListing>>().future),
  };
  setUpAll(() async {
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf')))
        .load();
    await (FontLoader('WorkshopRoboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });
  for (final (mode, size) in [
    ('telefon', const Size(390, 844)),
    ('windows', const Size(1120, 800)),
    if (layouts?.any((s) => s.startsWith('maly-')) ?? false)
      ('maly', const Size(320, 600)),
    if (layouts?.any((s) => s.startsWith('poziom-')) ?? false)
      ('poziom', const Size(844, 390)),
  ]) {
    for (final materialReference in [false, true]) {
      final label = mode + (materialReference ? '-material' : '-jasny');
      if (layouts != null && !layouts.contains(label)) continue;
      for (final item in scenes.entries) {
        if (ids != null && !ids.contains(item.key)) continue;
        testWidgets('$label ${item.key}', (tester) async {
          seedOnboardedUser(extra: {
            'fitter_device_id': '1123456789abcdef0123456789abcdef',
            'fitter_install_secret':
                'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789-_AbCdE',
            if (item.key == 'czat-zablokowane')
              'blocked_authors_v1': jsonEncode(
                  {'a_1': 'Anna Kowalska', 'a_2': 'Marek Kowalczyk'}),
            if (item.key == 'profil-blokady')
              'blocked_authors_v1': jsonEncode({'a_example': 'Anna Kowalska'}),
            if (item.key.startsWith('stempel-zmiana'))
              'welder_identity_v1': jsonEncode({
                'stamp': 'JK-014',
                'gdprConsentAt': '2026-11-30T06:00:00Z',
                'qualificationDeclaredAt': '2026-11-30T06:00:00Z',
              }),
            if (item.key == 'stempel-przeniesienie')
              'welder_identity_v1': jsonEncode({
                'stamp': 'JK-015',
                'pendingCertificateTransferFrom': 'JK-014',
                'gdprConsentAt': '2026-11-30T06:00:00.000Z',
                'qualificationDeclaredAt': '2026-11-30T06:00:00.000Z'
              }),
          });
          if ([
            'konto-odmowa',
            'konto-wylogowanie-offline',
            'konto-zachowana-sesja'
          ].contains(item.key)) {
            FlutterSecureStorage.setMockInitialValues(
                item.key == 'konto-zachowana-sesja'
                    ? {'railway_account_session_v1': 'fixture-offline'}
                    : {});
            final service =
                AccountService.forTesting(MockClient((request) async {
              if (item.key == 'konto-odmowa') {
                return _response(401, {
                  'error': {'message': 'Nieprawidłowy e-mail lub hasło.'}
                });
              }
              if (request.url.path.endsWith('/login')) {
                return _response(200, {
                  'token': 'fixture-A',
                  'account': {
                    'id': 'A',
                    'displayName': 'Anna Kowalska',
                    'email': 'anna@example.test'
                  }
                });
              }
              return http.Response('Maintenance', 503);
            }));
            AccountService.instance = service;
            if (item.key == 'konto-wylogowanie-offline') {
              await service.signIn('anna@example.test', 'fixture-password');
            } else {
              await service.load();
            }
          } else if (item.key.startsWith('moderacja-')) {
            FlutterSecureStorage.setMockInitialValues({});
            final account = AccountService.forTesting(MockClient((req) async {
              if (req.url.path.endsWith('/login')) {
                return _response(200, {
                  'token': 'fixture',
                  'account': {
                    'id': 'admin',
                    'displayName': 'Marta',
                    'email': 'marta@example.test',
                    'role': 'admin'
                  }
                });
              }
              if (item.key == 'moderacja-blad') return _response(503, {});
              return _response(200, {
                'items': [
                  if (['moderacja-raport', 'moderacja-statusy']
                      .contains(item.key))
                    {
                      'id': 7,
                      'tool': 'Lista cięć',
                      'occurrences': 2,
                      'text':
                          'Po powrocie do projektu chcę zobaczyć ostatni wybrany odcinek.',
                      'receivedAt': '2026-11-30T07:00:00Z',
                      'app': 'Fitter Welder Pro',
                      'platform': 'Windows',
                      'status': 'in_progress'
                    },
                ]
              });
            }));
            AccountService.instance = account;
            await account.signIn('marta@example.test', 'fixture-password');
          } else if ([
            'konto-zalogowane',
            'nowy-wpis',
            'konto-zmiana-hasla',
            'konto-usuniecie',
            'konto-usuniecie-koniec',
            'konto-zawodowy',
            'czat-rozmowa',
            'czat-menu',
            'czat-zgloszenie',
            'czat-blokada',
            'czat-pisanie',
            'czat-retencja',
            'czat-zablokowane',
            'czat-klawiatura',
            'czat-wielowiersz',
            'czat-utrata-polaczenia',
            'czat-lista-zalogowana',
            'czat-lista-offline',
            'moderacja'
          ].contains(item.key)) {
            await seedSignedInAccount();
          } else {
            await seedGuestAccount();
          }
          PremiumService.instance.resetForTest();
          var successfulReads = 0;
          ApiClient.instance.debugSetClient(MockClient((req) async {
            if (req.url.path.endsWith('/chat/rooms') &&
                item.key == 'czat-lista-offline') {
              return _response(500, {});
            }
            if (req.url.path.endsWith('/device/register')) {
              return _response(201, {'registered': true, 'author_id': 'a_me'});
            }
            if (req.url.path.endsWith('/chat/messages') &&
                item.key == 'czat-pokoj-blad') {
              return _response(503, {});
            }
            if (req.url.path.endsWith('/chat/messages') &&
                item.key == 'czat-pokoj-pusty') {
              return _response(200, {'messages': []});
            }
            if (req.url.path.endsWith('/chat/messages') &&
                item.key == 'czat-utrata-polaczenia' &&
                successfulReads++ > 0) {
              throw const SocketException('offline');
            }
            if (req.url.path.endsWith('/chat/messages')) {
              return _response(200, {
                if (['czat-retencja', 'czat-klawiatura', 'czat-wielowiersz']
                    .contains(item.key))
                  'retained_since': DateTime.now()
                      .toUtc()
                      .subtract(const Duration(days: 30))
                      .toIso8601String(),
                'messages': [
                  if (item.key == 'czat-retencja')
                    {
                      'id': 8,
                      'room': 'general',
                      'device_id': 'old',
                      'author_id': 'a_old',
                      'nickname': 'Marek',
                      'text': 'OLD-EXPIRED',
                      'created_at': DateTime.now()
                          .toUtc()
                          .subtract(const Duration(days: 35))
                          .toIso8601String(),
                      'mine': false
                    },
                  for (final (i, name, msg, mine) in [
                    (
                      1,
                      'Anna Kowalska',
                      'Czy na liście cięć widać też naddatek?',
                      false
                    ),
                    (
                      2,
                      'Marek Kowalczyk',
                      'Tak. Otwórz szczegóły odcinka w projekcie.',
                      true
                    )
                  ])
                    {
                      'id': i,
                      'room': 'general',
                      'device_id': 'example$i',
                      'author_id': 'a_$i',
                      'nickname': name,
                      'text': msg,
                      'created_at': DateTime.now()
                          .subtract(Duration(minutes: 10 - i))
                          .toUtc()
                          .toIso8601String(),
                      'mine': mine,
                      'flags': 0
                    }
                ]
              });
            }
            return _response(503, {});
          }));
          addTearDown(() => ApiClient.instance.debugSetClient(null));
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          final theme = materialReference
              ? ThemeData(
                  colorScheme: ColorScheme.fromSeed(
                      seedColor: kArc, brightness: Brightness.light),
                  useMaterial3: true,
                  dialogTheme: DialogThemeData(
                      constraints: buildAppTheme().dialogTheme.constraints,
                      insetPadding: buildAppTheme().dialogTheme.insetPadding))
              : buildAppTheme();
          const boundary = Key('capture');
          await tester.pumpWidget(AppLanguageScope(
              controller: AppLanguageController(language),
              child: RepaintBoundary(
                  key: boundary,
                  child: MaterialApp(
                    debugShowCheckedModeBanner: false,
                    theme: theme.copyWith(
                        textTheme: theme.textTheme.apply(fontFamily: 'Roboto'),
                        primaryTextTheme:
                            theme.primaryTextTheme.apply(fontFamily: 'Roboto')),
                    builder: (context, child) => MediaQuery(
                        data: MediaQuery.of(context)
                            .copyWith(textScaler: TextScaler.linear(scale)),
                        child: child!),
                    locale: Locale(pl ? 'pl' : 'en'),
                    supportedLocales: AppLocalizations.supportedLocales,
                    localizationsDelegates: const [
                      AppLocalizations.delegate,
                      GlobalMaterialLocalizations.delegate,
                      GlobalWidgetsLocalizations.delegate,
                      GlobalCupertinoLocalizations.delegate
                    ],
                    home: item.value(),
                  ))));
          await frame(tester);
          if(item.key=='pulpit-uwagi') {
            final tile=find.text(pl?'Pomysł lub problem':'Ideas and issues');
            await tester.scrollUntilVisible(tile,220,scrollable:find.byType(Scrollable).first);
            await frame(tester);
            expect(tile.hitTestable(),findsOneWidget);
          }
          if(item.key=='nowy-wpis') {
            await tester.tap(find.text(pl?'Dodaj wpis':'Create post'));
            await frame(tester,8);
            expect(find.text(pl?'Nowy wpis':'New post'),findsOneWidget);
          }
          if(item.key=='komentarze') {
            final comments=find.textContaining(pl?'Komentarze ·':'Comments ·');
            expect(comments,findsWidgets);
            await tester.tap(comments.first);
            await frame(tester,8);
          }
          if(item.key=='uwagi-problem') {
            await tester.tap(find.text(pl?'Problem':'Issue'));
            await frame(tester);
            await tester.enterText(find.byType(TextFormField),pl?'Nie mogę znaleźć zapisanego projektu.':'I cannot find a saved project.');
            await frame(tester);
          }
          if ([
            'czat-rozmowa',
            'czat-menu',
            'czat-zgloszenie',
            'czat-blokada',
            'czat-pisanie',
            'czat-pokoj-blad',
            'czat-pokoj-pusty',
            'czat-retencja',
            'czat-zablokowane',
            'czat-klawiatura',
            'czat-wielowiersz',
            'czat-utrata-polaczenia'
          ].contains(item.key)) {
            await tester.tap(find.text(pl ? 'Ogólny' : 'General'));
            await frame(tester, 8);
            if (['czat-menu', 'czat-zgloszenie', 'czat-blokada']
                .contains(item.key)) {
              final actions = find.byKey(const ValueKey('chat-actions-1'));
              await tapVisible(tester, actions);
              if (item.key == 'czat-zgloszenie') {
                await tester
                    .tap(find.text(pl ? 'Zgłoś wiadomość' : 'Report message'));
                await frame(tester);
              }
              if (item.key == 'czat-blokada') {
                await tester
                    .tap(find.text(pl ? 'Zablokuj autora' : 'Block author'));
                await frame(tester);
              }
            }
            if (item.key == 'czat-pisanie') {
              await tester.enterText(
                  find.byType(TextField).last,
                  pl
                      ? 'Mam pytanie o projekt'
                      : 'A question about the project');
              await frame(tester);
            }
          }
          if (item.key == 'czat-utrata-polaczenia') {
            await tester.pump(const Duration(seconds: 10));
            await frame(tester, 10);
            expect(
                find.textContaining(
                    pl ? 'Nie udało się odświeżyć' : 'Could not refresh'),
                findsOneWidget);
            expect(find.text('Czy na liście cięć widać też naddatek?'),
                findsOneWidget);
          }
          if (item.key == 'czat-retencja') {
            expect(
                find.textContaining(
                    pl ? 'usuwane po miesiącu' : 'deleted after one month'),
                findsOneWidget);
            expect(find.text('OLD-EXPIRED'), findsNothing);
          }
          if (item.key == 'czat-zablokowane') {
            expect(
                find.textContaining(
                    pl ? 'Wszystkie wiadomości' : 'All messages in this room'),
                findsOneWidget);
            expect(find.text('Czy na liście cięć widać też naddatek?'),
                findsNothing);
          }
          if (item.key == 'oferta-ladowanie') {
            await tester.pump(const Duration(seconds: 7));
            await frame(tester);
            expect(find.text(pl ? 'Ponów' : 'Retry').hitTestable(),
                findsOneWidget);
          }
          if (item.key == 'profil-kopia') {
            final tile = find.text(pl ? 'Kopia zapasowa' : 'Back up my data');
            if (tile.evaluate().isEmpty) {
              await tester.scrollUntilVisible(tile, 300,
                  scrollable: find.byType(Scrollable).first);
            }
            await Scrollable.ensureVisible(tester.element(tile),
                alignment: .55);
            await frame(tester);
          }
          if (item.key.startsWith('profil-kopia-przed')) {
            final contents = BackupContents(
              manifest: BackupManifest(
                  app: kBackupApp,
                  formatVersion: 2,
                  createdAt: DateTime(2026, 11, 30, 8, 45),
                  databases: const ['cutlist.db'],
                  photoCount: 1,
                  recordFiles: const ['records.json']),
              databaseEntries: const {'cutlist.db': 'db/cutlist.db'},
              photoEntries: const ['heat_photos/record.jpg'],
            );
            unawaited(showBackupRestoreConfirmation(
                tester.element(find.byType(ProfileScreen)),
                fileName: 'FitterWelderPro-2026-11-30.zip',
                contents: contents));
            await frame(tester, 8);
            final dialog = find.byType(AlertDialog);
            if (item.key.endsWith('-koniec')) {
              final scrollable = find
                  .descendant(of: dialog, matching: find.byType(Scrollable))
                  .first;
              final scroll = tester.state<ScrollableState>(scrollable).position;
              scroll.jumpTo(scroll.maxScrollExtent);
              await frame(tester);
            }
            expect(
                find
                    .descendant(
                        of: dialog,
                        matching: find.text(pl ? 'Nadpisz' : 'Overwrite'))
                    .hitTestable(),
                findsOneWidget);
          }
          if (item.key == 'profil-kopia-wiele-kont') {
            unawaited(showRestoreWarning(
                tester.element(find.byType(ProfileScreen)),
                RestoreReport(
                  createdAt: DateTime(2026, 11, 30),
                  databaseCount: 2,
                  rowCount: 31,
                  photoCount: 2,
                  selectedProfileOnly: true,
                )));
            await frame(tester, 8);
            expect(
                find.text(pl
                    ? 'Przywrócono dane tego profilu'
                    : 'This profile was restored'),
                findsOneWidget);
          }
          if (item.key == 'profil-kopia-ostrzezenie') {
            unawaited(showRestoreWarning(
                tester.element(find.byType(ProfileScreen)),
                RestoreReport(
                  createdAt: DateTime(2026, 11, 30),
                  databaseCount: 2,
                  rowCount: 31,
                  photoCount: 2,
                  skippedTables: const [
                    SkippedTable(
                        database: 'cutlist.db', table: 'weld_map', rowCount: 4)
                  ],
                  droppedColumns: const {
                    'cutlist.db/segments': ['future_fitting']
                  },
                )));
            await frame(tester, 8);
            expect(find.textContaining('weld_map'), findsOneWidget);
          }
          if (item.key == 'moderacja-statusy') {
            final status = find.text(pl ? 'W realizacji' : 'In progress');
            await tapVisible(tester, status);
            await frame(tester);
          }
          if (item.key == 'czat-wielowiersz') {
            final field = find.byType(TextField).last;
            await tester.showKeyboard(field);
            tester.view.viewInsets = FakeViewPadding(
                bottom: size.height < 420 ? 160 : size.height * .34);
            final value = List<String>.filled(
                    48, pl ? 'sprawdź wymiar' : 'check dimension')
                .join('\n');
            await tester.enterText(field, value);
            await frame(tester, 6);
            expect(find.text('${value.length} / 400'), findsOneWidget);
            expect(field.hitTestable(), findsOneWidget);
          }
          if (item.key.endsWith('-klawiatura')) {
            final field = item.key == 'czat-klawiatura'
                ? find.byType(TextField).last
                : find
                    .byType(TextField)
                    .at(item.key == 'konto-klawiatura' ? 1 : 2);
            await tester.ensureVisible(field);
            await tester.showKeyboard(field);
            tester.view.viewInsets = FakeViewPadding(
                bottom: size.height < 420
                    ? 145
                    : (size.height * .34).roundToDouble());
            await tester.enterText(
                field,
                item.key == 'czat-klawiatura'
                    ? (pl
                        ? 'Który wymiar sprawdzić?'
                        : 'Which dimension do I check?')
                    : 'example123456');
            await frame(tester, 6);
            expect(field.hitTestable(), findsOneWidget);
          }
          if (item.key == 'czat-lista-offline') {
            expect(
                find.textContaining(
                    pl ? 'standardowe pokoje' : 'standard rooms'),
                findsOneWidget);
          }
          if (item.key == 'czat-lista-zalogowana') {
            expect(find.textContaining(pl ? 'Piszesz jako' : 'Posting as'),
                findsOneWidget);
          }
          if (item.key == 'konto-odmowa') {
            final fields = find.byType(TextFormField);
            await tester.enterText(fields.at(0), 'anna@example.test');
            await tester.enterText(fields.at(1), 'incorrect-password');
            await tapVisible(
                tester,
                find.widgetWithText(
                    FilledButton, pl ? 'Zaloguj się' : 'Sign in'));
            await frame(tester, 8);
            final error = find.text(pl
                ? 'Nieprawidłowy e-mail lub hasło.'
                : 'The email address or password is incorrect.');
            expect(error.hitTestable(), findsOneWidget);
          }
          if (item.key == 'konto-wylogowanie-offline') {
            final logout = find.widgetWithText(
                TextButton, pl ? 'Wyloguj się' : 'Sign out');
            await tapVisible(tester, logout);
            await frame(tester, 8);
            final local = find.widgetWithText(OutlinedButton,
                pl ? 'Wyloguj na tym urządzeniu' : 'Sign out on this device');
            await Scrollable.ensureVisible(tester.element(local),
                alignment: .53);
            await frame(tester, 3);
            expect(local.hitTestable(), findsOneWidget);
          }
          if (item.key == 'konto-zachowana-sesja') {
            expect(
                find.byKey(const Key('account-retry-profile')), findsOneWidget);
          }
          if (item.key == 'konto-blad') {
            final submit = find.widgetWithText(
                FilledButton, pl ? 'Zaloguj się' : 'Sign in');
            if (submit.evaluate().isEmpty) {
              await tester.scrollUntilVisible(submit, 220,
                  scrollable: find.byType(Scrollable).first);
            }
            await tester.ensureVisible(submit);
            await tester.tap(submit);
            await frame(tester);
          }
          if (item.key == 'konto-zmiana-hasla' ||
              item.key.startsWith('konto-usuniecie')) {
            final caption = item.key == 'konto-zmiana-hasla'
                ? (pl ? 'Zmień hasło' : 'Change password')
                : (pl ? 'Usuń konto' : 'Delete account');
            final target = find.widgetWithText(TextButton, caption);
            await tester.ensureVisible(target);
            await frame(tester, 1);
            await tester.tap(target);
            await frame(tester);
          }
          if (item.key == 'pomoc-informacja') {
            await tester.tap(
                find.byTooltip(pl ? 'O bazie wiedzy' : 'About knowledge base'));
            await frame(tester);
          }
          if (item.key.startsWith('stempel-zmiana')) {
            await tester.runAsync(
                () => WelderCertificateDao().upsert(const WelderCertificate(
                      id: 'visual-stamp-certificate',
                      welderStamp: 'JK-014',
                      standard: QualificationStandard.iso9606_1,
                      createdAt: 1,
                      updatedAt: 1,
                    )));
            final stamp = find.byType(TextFormField).first;
            await tester.enterText(stamp, 'JK-015');
            FocusManager.instance.primaryFocus?.unfocus();
            await frame(tester, 4);
            final save = find.text(pl ? 'Zapisz' : 'Save');
            await tester.ensureVisible(save);
            await frame(tester, 4);
            await tester.tap(save);
            for (var i = 0; i < 5; i++) {
              await flushTestDatabase(tester);
              await frame(tester, 2);
            }
            expect(find.text(pl ? 'Zmienić stempel?' : 'Change stamp?'),
                findsOneWidget);
            if (item.key.endsWith('-koniec')) {
              final scrolling = find
                  .descendant(
                      of: find.byType(AlertDialog),
                      matching: find.byType(Scrollable))
                  .first;
              final position =
                  tester.state<ScrollableState>(scrolling).position;
              position.jumpTo(position.maxScrollExtent);
              await frame(tester);
            }
            expect(
                find
                    .byKey(const ValueKey('identity-reassign-certs'))
                    .hitTestable(),
                findsOneWidget);
          }
          if (item.key == 'stempel-bledy') {
            final submit = find.text(pl ? 'Zapisz' : 'Save');
            await tester.ensureVisible(submit);
            await tester.tap(submit);
            await frame(tester);
          }
          if (item.key == 'oferta-publikacja') {
            final publish = find.text(
                pl ? 'Publikowanie jest wyłączone' : 'Publishing is disabled');
            await tester.ensureVisible(publish);
            await frame(tester);
          }
          if (item.key == 'profil-blokady') {
            final row = find.byKey(const ValueKey('blocked-author-a_example'));
            if (row.evaluate().isEmpty) {
              await tester.scrollUntilVisible(row, 200,
                  scrollable: find.byType(Scrollable).first);
            }
            await Scrollable.ensureVisible(tester.element(row),
                alignment: 0.25);
            await frame(tester);
          }
          if (['profil-zgody', 'profil-wycofanie'].contains(item.key)) {
            final consent =
                find.byKey(const ValueKey('consent-withdraw-rules'));
            if (consent.evaluate().isEmpty) {
              await tester.scrollUntilVisible(consent, 350,
                  scrollable: find.byType(Scrollable).first);
            }
            await tester.ensureVisible(consent);
            await frame(tester);
            if (item.key == 'profil-wycofanie') {
              await tester.tap(consent);
              await frame(tester);
            }
          }
          if (item.key == 'zgoda-aktywna' ||
              item.key == 'przedstawienie-aktywne') {
            final box = find.byType(Checkbox);
            if (box.evaluate().isEmpty) {
              await tester.scrollUntilVisible(box, 220,
                  scrollable: find.byType(Scrollable).first);
            }
            await tapVisible(tester, box);
            expect(tester.widget<Checkbox>(box).value, true);
          }
          if (item.key == 'pomoc-odpowiedz') {
            final cat = kHelpCategories.first;
            await tester.tap(find.byKey(ValueKey('help-category-${cat.id}')));
            await frame(tester);
            final first = find.text(cat.entries.first.question(language));
            await tester.ensureVisible(first);
            await tester.tap(first);
            await frame(tester);
          }
          if (item.key == 'oferty-filtr') {
            await tester.enterText(find.byType(TextField).first, 'Płock');
            await frame(tester, 5);
          }
          if (item.key == 'oferta-opuszczenie') {
            await tester.enterText(
                find.byType(TextField).first, 'Monter rurociągów');
            await frame(tester);
            // Drives the actual platform back action, including PopScope.
            // ignore: invalid_use_of_protected_member
            await tester.binding.handlePopRoute();
            await frame(tester);
          }
          if (item.key == 'oferta-szczegoly') {
            await tester.tap(find.text(offer.title));
            await frame(tester, 8);
          }
          if (item.key == 'pomoc-wynik' || item.key == 'pomoc-brak') {
            await tester.enterText(find.byType(TextField).first,
                item.key == 'pomoc-wynik' ? 'WPS' : 'qzxxy');
            await frame(tester);
          }
          if (item.key.startsWith('konto-usuniecie') ||
              item.key.startsWith('profil-usuniecie')) {
            final dialog = find.byType(AlertDialog);
            for (var i = 0; i < 10 && dialog.evaluate().isEmpty; i++) {
              await frame(tester);
            }
            expect(dialog, findsOneWidget);
            await frame(tester, 8);
            if (item.key.endsWith('-koniec')) {
              final scroll = find
                  .descendant(of: dialog, matching: find.byType(Scrollable))
                  .first;
              final position = tester.state<ScrollableState>(scroll).position;
              if (size.width <= 320 && scale >= 2) {
                expect(position.maxScrollExtent, greaterThan(0));
              }
              position.jumpTo(position.maxScrollExtent);
              await frame(tester);
              expect(position.extentAfter, lessThan(1));
              final confirm = find.descendant(
                  of: dialog, matching: find.text(pl ? 'Usuń' : 'Delete'));
              expect(confirm.hitTestable(), findsOneWidget);
            }
          }
          if (mode == 'telefon' && !materialReference && scale == 1) {
            final semantics = tester.ensureSemantics();
            try {
              await tester.pump();
              await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
              await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            } finally {
              semantics.dispose();
            }
          }
          if (output != null) {
            final rb = tester
                .renderObject<RenderRepaintBoundary>(find.byKey(boundary));
            await tester.runAsync(() async {
              final image = await rb.toImage(pixelRatio: 1);
              final bytes =
                  await image.toByteData(format: ui.ImageByteFormat.png);
              final file = File('$output/$label/${item.key}.png');
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
          await tester.pumpWidget(const SizedBox());
          await frame(tester, 6);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
