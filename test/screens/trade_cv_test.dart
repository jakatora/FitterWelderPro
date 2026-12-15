import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/account_screen.dart';
import 'package:cut_list_app/screens/trade_cv_page.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/trade_cv.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:cut_list_app/domain/qualification/certificate_status.dart';
import 'package:cut_list_app/domain/qualification/welder_certificate.dart';

import '../support/test_database.dart';
import 'package:cut_list_app/database/welder_certificate_dao.dart';

void main() {
  useTestDatabase();
  TestWidgetsFlutterBinding.ensureInitialized();
  final draft = <String, dynamic>{
    'displayName': 'Łukasz Wójcik',
    'profession': 'Monter rurociągów',
    'processes': ['141', '135'],
    'experienceYears': 12,
    'qualifications': 'Spawanie rur i konstrukcji stalowych',
    'email': 'secret@example.invalid',
    'stamp': 'STAMP-3',
    'publicProfile': true,
    'profileTag': 'a' * 64,
    'trade': {
      'languages': 'Polski, English B2',
      'materials': '316L, P235GH, duplex',
      'portfolio':
          'Montaż węzłów chłodniczych i prefabrykacja rurociągów ze stali nierdzewnej.',
      'availability': 'Od 15 stycznia 2027',
      'visible': ['portfolio']
    }
  };
  final today = DateTime(2026, 12, 15);
  WelderCertificate sample({String id = 'one', int updated = 1}) =>
      WelderCertificate(
          id: id,
          certNo: 'PRIVATE-ID',
          examiner: 'EXAMINER',
          welderStamp: 'STAMP-3',
          photoPath: 'SECRET.jpg',
          standard: QualificationStandard.iso9606_1,
          processes: '141',
          testDate: DateTime(2026, 10, 31),
          expiryDate: DateTime(2029, 10, 31),
          createdAt: 1,
          updatedAt: updated);
  late AccountService service;
  late List<CertificateEvaluation> records;
  bool failRead = false;
  int attempts = 0;
  int loads = 0;
  Completer<void>? gate;
  late ShareResultStatus status;
  Finder key(String k) => find.byKey(Key('cv-$k'));
  Future<void> prepare() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    FeedbackConsent.instance.resetForTest();
    service = AccountService.forTesting(MockClient((request) async {
      if (!request.url.path.endsWith('/login')) {
        throw StateError('Unexpected HTTP');
      }
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'token': 'test',
            'account': {'id': 'one', ...draft}
          })),
          200);
    }));
    AccountService.instance = service;
    await service.signIn('secret@example.invalid', 'test-password');
    records = [evaluateCertificate(sample(), asOf: today)];
    attempts = 0;
    loads = 0;
    failRead = false;
    gate = null;
    status = ShareResultStatus.dismissed;
  }

  Future<List<CertificateEvaluation>> read(DateTime _) async {
    loads++;
    if (failRead) throw StateError('offline');
    if (loads > 1 && gate != null) await gate!.future;
    return records;
  }

  TradeCvPage editor() => TradeCvPage(
      account: service,
      draft: draft,
      read: read,
      deliver: (bytes, current) async {
        expect(current(), true);
        expect(ascii.decode(bytes.take(4).toList()), '%PDF');
        attempts++;
        return ShareResult('mock', status);
      });
  Future<void> settle(WidgetTester t) async {
    for (int i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 90));
    }
  }

  Future<void> show(WidgetTester t, Widget child) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(theme: buildAppTheme(), home: child)));
    await settle(t);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await settle(t);
    await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
    await settle(t);
    await t.tap(f);
    await settle(t);
  }

  Future<void> deliver(WidgetTester t) async {
    await tap(t, key('share'));
    for (var i = 0;
        i < 20 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        i++) {
      await t.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 20)));
      await settle(t);
    }
  }

  test('allowlist and independent calendar boundary, including missing dates',
      () {
    final f = cvFields(draft, english: false);
    expect(f.containsKey('stamp'), false);
    expect(f.containsKey('profileTag'), false);
    expect(f['processes']!.value, contains('141 · TIG'));
    expect(f['experienceYears']!.value, '12');
    final end = evaluateCertificate(sample(), asOf: DateTime(2027, 4, 30));
    expect(end.state, QualificationState.confirmationDue);
    expect(end.continuityDeadline, DateTime(2027, 4, 30));
    final late = evaluateCertificate(sample(), asOf: DateTime(2027, 5, 1));
    expect(cvCertificate(late, english: true).value,
        contains('Continuity lapsed'));
    const record = WelderCertificate(
        id: 'legacy',
        standard: QualificationStandard.iso9606_1,
        createdAt: 0,
        updatedAt: 0);
    expect(
        cvCertificate(evaluateCertificate(record, asOf: today), english: false)
            .value,
        'Do weryfikacji');
    final entry = cvCertificate(end, english: false);
    expect(entry.value, contains('2027-04-30'));
    for (final private in ['PRIVATE-ID', 'EXAMINER', 'STAMP-3', 'SECRET.jpg']) {
      expect(entry.toString(), isNot(contains(private)));
    }
  });
  test('the register never crosses owners, including identical stamps',
      () async {
    await prepare();
    final dao = WelderCertificateDao();
    await dao.upsert(sample());
    expect((await readCvCertificates(today)).single.certificate.id, 'one');
    final next = AccountService.forTesting(MockClient((r) async =>
        http.Response('{"account":{"id":"other"},"token":"other"}', 200)));
    AccountService.instance = next;
    await next.signIn('other@example.invalid', 'test-password');
    expect(await readCvCertificates(today), isEmpty);
    await dao.upsert(sample(id: 'other'));
    expect((await readCvCertificates(today)).single.certificate.id, 'other');
    AccountService.instance = service;
    expect((await readCvCertificates(today)).single.certificate.id, 'one');
    await service.invalidateSession();
    await expectLater(readCvCertificates(today), throwsStateError);
  });
  test('unsupported glyphs are rejected before handing off PDF', () async {
    final cv = TradeCv(
        english: false,
        name: '🛠',
        date: today,
        fields: [(label: 'A', value: 'B')],
        certificates: []);
    expect(await cv.pdf(), isNull);
  });
  testWidgets(
      'open from profile with unsaved edits, cannot publish private fields by default',
      (t) async {
    await prepare();
    await show(t, const AccountScreen(professionalOnly: true));
    await t.enterText(find.byType(TextFormField).at(1), 'Nowy zawód');
    await tap(t, find.byKey(const Key('create-trade-cv')));
    expect(find.text('Nowy zawód'), findsOneWidget);
    expect(t.widget<FilledButton>(key('review')).onPressed, isNull);
    await tap(t, key('profession'));
    await tap(t, key('review'));
    expect(find.text('Nowy zawód'), findsOneWidget);
    expect(find.text('secret@example.invalid'), findsNothing);
    expect(find.text('STAMP-3'), findsNothing);
    expect(find.textContaining('prefabrykacja'), findsNothing);
    expect(service.account!['profession'], draft['profession']);
    await tap(t, key('edit'));
    await tap(t, key('email'));
    await tap(t, key('review'));
    expect(find.text('secret@example.invalid'), findsOneWidget);
    await service.invalidateSession();
    await settle(t);
    expect(
        find.text('secret@example.invalid', skipOffstage: false), findsNothing);
    expect(key('share'), findsNothing);
  });
  testWidgets('register retry, approval, dismissal and successful retry',
      (t) async {
    await prepare();
    await show(t, editor());
    failRead = true;
    await tap(t, key('load'));
    expect(find.text('Ponów odczyt'), findsOneWidget);
    failRead = false;
    await tap(t, key('load'));
    await tap(t, key('cert-one'));
    await tap(t, key('review'));
    expect(find.textContaining('PRIVATE-ID'), findsNothing);
    expect(find.textContaining('2027-04-30'), findsOneWidget);
    await deliver(t);
    expect(attempts, 1);
    expect(find.text('Anulowano udostępnianie.'), findsOneWidget);
    status = ShareResultStatus.success;
    await deliver(t);
    expect(attempts, 2);
    expect(loads, 4);
  });
  testWidgets('changed record needs a new review before delivery', (t) async {
    await prepare();
    await show(t, editor());
    await tap(t, key('load'));
    await tap(t, key('cert-one'));
    await tap(t, key('review'));
    records = [evaluateCertificate(sample(updated: 2), asOf: today)];
    await deliver(t);
    expect(find.textContaining('Rejestr się zmienił'), findsOneWidget);
    expect(attempts, 0);
    expect(t.widget<FilledButton>(key('review')).onPressed, isNull);
  });
  testWidgets('expired login during certificate recheck prevents delivery',
      (t) async {
    await prepare();
    await show(t, editor());
    await tap(t, key('load'));
    await tap(t, key('cert-one'));
    await tap(t, key('review'));
    gate = Completer<void>();
    await deliver(t);
    expect(loads, 2);
    await service.invalidateSession();
    gate!.complete();
    await settle(t);
    expect(attempts, 0);
    expect(key('share'), findsNothing);
    expect(find.textContaining('Łukasz'), findsNothing);
  });

  test('a revoked session removes its temporary PDF before the handoff',
      () async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final temp = await Directory.systemTemp.createTemp('cv_test_');
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await temp.delete();
    });
    messenger.setMockMethodCallHandler(channel, (request) async {
      expect(request.method, 'getTemporaryDirectory');
      return temp.path;
    });
    final bytes = await TradeCv(
        name: 'Adam',
        english: false,
        date: today,
        fields: [(label: 'A', value: 'B')],
        certificates: []).pdf();
    int checks = 0;
    final result = await deliverTradeCv(bytes!, () {
      checks++;
      if (checks == 3) {
        final file = temp.listSync(recursive: true).whereType<File>().single;
        expect(file.path, endsWith('CV.pdf'));
        expect(file.readAsBytesSync(), orderedEquals(bytes));
      }
      return checks < 3;
    });
    expect(checks, 3);
    expect(result.status, ShareResultStatus.dismissed);
    expect(await temp.list().toList(), isEmpty);
  });
  testWidgets('unsupported character gives a recoverable error without sharing',
      (t) async {
    await prepare();
    await show(t, editor());
    await t.enterText(key('name'), 'Anna 🛠');
    await tap(t, key('profession'));
    await tap(t, key('review'));
    await deliver(t);
    expect(find.textContaining('Czcionka PDF'), findsOneWidget);
    expect(attempts, 0);
    await tap(t, key('edit'));
    await t.enterText(key('name'), 'Anna');
    await tap(t, key('review'));
    await deliver(t);
    expect(attempts, 1);
  });
}
