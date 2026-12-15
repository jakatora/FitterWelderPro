import 'package:cut_list_app/screens/account_screen.dart';
// Ekran główny: start bez bramki, wyszukiwarka, ostatnio używane, przypięte,
// powitanie imieniem, przełącznik języka i bramka dopiero przed czatem.

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/app.dart';
import 'package:cut_list_app/services/calculation_history.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:cut_list_app/widgets/recent_calculations.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/chat_screen.dart';
import 'package:cut_list_app/screens/dn_mm_screen.dart';
import 'package:cut_list_app/screens/consent_screen.dart';
import 'package:cut_list_app/screens/elbow_takeout_screen.dart';
import 'package:cut_list_app/screens/fitter_menu_screen.dart';
import 'package:cut_list_app/screens/help_screen.dart';
import 'package:cut_list_app/screens/home_screen.dart';
import 'package:cut_list_app/screens/fitter_screen.dart';
import 'package:cut_list_app/screens/onboarding_name_screen.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/services/tool_usage.dart';
import 'package:cut_list_app/services/user_profile.dart';

import '../support/test_database.dart';
import '../support/workshop_fonts.dart';
import '../test_prefs.dart';

void main() {
  useTestDatabase();

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await flushTestDatabase(tester);
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> boot(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const CutListApp());
    await settle(tester);
    final tools = find.widgetWithText(NavigationDestination, 'Narzędzia');
    await tester.tap(tools.evaluate().isNotEmpty
        ? tools
        : find.widgetWithText(NavigationDestination, 'Tools'));
    await settle(tester);
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  /// Systemowe „wstecz" — jak przycisk Androida albo gest iOS.
  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  testWidgets('historia narzędzi po ponownym starcie otwiera tę samą zakładkę i jednostkę', (tester) async {
    seedFreshInstall();
    await boot(tester);
    final session = LocalRecordSession.capture();
    final item = CalculationRecord.create('welder_calculators',
        {'tab': 'pressure', 'from': 'MPa', 'value': '0,25'})!;
    await CalculationHistory.remember(session, item);
    await settle(tester);
    final prefs = await SharedPreferences.getInstance();
    const key = 'calculation_history_v1.guest';
    final stored = prefs.getStringList(key)!;
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    seedFreshInstall(extra: {key: stored});
    await boot(tester);
    final pressure = find.descendant(of: find.byType(RecentCalculations),
        matching: find.text('Ciśnienie'));
    await tester.ensureVisible(pressure);
    await tester.tap(pressure);
    await settle(tester);
    expect(find.text('2,5000'), findsOneWidget);
    expect(find.text('0,25'), findsOneWidget);
    await back(tester);
    expect(pressure, findsOneWidget);
  });

  group('start bez bramki', () {
    testWidgets('ostatni zapisany projekt otwiera właściwą listę cięć', (tester) async {
      seedFreshInstall();
      await tester.runAsync(() => insertTestProject('recent-fitter-project'));
      await boot(tester);
      final project = find.text('Test recent-fitter-project');
      await tester.ensureVisible(project);
      await tester.tap(project);
      await settle(tester);
      expect(tester.widget<FitterScreen>(find.byType(FitterScreen)).projectId, 'recent-fitter-project');
    });

    testWidgets('kafel montera jest przyciskiem dla czytnika ekranu', (tester) async {
      final semantics = tester.ensureSemantics();
      seedFreshInstall();
      await boot(tester);
      final tile = tester.getSemantics(find.text('Monter')).getSemanticsData();
      expect(tile.label, contains('Monter'));
      expect(tile.flagsCollection.isButton, isTrue);
      expect(tile.hasAction(SemanticsAction.tap), isTrue);
      semantics.dispose();
    });
    testWidgets('kafle działów prowadzą do narzędzi', (tester) async {
      seedFreshInstall();
      await boot(tester);
      expect(find.text('Monter'), findsOneWidget);
      expect(find.text('Spawacz'), findsOneWidget);
      await tester.tap(find.text('Monter'));
      await settle(tester);
      expect(find.byType(FitterMenuScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('kafelki działów mieszczą się na wąskim ekranie',
        (tester) async {
      seedFreshInstall();
      await boot(tester);
      tester.view.physicalSize = const Size(320, 800);
      await settle(tester);
      expect(find.text('Monter'), findsOneWidget);
      expect(find.text('Spawacz'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('świeża instalacja: ekran główny od razu, powitanie ogólne',
        (tester) async {
      seedFreshInstall();
      await boot(tester);

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(OnboardingNameScreen), findsNothing);
      expect(find.text('Witaj'), findsOneWidget);
      expect(find.textContaining('Spawaczu'), findsNothing);
    });

    testWidgets('powitanie imieniem z profilu', (tester) async {
      seedOnboardedUser(firstName: 'Zbyszek', lastName: 'Hałas');
      await boot(tester);
      expect(find.text('Cześć, Zbyszek'), findsOneWidget);
      expect(find.textContaining('Spawaczu'), findsNothing);
    });

    testWidgets('dawny baner zniknął: bez znaczka „Aktywny" i kafla POMOC',
        (tester) async {
      seedOnboardedUser();
      await boot(tester);
      expect(find.text('Aktywny'), findsNothing);
      expect(find.text('POMOC'), findsNothing);
      // Jedna pomoc: „?" w pasku otwiera bazę wiedzy.
      await tester.tap(find.byTooltip('Pomoc'));
      await settle(tester);
      expect(find.byType(HelpScreen), findsOneWidget);
    });

    testWidgets(
        'podniesione kLegalVersion blokuje tylko czat — narzędzia działają',
        (tester) async {
      seedOutdatedConsent();
      await boot(tester);

      await tester.tap(find.text('Monter')); // MONTER
      await settle(tester);
      expect(find.byType(FitterMenuScreen), findsOneWidget);
      await back(tester);

      await tester.tap(find.text('Tablica i czat')); // CZAT
      await settle(tester);
      expect(find.byType(ConsentScreen), findsOneWidget);
      expect(find.textContaining('Zmieniliśmy zasady'), findsOneWidget);
      expect(find.byType(CommunityBoardScreen), findsNothing);
    });

    testWidgets('cofnięcie się z logowania nie otwiera czatu',
        (tester) async {
      seedFreshInstall();
      await boot(tester);

      await tester.tap(find.text('Tablica i czat')); // CZAT
      await settle(tester);
      expect(find.byType(AccountScreen), findsOneWidget);

      await back(tester);

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(CommunityBoardScreen), findsNothing);
      expect(UserProfileService.instance.current, isNull);
      expect(LegalConsent.instance.isAccepted, isFalse);
    });

    testWidgets('ze społeczności można przejść do rejestracji bez podawania nazwiska',
        (tester) async {
      seedFreshInstall();
      await boot(tester);
      await tester.tap(find.text('Tablica i czat'));
      await settle(tester);
      await tester.ensureVisible(find.text('Utwórz konto'));
      await tester.tap(find.text('Utwórz konto'));
      await settle(tester);
      expect(find.byType(TextFormField), findsNWidgets(3));
      expect(find.text('Załóż konto'), findsOneWidget);
      expect(UserProfileService.instance.current, isNull);
      expect(LegalConsent.instance.isAccepted, isFalse);
    });
  });

  group('szybki dostęp', () {
    testWidgets('wynik nad klawiaturą i Enter otwierają odsadzkę', (tester) async {
      seedFreshInstall();
      await loadWorkshopFonts();
      await boot(tester);
      tester.view.physicalSize = const Size(360, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await settle(tester);
      final search = key('home-tool-search');
      await tester.showKeyboard(search);
      tester.view.viewInsets = const FakeViewPadding(bottom: 290);
      await tester.enterText(search, 'odsad');
      await settle(tester);
      final first = key('tool-row-rolling_offset');
      expect(first.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(first).dy, lessThanOrEqualTo(350));
      expect(find.text('Odsadzka przestrzenna'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      tester.view.resetViewInsets();
      await settle(tester);
      expect(find.text('Dwie równoległe rury i dwa kolana o tym samym kącie.'), findsOneWidget);
      await back(tester);
      await tester.tap(find.byTooltip('Wyczyść'));
      await settle(tester);
      expect(find.text('Witaj'), findsOneWidget);
      expect(key('recent-rolling_offset'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final submit in [false, true]) {
      testWidgets('sized DN query opens the requested row: submit=$submit', (tester) async {
        seedOnboardedUser();
        await boot(tester);
        final dn = submit ? 100 : 50;
        await tester.enterText(key('home-tool-search'), submit ? 'DN 100' : 'DN50');
        await settle(tester);
        expect(key('tool-row-dn_mm'), findsOneWidget);
        if (submit) {
          await tester.testTextInput.receiveAction(TextInputAction.search);
        } else {
          await tester.tap(key('tool-row-dn_mm'));
        }
        await settle(tester);
        expect(tester.widget<DnMmScreen>(find.byType(DnMmScreen)).initialDn, dn);
        expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == '$dn'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('DN and OD search omit incidental words and open pipe sizing', (tester) async {
      seedOnboardedUser();
      await boot(tester);
      await tester.enterText(key('home-tool-search'), 'OD');
      await settle(tester);
      expect(key('tool-row-dn_mm'), findsOneWidget);
      expect(key('tool-row-pipe_supports'), findsNothing);
      await tester.enterText(key('home-tool-search'), 'DN');
      await settle(tester);
      expect(key('tool-row-hardness'), findsNothing);
      await tester.tap(key('tool-row-dn_mm'));
      await settle(tester);
      expect(find.byType(DnMmScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'szukaj „kolan": wynik otwiera narzędzie, które wraca w ostatnio '
        'używanych', (tester) async {
      seedOnboardedUser();
      await boot(tester);
      expect(find.text('Ostatnio używane'), findsNothing);

      await tester.enterText(key('home-tool-search'), 'kolan');
      await settle(tester);
      expect(key('tool-row-elbow_takeouts'), findsOneWidget);
      // Wyniki zastępują resztę ekranu (kafle działów znikają).
      expect(find.text('Cięcie, kolana, trasy'), findsNothing);

      await tester.tap(key('tool-row-elbow_takeouts'));
      await settle(tester);
      expect(find.byType(ElbowTakeoutScreen), findsOneWidget);

      await back(tester);
      await tester.tap(find.byTooltip('Wyczyść'));
      await settle(tester);

      expect(find.text('Ostatnio używane'), findsOneWidget);
      expect(key('recent-elbow_takeouts'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(ToolUsageStore.recentKey), ['elbow_takeouts']);
    });

    testWidgets('brak wyniku mówi, co zrobić, i prowadzi do pomocy',
        (tester) async {
      seedOnboardedUser();
      await boot(tester);
      await tester.enterText(key('home-tool-search'), 'xyzqq');
      await settle(tester);
      expect(find.textContaining('Brak narzędzia'), findsOneWidget);
      await tester.tap(find.text('Szukaj w pomocy'));
      await settle(tester);
      expect(find.byType(HelpScreen), findsOneWidget);
    });

    testWidgets('pojedyncze ostatnie narzędzie ma dostępny obszar własnego kafla',
        (tester) async {
      final semantics = tester.ensureSemantics();
      seedOnboardedUser(extra: {
        ToolUsageStore.recentKey: ['pid_model'],
      });
      await boot(tester);
      final tile = key('recent-pid_model');
      final label = find.descendant(of: tile, matching: find.text('Czytnik P&ID'));
      final node = tester.getSemantics(label);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      expect(node.rect.width, closeTo(tester.getSize(tile).width, 1));
      semantics.dispose();
    });

    testWidgets('ostatnio używane: najwyżej 4, najnowsze pierwsze',
        (tester) async {
      seedOnboardedUser(extra: {
        ToolUsageStore.recentKey: [
          'dn_mm',
          'pipe_slope',
          'heat_input',
          'unit_converter',
          'bolt_torque',
          'nie-ma-takiego',
        ],
      });
      await boot(tester);
      expect(key('recent-dn_mm'), findsOneWidget);
      expect(key('recent-unit_converter'), findsOneWidget);
      expect(key('recent-bolt_torque'), findsNothing); // piąty
      expect(
        tester.getTopLeft(key('recent-dn_mm')).dy,
        lessThanOrEqualTo(tester.getTopLeft(key('recent-heat_input')).dy),
      );
    });

    testWidgets('długie przytrzymanie przypina i odpina', (tester) async {
      seedOnboardedUser(extra: {
        ToolUsageStore.recentKey: ['dn_mm', 'pipe_slope'],
      });
      await boot(tester);
      expect(find.text('Przypięte'), findsNothing);

      await tester.longPress(key('recent-dn_mm'));
      await settle(tester);
      expect(find.text('Przypięte'), findsOneWidget);
      expect(key('pinned-dn_mm'), findsOneWidget);
      // Przypięte nie dublują się w ostatnio używanych.
      expect(key('recent-dn_mm'), findsNothing);
      expect(find.textContaining('Przypięto'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(ToolUsageStore.favoritesKey), ['dn_mm']);

      await tester.longPress(key('pinned-dn_mm'));
      await settle(tester);
      expect(find.text('Przypięte'), findsNothing);
      expect(prefs.getStringList(ToolUsageStore.favoritesKey), isEmpty);
    });

    testWidgets('Spawacz wyszukuje narzędzia w swoim dziale i wraca do listy', (tester) async {
      seedFreshInstall();
      await boot(tester);
      await tester.tap(find.text('Spawacz'));
      await settle(tester);
      final search = find.widgetWithText(TextField, 'Szukaj w tym dziale');
      await tester.enterText(search, 'rolling offset');
      await settle(tester);
      expect(key('tool-row-rolling_offset'), findsNothing);
      expect(find.text('Brak pasujących narzędzi w tym dziale.'), findsOneWidget);
      await tester.enterText(search, 'dziennik spoin');
      await settle(tester);
      expect(key('tool-row-weld_journal'), findsOneWidget);
      await tester.tap(find.byTooltip('Wyczyść'));
      await settle(tester);
      expect(key('tool-group-weldParams'), findsOneWidget);
    });

    testWidgets('przypięte w menu montera pojawia się na ekranie głównym',
        (tester) async {
      seedOnboardedUser();
      await boot(tester);

      await tester.tap(find.text('Monter'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Szukaj w tym dziale'), 'rolling offset');
      await settle(tester);
      await tester.tap(key('pin-rolling_offset'));
      await settle(tester);
      expect(find.byIcon(Icons.push_pin), findsOneWidget);

      await back(tester);
      expect(key('pinned-rolling_offset'), findsOneWidget);
    });
  });

  group('język', () {
    testWidgets('zmiana języka z profilu zachowuje wpisane dane', (tester) async {
      seedFreshInstall();
      await boot(tester);
      await tester.tap(find.widgetWithText(NavigationDestination, 'Profil'));
      await settle(tester);
      final panel = key('local-name-panel');
      await tester.ensureVisible(panel);
      await tester.tap(panel);
      await settle(tester);
      final firstName = find.descendant(
          of: panel, matching: find.byType(TextField)).first;
      await tester.enterText(firstName, 'Marek');
      await tester.tap(key('profile-language'));
      await settle(tester);
      await tester.tap(find.text('English').last);
      await settle(tester);
      expect(find.text('Your profile'), findsOneWidget);
      expect(find.widgetWithText(NavigationDestination, 'Tools'), findsOneWidget);
      expect(tester.widget<TextField>(firstName).controller!.text, 'Marek');
      expect((await SharedPreferences.getInstance()).getString(AppLanguageController.prefsKey), 'en');
    });

    testWidgets('przełącznik ma min. 48 dp i zapamiętuje wybór po restarcie',
        (tester) async {
      seedOnboardedUser();
      await boot(tester);

      final size = tester.getSize(key('home-language'));
      expect(size.height, greaterThanOrEqualTo(48));
      expect(size.width, greaterThanOrEqualTo(48));

      await tester.tap(key('home-language'));
      await settle(tester);
      await tester.tap(find.text('English').last);
      await settle(tester);

      expect(find.text('Fitter'), findsOneWidget);
      expect(find.text('Welder'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppLanguageController.prefsKey), 'en');

      // Restart aplikacji na polskim telefonie: zapisany wybór wygrywa.
      await tester.pumpWidget(const SizedBox());
      AppLanguageController.current = AppLanguage.pl;
      await tester.runAsync(() => AppLanguageController.restore(
          deviceLocale: const Locale('pl', 'PL')));
      expect(AppLanguageController.current, AppLanguage.en);
      await tester.pumpWidget(const CutListApp());
      await settle(tester);
      await tester.tap(find.widgetWithText(NavigationDestination, 'Tools'));
      await settle(tester);
      expect(find.text('Hi, Marek'), findsOneWidget);
    });
  });
}
