// Wyceny spawalnicze: zapis w bazie (v26), PDF, tekst do wysłania,
// „moje stawki" i przepływ na ekranie: nowa wycena → spoina → zapis.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/weld_quote_dao.dart';
import 'package:cut_list_app/domain/quotes/quote_calculator.dart';
import 'package:cut_list_app/domain/quotes/quote_process.dart';
import 'package:cut_list_app/domain/quotes/quote_labels.dart';
import 'package:cut_list_app/domain/quotes/weld_geometry.dart';
import 'package:cut_list_app/domain/quotes/weld_quote.dart';
import 'package:cut_list_app/features/quotes/quote_edit_page.dart';
import 'package:cut_list_app/features/quotes/quote_summary_tab.dart';
import 'package:cut_list_app/features/quotes/quote_joint_page.dart';
import 'package:cut_list_app/features/quotes/quote_widgets.dart';
import 'package:cut_list_app/features/quotes/quote_list_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/quote_export.dart';
import 'package:cut_list_app/services/quote_settings.dart';

import '../../support/test_database.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await flushTestDatabase(tester);
    await tester.pump(const Duration(milliseconds: 50));
  }
}

WeldQuote _sample({String id = 'q1', String number = 'WYC/2026/001'}) =>
    WeldQuote(
      id: id,
      number: number,
      title: 'Kolektor DN100',
      client: 'Zakład Chemiczny SA',
      material: QuoteMaterial.stainless,
      purge: true,
      site: QuoteSite.field,
      rates: QuoteRates.defaultsFor(QuoteMaterial.stainless).copyWith(
        ndt: {NdtMethod.rt: const NdtRate(percent: 10, pricePerJoint: 150)},
      ),
      joints: const [
        QuoteJoint(
          id: 'j1',
          kind: JointKind.pipeButt,
          sizeLabel: 'DN100 Sch 10S',
          odMm: 114.3,
          wallMm: 3.05,
          count: 20,
          position: WeldPosition.pf,
        ),
        QuoteJoint(
          id: 'j2',
          kind: JointKind.pipeFillet,
          sizeLabel: 'DN25',
          odMm: 33.4,
          throatMm: 3,
          count: 8,
          scheme: WeldScheme.single(QuoteProcess.tig),
        ),
      ],
      extras: const [
        QuoteExtra(
            id: 'e1',
            description: 'Dojazd',
            quantity: 200,
            unit: 'km',
            unitPrice: 1.2),
      ],
      createdAt: DateTime(2026, 10, 1).millisecondsSinceEpoch,
      updatedAt: DateTime(2026, 10, 1).millisecondsSinceEpoch,
    );

const _smallJob = WeldQuote(
  id: 'qa-short',
  number: 'WYC/2026/017',
  title: 'TIG 141',
  crew: 2,
  joints: [
    QuoteJoint(
      id: 'fillet',
      kind: JointKind.plateFillet,
      lengthM: 0.2,
      count: 2,
      throatMm: 3,
      prepMinutes: 12,
      scheme: WeldScheme.single(QuoteProcess.tig),
    ),
  ],
  createdAt: 1797318000000,
  updatedAt: 1797318000000,
);

class _FailedSave extends WeldQuoteDao {
  @override
  Future<WeldQuote> save(WeldQuote q) async => throw StateError('test');
}

void main() {
  useTestDatabase();

  testWidgets('edycja zachowuje 125 mm w polu długości w metrach',
      (tester) async {
    tester.view.physicalSize = const Size(780, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final en in [false, true]) {
      final item = _smallJob.joints.single.copyWith(lengthM: 0.125);
      await tester.pumpWidget(AppLanguageScope(
          controller:
              AppLanguageController(en ? AppLanguage.en : AppLanguage.pl),
          child: MaterialApp(
              key: ValueKey(en),
              home: QuoteJointPage(quote: _smallJob, joint: item))));
      await tester.pumpAndSettle();
      final field = find.widgetWithText(
          TextField, en ? 'Length of one weld' : 'Długość jednej spoiny');
      expect(tester.widget<TextField>(field).controller!.text,
          en ? '0.125' : '0,125');
    }
  });

  test('czas i długość w ofercie nie znikają przy małych wartościach', () {
    expect(formatQuoteLeadTime(0, en: false), '—');
    expect(formatQuoteLeadTime(0.0001, en: true), '< 1 min');
    expect(formatQuoteLeadTime(0.25, en: false), '2 h');
    expect(formatQuoteLeadTime(0.375, en: true), '3 h');
    expect(formatQuoteLeadTime(1, en: false), '1 dzień roboczy');
    expect(formatQuoteLeadTime(1.5, en: true), '1.5 working days');
    expect(formatQuoteLeadTime(2, en: false), '2 dni robocze');
    final joint = _smallJob.joints.single.copyWith(lengthM: 0.125);
    expect(jointSizeLabel(joint, en: false), 'a = 3 mm, 0,125 m');
    expect(jointSizeLabel(joint, en: true), 'a = 3 mm, 0.125 m');
  });

  testWidgets('notatka sama wystarczy do zapisania szkicu oferty',
      (tester) async {
    tester.view.physicalSize = const Size(780, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await (await AppDatabase.get()).delete('weld_quotes');
    });
    final draft = _smallJob.copyWith(title: '', joints: const []);
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: QuoteEditPage(
          quote: draft,
          settings: const QuoteSettings(),
          initialTab: 0,
          isNew: true,
        ))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('quote-notes')),
        'Materiał po stronie klienta');
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    final rows = (await tester.runAsync(() => WeldQuoteDao().listAll()))!;
    expect(rows.single.notes, 'Materiał po stronie klienta');
    expect(rows.single.joints, isEmpty);
  });

  test('krótkie zlecenie ma czas w minutach w obu językach, cena bez zmian',
      () {
    final r = computeQuote(_smallJob);
    // 2 × (12 min + pole a² z 10% wypukłości × długość × gęstość /
    // wydajność / udział czasu jarzenia). Dwie osoby pracują równolegle.
    const kg = 3 * 3 * 1.1 * 200 * 7.85e-6;
    const h = 2 * (12 / 60 + kg / 0.5 / 0.35);
    expect(r.labourHours, closeTo(h, 1e-10));
    // Labour 15.99 + 30.00, argon 1.29, energy 0.13, filler rate 0.
    expect(r.directGrosze, 4741);
    expect(r.netGrosze, 5997);
    expect(r.grossGrosze, 7376);
    expect(r.workingDays, closeTo(h / 16, 1e-10));
    expect(computeQuote(_smallJob.copyWith(crew: 1)).netGrosze, r.netGrosze);
    for (final en in [false, true]) {
      final text = buildQuoteShareText(
          quote: _smallJob, result: r, settings: const QuoteSettings(), en: en);
      expect(text, contains('17 min'));
      expect(text, contains(en ? '3 mm, 0.2 m · TIG' : '3 mm, 0,2 m · TIG'));
      expect(text, isNot(contains('TIG + MMA')));
      expect(text, contains(formatPln(r.grossGrosze, english: en)));
    }
  });

  testWidgets('błędna liczebność brygady nie trafia do bazy ani do oferty',
      (tester) async {
    tester.view.physicalSize = const Size(780, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await (await AppDatabase.get()).delete('weld_quotes');
      await WeldQuoteDao().save(_smallJob);
    });
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(
            home: QuoteEditPage(
          quote: _smallJob,
          settings: QuoteSettings(),
          initialTab: 0,
        ))));
    await tester.pumpAndSettle();
    final crew = find.widgetWithText(TextField, 'Osób w brygadzie');
    for (final invalid in ['0', '', '100']) {
      await tester.enterText(crew, invalid);
      await tester.pumpAndSettle();
      expect(find.textContaining('1–99'), findsWidgets);
    }
    await tester.tap(find.byKey(const ValueKey('quote-total-bar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('share-text')), findsNothing);
    await tester.tap(find.text('Popraw liczbę osób'));
    await tester.pumpAndSettle();
    await tester.enterText(crew, '1');
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    final rows = (await tester.runAsync(() => WeldQuoteDao().listAll()))!;
    expect(rows.single.crew, 1);
    expect(computeQuote(rows.single).grossGrosze,
        computeQuote(_smallJob).grossGrosze);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: QuoteEditPage(
          quote: rows.single,
          settings: const QuoteSettings(),
          initialTab: 3,
        ))));
    await tester.pumpAndSettle();
    expect(find.text('35 min'), findsOneWidget);
    expect(find.byKey(const ValueKey('share-text')), findsOneWidget);
  });

  testWidgets('Zużycie i lista zakupów na 320 dp z tekstem 150%',
      (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final quote = _sample();
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: Scaffold(
                body: QuoteSummaryTab(
                    quote: quote,
                    result: computeQuote(quote),
                    settings: const QuoteSettings(),
                    beforeExport: () async {},
                    onChanged: (_) {})))));
    await tester.pumpAndSettle();
    for (final key in ['quote-consumption', 'share-shopping', 'pdf-client']) {
      final target = find.byKey(ValueKey(key));
      await tester.scrollUntilVisible(target, 260,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });
  testWidgets(
      'Filtry sumują tylko widoczne wyceny i rozpoznają numer oraz polskie litery',
      (tester) async {
    tester.view.physicalSize = const Size(540, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final one = _sample().copyWith(client: 'Śląsk Łódź');
    final two = _sample(id: 'q2', number: 'WYC/2026/002')
        .copyWith(status: QuoteStatus.accepted);
    await tester.runAsync(() async {
      await (await AppDatabase.get()).delete('weld_quotes');
      await WeldQuoteDao().save(one);
      await WeldQuoteDao().save(two);
    });
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: QuoteListPage())));
    await _settle(tester);
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('quote-search'));
    await tester.enterText(search, 'lodz slask wyc2026001');
    await tester.pumpAndSettle();
    expect(find.text('Śląsk Łódź'), findsOneWidget);
    expect(find.text(two.client), findsNothing);
    expect(
        find.text(
            'Wyświetlono 1 z 2 · ${formatPln(computeQuote(one).netGrosze)} netto'),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('filter-ACCEPTED')));
    await tester.pumpAndSettle();
    expect(find.text('Brak pasujących wycen'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quote-clear-search')));
    await tester.pumpAndSettle();
    expect(find.text(two.client), findsOneWidget);
    expect(find.text('Śląsk Łódź'), findsNothing);
  });
  testWidgets('Błąd zapisu po edycji blokuje wysłanie niezapisanej ceny',
      (tester) async {
    tester.view.physicalSize = const Size(900, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var requests = 0;
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests++;
      return 'test';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: QuoteEditPage(
                quote: _sample(),
                dao: _FailedSave(),
                settings: const QuoteSettings(),
                initialTab: 0))));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('quote-title')), 'Nowy tytuł');
    await tester.tap(find.byKey(const ValueKey('quote-total-bar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('share-text')));
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.textContaining('Nie potwierdzono zapisu'), findsOneWidget);
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final (target, sent) in [
    ('', false),
    ('dev.fluttercommunity.plus/share/unavailable', false),
    ('pl.fwp.qa.receipt/.Receive', true),
  ]) {
    testWidgets('status oferty po przekazaniu do systemu: "$target"',
        (tester) async {
      const share = MethodChannel('dev.fluttercommunity.plus/share');
      final messenger = tester.binding.defaultBinaryMessenger;
      var requests = 0;
      messenger.setMockMethodCallHandler(share, (call) async {
        expect(call.method, 'share');
        requests++;
        return target;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(share, null));
      final quote = _sample();
      final changes = <QuoteStatus>[];
      await tester.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: Scaffold(
                body: QuoteSummaryTab(
          quote: quote,
          result: computeQuote(quote),
          settings: const QuoteSettings(),
          beforeExport: () async {},
          onChanged: (value) => changes.add(value.status),
        ))),
      ));
      final button = find.byKey(const ValueKey('share-text'));
      await tester.scrollUntilVisible(button, 450,
          scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      expect(button.hitTestable(), findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(changes, sent ? [QuoteStatus.sent] : isEmpty);
    });
  }

  test('schemat v26: tabela weld_quotes istnieje', () async {
    final db = await AppDatabase.get();
    final cols = (await db.rawQuery('PRAGMA table_info(weld_quotes)'))
        .map((r) => r['name'])
        .toSet();
    expect(
        cols,
        containsAll(<String>[
          'id',
          'number',
          'title',
          'client',
          'status',
          'data_json',
          'net_grosze',
          'gross_grosze',
          'created_at',
          'updated_at',
          'deleted_at',
        ]));
    expect(AppDatabase.schemaVersion, greaterThanOrEqualTo(26));
  });

  test('DAO: zapis z sumami, kosz, numeracja, duplikat', () async {
    final db = await AppDatabase.get();
    await db.delete('weld_quotes');
    var t = DateTime(2026, 6, 1).millisecondsSinceEpoch;
    final dao = WeldQuoteDao(clock: () => t++);
    final saved = await dao.save(_sample());
    final row = (await db.query('weld_quotes')).single;
    final r = computeQuote(saved);
    expect(row['net_grosze'], r.netGrosze);
    expect(row['gross_grosze'], r.grossGrosze);
    expect(r.netGrosze, greaterThan(0));

    final back = (await dao.listAll()).single;
    expect(back.joints, hasLength(2));
    expect(back.material, QuoteMaterial.stainless);
    expect(computeQuote(back).grossGrosze, r.grossGrosze);

    expect(await dao.nextNumber(DateTime(2026, 5)), 'WYC/2026/002');

    final copy = await dao.duplicate(back, titleSuffix: '(kopia)');
    expect(copy.number, 'WYC/2026/002');
    expect(copy.title, 'Kolektor DN100 (kopia)');
    expect(copy.status, QuoteStatus.draft);
    expect(copy.id, isNot(back.id));
    expect(await dao.listAll(), hasLength(2));

    await dao.softDelete(back.id);
    expect(await dao.listAll(), hasLength(1));
    expect(await dao.listAll(onlyDeleted: true), hasLength(1));
    // Numer usuniętej oferty nie wraca na nową.
    expect(await dao.nextNumber(DateTime(2026, 5)), 'WYC/2026/003');
    await dao.restore(back.id);
    expect(await dao.listAll(), hasLength(2));
  });

  test('PDF dla klienta i wewnętrzny renderują się (PL i EN)', () async {
    pw.Font font(String f) => pw.Font.ttf(
        ByteData.sublistView(File('assets/fonts/$f').readAsBytesSync()));
    final q = _sample();
    for (final internal in [false, true]) {
      for (final en in [false, true]) {
        final doc = QuoteExport.buildPdfDocument(
          quote: q,
          result: computeQuote(q),
          settings: const QuoteSettings(
              company: QuoteCompany(name: 'Spaw-Mont Kowalski', taxId: '123')),
          internal: internal,
          en: en,
          font: font('Roboto-Regular.ttf'),
          boldFont: font('Roboto-Bold.ttf'),
          generatedAt: DateTime(2026, 10, 2),
        );
        expect(String.fromCharCodes((await doc.save()).take(5)), '%PDF-');
      }
    }
    expect(quoteFileName(q, internal: false, en: false),
        'Oferta_WYC-2026-001.pdf');
    expect(quoteFileName(q, internal: true, en: true),
        'Cost_estimate_WYC-2026-001.pdf');
  });

  test('tekst do wysłania: zakres, netto, VAT, brutto — bez narzutu', () {
    final q = _sample();
    final r = computeQuote(q);
    final text = buildQuoteShareText(
        quote: q,
        result: r,
        settings: const QuoteSettings(
            company: QuoteCompany(person: 'Jan', phone: '600 100 200')),
        en: false);
    expect(text, contains('Wycena WYC/2026/001'));
    expect(text, contains('20 × Spoina doczołowa rury DN100 Sch 10S'));
    expect(text, contains('Netto: ${formatPln(r.netGrosze)}'));
    expect(text, contains('Brutto: ${formatPln(r.grossGrosze)}'));
    expect(text, contains('Dojazd'));
    expect(text, isNot(contains('Zysk')));
    expect(text, contains('Jan, 600 100 200'));
  });

  test('moje stawki: zapis i odczyt, ceny spoiw per materiał', () async {
    const store = QuoteSettingsStore();
    final s = const QuoteSettings()
        .copyWith(
      baseRates: const QuoteRates(welderRate: 120, vat: QuoteVat.notApplicable),
      company: const QuoteCompany(name: 'Firma'),
      material: QuoteMaterial.duplex,
      terms: 'Płatność 14 dni',
    )
        .withFillerPrices(QuoteMaterial.duplex, {QuoteProcess.tig: 199});
    await store.save(s);
    final back = await store.load();
    expect(back.baseRates.welderRate, 120);
    expect(back.baseRates.vat, QuoteVat.notApplicable);
    expect(back.company.name, 'Firma');
    expect(back.material, QuoteMaterial.duplex);
    expect(back.terms, 'Płatność 14 dni');
    final rates = back.ratesFor(QuoteMaterial.duplex);
    expect(rates.fillerPriceOf(QuoteProcess.tig), 199);
    // Proces bez zapamiętanej ceny — cena domyślna materiału.
    expect(rates.fillerPriceOf(QuoteProcess.mma),
        kDefaultFillerPrices[QuoteMaterial.duplex]![QuoteProcess.mma]);
    expect(rates.welderRate, 120);
  });

  test('tekst oferty ujmuje również koszt starszej pozycji bez opisu', () {
    final quote = _sample().copyWith(joints: [], extras: const [
      QuoteExtra(
          id: 'e',
          quantity: 0.125,
          unit: 'h',
          unitPrice: 8.04,
          withMarkup: false),
    ]);
    for (final en in [false, true]) {
      final text = buildQuoteShareText(
          quote: quote,
          result: computeQuote(quote),
          settings: const QuoteSettings(),
          en: en);
      expect(
          text,
          contains(en
              ? 'Additional item — 0.125 h'
              : 'Pozycja dodatkowa — 0,125 h'));
      expect(text, contains(formatPln(101, english: en)));
      expect(text, contains(formatPln(124, english: en)));
    }
  });

  testWidgets('nowa wycena → spoina wpisana ręcznie → zapis i lista',
      (tester) async {
    await tester.runAsync(() async {
      final db = await AppDatabase.get();
      await db.delete('weld_quotes');
    });
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: QuoteListPage()),
    ));
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Pierwsza wycena'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('new-quote')));
    await _settle(tester);
    await tester.pumpAndSettle();
    // Edytor otwiera się na zakładce „Spoiny".
    expect(find.byKey(const ValueKey('add-joint')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('add-joint')));
    await tester.pumpAndSettle();
    expect(find.byType(QuoteJointPage), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Średnica OD'), '114,3');
    await tester.enterText(find.widgetWithText(TextField, 'Ścianka t'), '6,02');
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('count-plus')));
      await tester.pump();
    }
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('save-joint')), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Pozycja netto (4 szt.)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('save-joint')));
    await tester.pumpAndSettle();

    // Pozycja na liście i suma na pasku.
    expect(find.text('4×'), findsOneWidget);
    expect(find.textContaining('Ø114,3 × 6,02'), findsOneWidget);
    expect(find.byKey(const ValueKey('quote-total-bar')), findsOneWidget);

    // Autozapis po chwili.
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    final rows = (await tester.runAsync(() => WeldQuoteDao().listAll()))!;
    expect(rows, hasLength(1));
    expect(rows.single.joints.single.count, 4);
    expect(rows.single.number, startsWith('WYC/'));

    // Wynik: kwota brutto i przyciski wysyłki.
    await tester.tap(find.byKey(const ValueKey('quote-total-bar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pdf-client')), findsOneWidget);

    // Powrót do listy — karta wyceny.
    await tester.pageBack();
    await _settle(tester);
    await tester.pumpAndSettle();
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Wycena bez nazwy'), findsOneWidget);
    expect(find.textContaining('4 spoin'), findsOneWidget);
  });

  testWidgets(
      'praca rozliczana w części godziny zachowuje ilość po ponownej edycji',
      (tester) async {
    tester.view.physicalSize = const Size(780, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: QuoteListPage()),
    ));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('new-quote')));
    await _settle(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-extra')));
    await tester.pumpAndSettle();
    final qty = find.byKey(const ValueKey('extra-qty'));
    final price = find.byKey(const ValueKey('extra-price'));
    await tester.enterText(find.byKey(const ValueKey('extra-desc')), 'Praca');
    await tester.enterText(qty, '0,125');
    await tester.enterText(price, '8,042');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('extra-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('0,125 szt. × 8,042 zł'), findsOneWidget);
    expect(find.text(formatPln(101)), findsOneWidget);
    await tester.tap(find.text('Praca'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(qty).controller!.text, '0,125');
    expect(tester.widget<TextField>(price).controller!.text, '8,042');
    await tester.tap(find.byKey(const ValueKey('extra-save')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
  });

  testWidgets('pusta wycena nie zapisuje się przy wyjściu', (tester) async {
    await tester.runAsync(() async {
      final db = await AppDatabase.get();
      await db.delete('weld_quotes');
    });
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: const MaterialApp(home: QuoteListPage()),
    ));
    await _settle(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-quote')));
    await _settle(tester);
    await tester.pumpAndSettle();
    await tester.pageBack();
    await _settle(tester);
    await tester.pumpAndSettle();
    final rows = (await tester.runAsync(() => WeldQuoteDao().listAll()))!;
    expect(rows, isEmpty);
    expect(find.text('Pierwsza wycena'), findsOneWidget);
  });

  testWidgets(
      'zapisana wycena: usunięcie jedynej spoiny (bez tytułu) trafia do bazy',
      (tester) async {
    final saved = _sample(id: 'clear-me').copyWith(title: '', client: '');
    await tester.runAsync(() async {
      final db = await AppDatabase.get();
      await db.delete('weld_quotes');
      await WeldQuoteDao().save(saved.copyWith(joints: [saved.joints.first]));
    });
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        home: QuoteEditPage(
          quote: saved.copyWith(joints: [saved.joints.first], extras: const []),
          settings: const QuoteSettings(),
          saveDelay: const Duration(milliseconds: 100),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Więcej'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Usuń').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    final rows = (await tester.runAsync(() => WeldQuoteDao().listAll()))!;
    expect(rows.single.joints, isEmpty);
    // Usunięcie pozycji zostawia wycenę z „Cofnij" — tu sprawdzamy bazę.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('pole liczbowe pokazuje wartość zmienioną z zewnątrz',
      (tester) async {
    var value = 32.0;
    late StateSetter setOuter;
    await tester.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(builder: (context, setState) {
            setOuter = setState;
            return QuoteNumberField(
              label: 'TIG 141',
              value: value,
              unit: 'zł/kg',
              onChanged: (_) {},
            );
          }),
        ),
      ),
    ));
    expect(find.text('32'), findsOneWidget);
    // Zmiana materiału podmienia cenę spoiwa w modelu.
    setOuter(() => value = 115);
    await tester.pump();
    expect(find.text('115'), findsOneWidget);
    // Puste pole = błąd, a nie cicha stara wartość.
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.text('Wpisz wartość'), findsOneWidget);
  });
}
