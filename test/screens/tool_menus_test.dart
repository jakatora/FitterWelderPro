// Menu montera i spawacza: zwarta, pogrupowana lista z rejestru narzędzi.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/fitter_menu_screen.dart';
import 'package:cut_list_app/screens/welder_menu_screen.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:cut_list_app/widgets/tool_registry.dart';
import 'package:cut_list_app/widgets/tool_tiles.dart';

import '../test_prefs.dart';

Future<void> _pump(WidgetTester tester, Widget screen,
    {Size size = const Size(420, 4000),
    AppLanguage lang = AppLanguage.pl}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final controller = AppLanguageController(lang);
  addTearDown(controller.dispose);
  await tester.pumpWidget(AppLanguageScope(
    controller: controller,
    child: MaterialApp(theme: buildAppTheme(), home: screen),
  ));
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _openGroup(WidgetTester tester, ToolGroup group) async {
  final link = find.byKey(ValueKey('tool-group-${group.name}'));
  await tester.ensureVisible(link);
  await tester.tap(link);
  await tester.pumpAndSettle();
}

Future<void> _backToGroups(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pumpAndSettle();
}

void main() {
  setUp(seedFreshInstall);

  for (final (name, screen, section) in [
    ('monter', const FitterMenuScreen(), ToolSection.fitter),
    ('spawacz', const WelderMenuScreen(), ToolSection.welder),
  ]) {
    testWidgets('$name: każde narzędzie z sekcji jest w menu, wiersz ≥ 56 dp',
        (tester) async {
      await _pump(tester, screen);
      expect(find.byType(ToolRow), findsNothing);
      for (final group in groupsOf(section)) {
        await _openGroup(tester, group);
        final tools = toolsInGroup(group);
        expect(find.byType(ToolRow), findsNWidgets(tools.length));
        for (final tool in tools) {
          final row = find.byKey(ValueKey('tool-row-${tool.id}'));
          expect(row, findsOneWidget, reason: tool.id);
          expect(tester.getSize(row).height, greaterThanOrEqualTo(56),
              reason: tool.id);
        }
        await _backToGroups(tester);
      }
    });

    testWidgets('$name: nagłówki grup w kolejności z rejestru', (tester) async {
      await _pump(tester, screen);
      double? lastY;
      for (final g in groupsOf(section)) {
        final header = find.text(g.titlePl);
        expect(header, findsOneWidget, reason: g.name);
        final y = tester.getTopLeft(header).dy;
        if (lastY != null) expect(y, greaterThan(lastY));
        lastY = y;
      }
    });
  }

  testWidgets('monter: „Wymiary kolan" w drugiej grupie, nie na 15. miejscu',
      (tester) async {
    await _pump(tester, const FitterMenuScreen());
    expect(groupsOf(ToolSection.fitter).elementAt(1), ToolGroup.elbowsFittings);
    await _openGroup(tester, ToolGroup.elbowsFittings);
    final rows = find.byType(ToolRow);
    final ys = [
      for (var i = 0; i < rows.evaluate().length; i++)
        tester.getTopLeft(rows.at(i)).dy,
    ]..sort();
    final takeout =
        tester.getTopLeft(find.byKey(const ValueKey('tool-row-elbow_takeouts')));
    expect(ys.indexOf(takeout.dy), lessThan(8));
  });

  testWidgets('monter: nazwy odróżniają spadki i siodła', (tester) async {
    await _pump(tester, const FitterMenuScreen());
    const distinctNames = {
      ToolGroup.routeSlope: ['Spadek rury', 'Cięcie pod spadek', 'Dylatacja'],
      ToolGroup.branches: [
        'Siodło 90° — tabela',
        'Szablony 1:1 (Owijki)',
        'Szablon siodła do druku'
      ],
      ToolGroup.tables: ['Ciężar rury'],
      ToolGroup.cutProjects: ['Fazowanie'],
    };
    for (final entry in distinctNames.entries) {
      await _openGroup(tester, entry.key);
      for (final title in entry.value) {
        expect(find.text(title), findsOneWidget);
      }
      for (final oldName in ['Saddle Cut', 'Saddle / Coping', 'Spadek']) {
        expect(find.text(oldName), findsNothing);
      }
      await _backToGroups(tester);
    }
  });

  testWidgets('spawacz: heat input ma jedno wejście', (tester) async {
    await _pump(tester, const WelderMenuScreen());
    expect(find.textContaining('Heat input'), findsOneWidget);
    expect(find.textContaining('Heat Input'), findsNothing);
  });

  testWidgets('tytuły: MONTER w PL, FITTER w EN', (tester) async {
    await _pump(tester, const FitterMenuScreen());
    expect(find.text('Monter'), findsOneWidget);
    await _pump(tester, const FitterMenuScreen(), lang: AppLanguage.en);
    expect(find.text('Fitter'), findsOneWidget);
    await _pump(tester, const WelderMenuScreen(), lang: AppLanguage.en);
    expect(find.text('Welder'), findsOneWidget);
  });

  testWidgets('długie przytrzymanie w menu przypina (pinezka przy wierszu)',
      (tester) async {
    await _pump(tester, const FitterMenuScreen());
    await _openGroup(tester, ToolGroup.tables);
    expect(find.byIcon(Icons.push_pin), findsNothing);
    await tester.longPress(find.byKey(const ValueKey('tool-row-dn_mm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('tool-row-dn_mm')),
        matching: find.byIcon(Icons.push_pin),
      ),
      findsOneWidget,
    );
    // Domknij SnackBar.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('po obrocie telefonu wracam do użytego narzędzia w grupie',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const portrait = Size(390, 740);
    await _pump(tester, const ToolGroupScreen(group: ToolGroup.weldCalculators),
        size: portrait);
    final row = find.byKey(const ValueKey('tool-row-cooling_time'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(780, 360);
    await tester.pumpAndSettle();
    tester.view.physicalSize = portrait;
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(row.hitTestable(), findsOneWidget);
  });

  testWidgets('tablet: wiersze w dwóch kolumnach', (tester) async {
    await _pump(tester, const FitterMenuScreen(), size: const Size(1200, 3000));
    await _openGroup(tester, ToolGroup.cutProjects);
    final a = tester.getTopLeft(find.byKey(const ValueKey('tool-row-cut_list')));
    final b =
        tester.getTopLeft(find.byKey(const ValueKey('tool-row-pid_model')));
    expect(a.dy, b.dy);
    expect(b.dx, greaterThan(a.dx));
  });
}
