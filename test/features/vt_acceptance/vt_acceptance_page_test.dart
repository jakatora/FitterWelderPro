// Ściąga odbioru VT: limity na karcie, werdykt pomiaru i zapis do W-001.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/domain/weld_journal/weld_ndt.dart';
import 'package:cut_list_app/features/vt_acceptance/vt_acceptance_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';

import '../../support/test_database.dart';
import '../../support/weld_fixtures.dart';

const _clearIds = [
  'cracks',
  'undercut',
  'lackOfPenetration',
  'excess',
  'porosity',
  'misalignment',
];

Widget _app(Widget child, {double textScale = 1}) => AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        theme: buildAppTheme(),
        builder: (context, appChild) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: appChild!,
        ),
        home: child,
      ),
    );

void _phone(WidgetTester tester, {Size size = const Size(1080, 2400)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _reveal(WidgetTester tester, Finder f) async {
  if (f.evaluate().isEmpty) {
    final list = find.byType(ListView);
    await tester.drag(list.first, const Offset(0, 4000));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      f,
      300,
      scrollable: find
          .descendant(of: list.first, matching: find.byType(Scrollable))
          .first,
    );
  }
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await _reveal(tester, f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  final f = find.byKey(ValueKey(key));
  await _reveal(tester, f);
  await tester.enterText(f, text);
  await tester.pump();
}

Future<void> _markClear(WidgetTester tester) async {
  for (final id in _clearIds) {
    await _tap(tester, find.byKey(ValueKey('vt-clear-$id')));
  }
}

Future<void> _flushSheet(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

void main() {
  useTestDatabase();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final db = await AppDatabase.get();
    for (final t in [
      'weld_journal',
      'weld_journal_history',
      'weld_repairs',
    ]) {
      await db.delete(t);
    }
  });

  testWidgets('pomiar podtopienia zmienia werdykt i limity na karcie',
      (tester) async {
    _phone(tester);
    await tester.pumpWidget(_app(const VtAcceptancePage()));
    await tester.pumpAndSettle();

    expect(find.text('Ściąga odbioru VT'), findsOneWidget);
    expect(find.byKey(const ValueKey('vt-disclaimer')), findsOneWidget);
    expect(find.byKey(const ValueKey('vt-indicative-angular')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('vt-indicative-unevenFace')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('vt-headline'))).data,
        'Podaj grubość t');
    expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('vt-save')))
            .onPressed,
        isNull);

    await _enter(tester, 'vt-t', '10');
    await _reveal(tester, find.byKey(const ValueKey('vt-limit-undercut-B')));
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('vt-limit-undercut-B')))
            .data,
        'B ≤ 0,5 mm');
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('vt-limit-undercut-C')))
            .data,
        'C ≤ 0,5 mm');
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('vt-limit-undercut-D')))
            .data,
        'D ≤ 1 mm');

    await _markClear(tester);
    expect(tester.widget<Text>(find.byKey(const ValueKey('vt-headline'))).data,
        'Zgodna z poziomem C · osiągnięty B');

    await _tap(tester, find.byKey(const ValueKey('vt-found-undercut')));
    await _enter(tester, 'vt-measure-undercut', '0,4');
    expect(tester.widget<Text>(find.byKey(const ValueKey('vt-headline'))).data,
        contains('Zgodna'));

    await _enter(tester, 'vt-measure-undercut', '0,8');
    expect(tester.widget<Text>(find.byKey(const ValueKey('vt-headline'))).data,
        'Niezgodna z poziomem C · osiąga tylko D');

    await _tap(tester, find.byKey(const ValueKey('vt-observed-angular')));
    expect(find.byKey(const ValueKey('vt-subline')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('vt-subline'))).data,
        contains('Krzywizna'));
    expect(tester.widget<Text>(find.byKey(const ValueKey('vt-headline'))).data,
        contains('Niezgodna'));

    await _enter(tester, 'vt-t', '0,4');
    expect(tester.widget<Text>(find.byKey(const ValueKey('vt-headline'))).data,
        contains('poza zakresem'));
    expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('vt-save')))
            .onPressed,
        isNull);
  });

  testWidgets('pachwina chowa brak przetopu i pokazuje grubość a',
      (tester) async {
    _phone(tester);
    await tester.pumpWidget(_app(const VtAcceptancePage()));
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const ValueKey('vt-kind-fillet')));
    expect(
        find.byKey(const ValueKey('vt-row-lackOfPenetration')), findsNothing);
    expect(find.byKey(const ValueKey('vt-row-misalignment')), findsNothing);
    expect(find.byKey(const ValueKey('vt-fillet-note')), findsOneWidget);
    expect(find.byKey(const ValueKey('vt-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('vt-align')), findsNothing);
  });

  testWidgets('zapis do W-001 i odmowa duplikatu', (tester) async {
    await tester.runAsync(() async {
      await WeldJournalDao().insert(weld('w1', weldNo: 'W-001'));
    });
    _phone(tester);
    await tester.pumpWidget(_app(VtAcceptancePage(
      clock: () => DateTime(2026, 12, 21),
    )));
    await tester.pumpAndSettle();
    await _enter(tester, 'vt-t', '10');
    await _markClear(tester);
    expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('vt-save')))
            .onPressed,
        isNotNull);

    await tester.tap(find.byKey(const ValueKey('vt-save')));
    await _flushSheet(tester);
    expect(find.byKey(const ValueKey('vt-weld-pick')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vt-weld-pick')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('W-001').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('vt-confirm')));
    await _flushSheet(tester);

    final stored = await tester.runAsync(() => WeldJournalDao().getById('w1'));
    expect(stored, isNotNull);
    expect(stored!.ndtOf(NdtMethod.vt).result, NdtResult.ok);
    expect(stored.ndtOf(NdtMethod.vt).reportNo, '5817-B');
    expect(stored.ndtOf(NdtMethod.vt).date, '2026-12-21');
    expect(stored.notes, contains('[VT5817]'));
    expect(stored.notes, contains('Zgodna z poziomem C'));
    expect('[VT5817]'.allMatches(stored.notes), hasLength(1));

    await tester.tap(find.byKey(const ValueKey('vt-save')));
    await _flushSheet(tester);
    await tester.tap(find.byKey(const ValueKey('vt-weld-pick')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('W-001').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vt-duplicate')), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('vt-confirm')))
            .onPressed,
        isNull);

    await tester.tap(find.byKey(const ValueKey('vt-mode-new')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('vt-project')), 'Blok 4');
    await tester.pump();
    expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('vt-weld-no')))
            .controller!
            .text,
        'W-002');
    await tester.enterText(find.byKey(const ValueKey('vt-weld-no')), 'W-001');
    await tester.pump();
    expect(find.byKey(const ValueKey('vt-duplicate')), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('vt-confirm')))
            .onPressed,
        isNull);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('wąska karta przy skali 1,3 nie wylewa treści', (tester) async {
    _phone(tester, size: const Size(400, 2400));
    await tester.pumpWidget(_app(const VtAcceptancePage(), textScale: 1.3));
    await tester.pumpAndSettle();
    await _enter(tester, 'vt-t', '10');
    await _tap(tester, find.byKey(const ValueKey('vt-clear-cracks')));
    expect(tester.takeException(), isNull);
  });
}
