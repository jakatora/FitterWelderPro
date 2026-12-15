import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:crypto/crypto.dart';
// „Usuń moje dane" pod zabezpieczony backend: NAJPIERW serwer
// (DELETE /api/fitter/me), POTEM telefon — i jasne podsumowanie, co gdzie
// zniknęło. Stary backend (404), brak sieci i limit (429) mają własne ścieżki.
// Atrapa HTTP — zero prawdziwych połączeń.

import '../support/test_account.dart';
import '../support/test_database.dart';
import 'dart:async';
import 'dart:convert';

import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/feedback/feedback_store.dart';
import 'package:cut_list_app/feedback/feedback_uploader.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/legal/legal_texts.dart';
import 'package:cut_list_app/screens/root_gate.dart';
import 'package:cut_list_app/screens/profile_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/services/user_profile.dart';
import 'package:cut_list_app/widgets/scan_consent_gate.dart';

const _deviceId = '0123456789abcdef0123456789abcdef';
const _secret = 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789-_AbCdE';

http.Response _json(int status, Object body) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void _seed() {
  SharedPreferences.setMockInitialValues({
    'user_profile_v1':
        jsonEncode({'firstName': 'Marek', 'lastName': 'Kowalczyk'}),
    'legal_consent_v1': jsonEncode({
      'version': kLegalVersion,
      'acceptedAt': '2026-09-24T12:00:00.000',
    }),
    'fitter_device_id': _deviceId,
    'fitter_install_secret': _secret,
  });
  UserProfileService.instance.resetForTest();
  LegalConsent.instance.resetForTest();
  BlockedUsers.instance.resetForTest();
  PremiumService.instance.resetForTest();
}

Future<void> _pumpFor(WidgetTester tester, int frames) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 120));
    await flushTestDatabase(tester);
  }
}

Future<void> _openProfile(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1100, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(AppLanguageScope(
    controller: AppLanguageController(AppLanguage.en),
    child: const MaterialApp(home: ProfileScreen()),
  ));
  await _pumpFor(tester, 6);
}

Future<void> _confirmDelete(WidgetTester tester) async {
  await tester.tap(find.text('Delete my data'));
  await _pumpFor(tester, 6);
  await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
  await _pumpFor(tester, 12);
}

Finder _inDialog(String text) => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.textContaining(text),
    );

class _FailedMarkerRemoval extends InMemorySharedPreferencesStore {
  _FailedMarkerRemoval(this.refuse, {this.target = ReportedMessages.prefsKey})
      : super.empty();
  final String target;
  final bool refuse;
  bool fail = true;
  @override
  Future<bool> remove(String key) async {
    if (fail && key == 'flutter.$target') return !refuse;
    return super.remove(key);
  }
}

void main() {
  useTestDatabase();
  useGuestAccount();
  final requests = <http.Request>[];

  void backend(Future<http.Response> Function(http.Request) respond) {
    ApiClient.instance.debugSetClient(MockClient((r) async {
      requests.add(r);
      return respond(r);
    }));
  }

  setUp(() {
    requests.clear();

    FeedbackConsent.instance.resetForTest();
    FeedbackStore.instance.resetForTest();
    FeedbackUploader.instance.resetForTest();
    _seed();
  });

  tearDown(() => ApiClient.instance.debugSetClient(null));

  testWidgets('zmiana konta podczas potwierdzania nie wysyła usunięcia ani nie kasuje profilu', (tester) async {
    backend((_) async => _json(500, {}));
    await _openProfile(tester);
    await tester.tap(find.text('Delete my data'));
    await _pumpFor(tester, 4);
    await seedSignedInAccount();
    await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
    await _pumpFor(tester, 5);
    expect(requests, isEmpty);
    expect(await UserProfileService.instance.get(), isNotNull);
    expect(find.byType(ProfileScreen), findsOneWidget);
  });

  testWidgets('przełączenie konta po wysłaniu DELETE chroni dane lokalne nowej sesji', (tester) async {
    final pending = Completer<http.Response>();
    backend((_) => pending.future);
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(requests, hasLength(1));
    await seedSignedInAccount();
    pending.complete(_json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
    await _pumpFor(tester, 10);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_profile_v1'), contains('Marek'));
    expect(prefs.getString('fitter_device_id'), _deviceId);
    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(_inDialog('Data deleted'), findsNothing);
  });

  testWidgets('lokalna diagnostyka i stary identyfikator znikają dopiero po potwierdzeniu serwera', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    const feedback = '0123456789abcdef0123456789abcdef';
    await prefs.setString(FeedbackConsent.installIdKey, feedback);
    await prefs.setString(FeedbackStore.corruptKey, 'old diagnostic text');
    await prefs.setString('work_offers_v1', 'damaged offer');
    await prefs.setString('work_offers_v1.owner.account%3Aother', 'private comparison');
    await prefs.setString('slope_draft_v1.guest', 'guest form');
    await prefs.setString('slope_draft_v1.account:other', 'private');
    await FeedbackConsent.instance.grant();
    backend((_) async => _json(200, {
      'ok': true, 'deleted': {'feedback_reports': 3}, 'premium_retained': false,
    }));
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(requests.single.headers['X-Feedback-Id'], feedback);
    expect(requests.single.headers[kDeviceIdHeader], _deviceId);
    expect(_inDialog('Diagnostic reports: 3'), findsOneWidget);
    expect(prefs.containsKey('work_offers_v1'), isFalse);
    expect(prefs.getString('work_offers_v1.owner.account%3Aother'), 'private comparison');
    expect(prefs.containsKey('slope_draft_v1.guest'), isFalse);
    expect(prefs.getString('slope_draft_v1.account:other'), 'private');
    await prefs.reload();
    expect(prefs.containsKey(FeedbackConsent.installIdKey), isFalse);
    expect(prefs.containsKey(FeedbackStore.corruptKey), isFalse);
    expect(await FeedbackConsent.instance.isGranted(), isFalse);
  });

  testWidgets('kasowanie offline zostawia identyfikator diagnostyki do ponowienia', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    const feedback = '0123456789abcdef0123456789abcdef';
    await prefs.setString(FeedbackConsent.installIdKey, feedback);
    await prefs.setString(FeedbackStore.corruptKey, 'private diagnostic text');
    backend((_) async => throw http.ClientException('offline'));
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(prefs.getString(FeedbackStore.corruptKey), isNotNull);
    await tester.tap(find.text('Delete from device only'));
    await _pumpFor(tester, 12);
    await prefs.reload();
    expect(prefs.getString(FeedbackStore.corruptKey), isNull);
    expect(prefs.getString(FeedbackConsent.installIdKey), feedback);
    expect(_inDialog('We retained the diagnostics identifier'), findsOneWidget);
  });

  testWidgets('profil ostrzega o nieusuniętej instalacji', (tester) async {
    final values = await SharedPreferencesStorePlatform.instance.getAll();
    final disk = _FailedMarkerRemoval(false, target: 'fitter_install_secret');
    for (final entry in values.entries) {
      await disk.setValue('String', entry.key, entry.value);
    }
    SharedPreferencesStorePlatform.instance = disk;
    backend((_) async =>
        _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(find.text('Data deletion incomplete'), findsOneWidget);
    expect(_inDialog('installation identifier'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getString('fitter_device_id'), _deviceId);
    expect(prefs.getString('fitter_install_secret'), _secret);
  });

  testWidgets('usuwanie danych obejmuje pamięć poprawek asystenta', (tester) async {
    final key = 'assistant_corrections_v1_${sha256.convert(utf8.encode('guest'))}';
    await tester.runAsync(() => const FlutterSecureStorage().write(key: key, value: '[]'));
    backend((_) async =>
        _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
    await _openProfile(tester);
    await _confirmDelete(tester);
    final saved = await tester.runAsync(() => const FlutterSecureStorage().read(key: key));
    expect(saved, isNull);
  });

  testWidgets('profil ostrzega o nieusuniętej zgodzie na zasady',
      (tester) async {
    final values = await SharedPreferencesStorePlatform.instance.getAll();
    final disk = _FailedMarkerRemoval(false, target: 'legal_consent_v1');
    for (final entry in values.entries) {
      await disk.setValue('String', entry.key, entry.value);
    }
    SharedPreferencesStorePlatform.instance = disk;
    backend((_) async =>
        _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(find.text('Data deletion incomplete'), findsOneWidget);
    expect(_inDialog('rules consent'), findsOneWidget);
  });

  testWidgets('profil ostrzega o nieusuniętym imieniu i nazwisku',
      (tester) async {
    final values = await SharedPreferencesStorePlatform.instance.getAll();
    final disk = _FailedMarkerRemoval(false, target: 'user_profile_v1');
    for (final entry in values.entries) {
      await disk.setValue('String', entry.key, entry.value);
    }
    SharedPreferencesStorePlatform.instance = disk;
    backend((_) async =>
        _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(find.text('Data deletion incomplete'), findsOneWidget);
    expect(_inDialog('profile name'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getString('user_profile_v1'), contains('Marek'));
  });

  testWidgets('profil ostrzega o nieusuniętej tożsamości spawacza',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'welder_identity_v1',
        jsonEncode({
          'stamp': 'AA',
          'email': 'welder@example.test',
          'gdprConsentAt': '2026-10-31T08:00:00.000',
          'qualificationDeclaredAt': '2026-10-31T08:00:00.000',
        }));
    final values = await SharedPreferencesStorePlatform.instance.getAll();
    final disk = _FailedMarkerRemoval(false, target: 'welder_identity_v1');
    for (final entry in values.entries) {
      await disk.setValue('String', entry.key, entry.value);
    }
    SharedPreferencesStorePlatform.instance = disk;
    backend((_) async =>
        _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(find.text('Data deletion incomplete'), findsOneWidget);
    expect(_inDialog('welder identity and qualifications'), findsOneWidget);
    await prefs.reload();
    expect(
        prefs.getString('welder_identity_v1'), contains('welder@example.test'));
  });

  testWidgets('nieutrwalone wycofanie skanera ostrzega i pozwala ponowić',
      (tester) async {
    ScanConsent.resetForTest();
    await ScanConsent.accept();
    final values = await SharedPreferencesStorePlatform.instance.getAll();
    final disk = _FailedMarkerRemoval(false, target: ScanConsent.prefsKey);
    for (final entry in values.entries) {
      await disk.setValue('String', entry.key, entry.value);
    }
    SharedPreferencesStorePlatform.instance = disk;
    await _openProfile(tester);
    final withdraw = find.byKey(const ValueKey('consent-withdraw-scanner'));
    await tester.ensureVisible(withdraw);
    await tester.tap(withdraw);
    await _pumpFor(tester, 4);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Withdraw'));
    await _pumpFor(tester, 8);
    expect(find.textContaining('Consent withdrawn for this session.'),
        findsOneWidget);
    expect(ScanConsent.isAccepted, isFalse);
    expect(find.text('Retry'), findsOneWidget);
    expect(
        find.text(
            'Withdrawn for this session — retry deleting the saved consent'),
        findsOneWidget);
    disk.fail = false;
    await tester.tap(withdraw);
    await _pumpFor(tester, 4);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Withdraw'));
    await _pumpFor(tester, 8);
    expect(withdraw, findsNothing);
    expect(
        find.text(
            'Withdrawn for this session — retry deleting the saved consent'),
        findsNothing);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getString(ScanConsent.prefsKey), isNull);
  });

  testWidgets('nieutrwalone wycofanie zasad ostrzega i pozwala ponowić',
      (tester) async {
    LegalConsent.instance.resetForTest();
    await LegalConsent.instance.accept();
    final values = await SharedPreferencesStorePlatform.instance.getAll();
    final disk = _FailedMarkerRemoval(false, target: 'legal_consent_v1');
    for (final entry in values.entries) {
      await disk.setValue('String', entry.key, entry.value);
    }
    SharedPreferencesStorePlatform.instance = disk;
    await _openProfile(tester);
    final withdraw = find.byKey(const ValueKey('consent-withdraw-rules'));
    await tester.ensureVisible(withdraw);
    await tester.tap(withdraw);
    await _pumpFor(tester, 4);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Withdraw'));
    await _pumpFor(tester, 8);
    expect(find.textContaining('Consent withdrawn for this session.'),
        findsOneWidget);
    expect(LegalConsent.instance.isAccepted, isFalse);
    expect(find.text('Retry'), findsOneWidget);
    expect(
        find.text(
            'Withdrawn for this session — retry deleting the saved consent'),
        findsOneWidget);
    disk.fail = false;
    await tester.tap(withdraw);
    await _pumpFor(tester, 4);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Withdraw'));
    await _pumpFor(tester, 8);
    expect(withdraw, findsNothing);
    expect(
        find.text(
            'Withdrawn for this session — retry deleting the saved consent'),
        findsNothing);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getString('legal_consent_v1'), isNull);
  });

  for (final refuse in [true, false]) {
    testWidgets('profil wykrywa nieusuniętą zgodę skanera: $refuse',
        (tester) async {
      ScanConsent.resetForTest();
      await ScanConsent.accept();
      final values = await SharedPreferencesStorePlatform.instance.getAll();
      final disk = _FailedMarkerRemoval(refuse, target: ScanConsent.prefsKey);
      for (final entry in values.entries) {
        await disk.setValue('String', entry.key, entry.value);
      }
      SharedPreferencesStorePlatform.instance = disk;
      backend((_) async =>
          _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
      await _openProfile(tester);
      await _confirmDelete(tester);
      expect(find.text('Data deletion incomplete'), findsOneWidget);
      expect(_inDialog('scanner consent'), findsOneWidget);
      expect(ScanConsent.isAccepted, isFalse);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getString(ScanConsent.prefsKey), isNotNull);
    });
  }

  for (final refuse in [true, false]) {
    testWidgets(
        'profil ostrzega o nieusuniętych oznaczeniach (odmowa: $refuse)',
        (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(ReportedMessages.prefsKey, '[11]');
      ReportedMessages.instance.resetForTest();
      final values = await SharedPreferencesStorePlatform.instance.getAll();
      final disk = _FailedMarkerRemoval(refuse);
      for (final entry in values.entries) {
        await disk.setValue('String', entry.key, entry.value);
      }
      SharedPreferencesStorePlatform.instance = disk;
      backend((_) async =>
          _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
      await _openProfile(tester);
      await _confirmDelete(tester);
      expect(find.text('Data deletion incomplete'), findsOneWidget);
      expect(_inDialog('reported message markers'),
          findsOneWidget);
      await prefs.reload();
      expect(prefs.getString(ReportedMessages.prefsKey), '[11]');
      expect(find.byType(ProfileScreen), findsOneWidget);
    });
  }

  testWidgets('nietrwałe odblokowanie pokazuje ostrzeżenie', (tester) async {
    await (await SharedPreferences.getInstance())
        .setString('blocked_authors_v1', '{"old":"Starszy","bad":42}');
    BlockedUsers.instance.resetForTest();
    await _openProfile(tester);
    final button = find.text('Unblock');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await _pumpFor(tester, 6);
    expect(
        find.text(
            'Unblocked for this session. Could not save the change for later.'),
        findsOneWidget);
  });

  testWidgets('profil ostrzega o nieusuniętych blokadach autorów',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('blocked_authors_v1', '{broken');
    BlockedUsers.instance.resetForTest();
    final values = await SharedPreferencesStorePlatform.instance.getAll();
    final disk = _FailedMarkerRemoval(true, target: 'blocked_authors_v1');
    for (final entry in values.entries) {
      await disk.setValue('String', entry.key, entry.value);
    }
    SharedPreferencesStorePlatform.instance = disk;
    backend((_) async =>
        _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
    await _openProfile(tester);
    await _confirmDelete(tester);
    expect(find.text('Data deletion incomplete'), findsOneWidget);
    expect(_inDialog('blocked authors'), findsOneWidget);
    await prefs.reload();
    expect(prefs.getString('blocked_authors_v1'), '{broken');
  });

  for (final refuse in [true, false]) {
    testWidgets('profil ostrzega o nieusuniętej historii asystenta: $refuse',
        (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode([
        {
          'id': 'h1',
          'kind': 'test',
          'summary': 'Historia',
          'recordId': 'r1',
          'at': 1793404800000,
          'byVoice': false,
          'ownerScope': 'guest',
        }
      ]);
      await prefs.setString('assistant_history_v1', raw);

      final values = await SharedPreferencesStorePlatform.instance.getAll();
      final disk = _FailedMarkerRemoval(refuse, target: 'assistant_history_v1');
      for (final entry in values.entries) {
        await disk.setValue('String', entry.key, entry.value);
      }
      SharedPreferencesStorePlatform.instance = disk;
      backend((_) async =>
          _json(200, {'ok': true, 'deleted': {}, 'premium_retained': false}));
      await _openProfile(tester);
      await _confirmDelete(tester);
      expect(find.text('Data deletion incomplete'), findsOneWidget);
      expect(_inDialog('assistant history'), findsOneWidget);
      await prefs.reload();
      expect(prefs.getString('assistant_history_v1'), raw);
    });
  }

  testWidgets('okno potwierdzenia mówi o serwerze i o telefonie',
      (tester) async {
    backend((_) async => _json(500, {}));
    await _openProfile(tester);
    await tester.tap(find.text('Delete my data'));
    await _pumpFor(tester, 6);
    expect(_inDialog('server data tied to this installation'), findsOneWidget);
    expect(_inDialog('messages posted under it'), findsOneWidget);
    expect(_inDialog('welder identity'), findsOneWidget);
    // Od v21 numer i ważność uprawnienia są w rejestrze, nie w tożsamości.
    expect(
        _inDialog('welder qualification register (certificates, photos, '
            'reminders)'),
        findsOneWidget);
    expect(_inDialog('WPQR number'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await _pumpFor(tester, 4);
    expect(requests, isEmpty, reason: 'anulowanie nie może niczego wysłać');
  });

  testWidgets('200: serwer PRZED telefonem, podsumowanie z licznikami',
      (tester) async {
    String? profileAtRequest;
    String? deviceAtRequest;
    backend((r) async {
      final prefs = await SharedPreferences.getInstance();
      profileAtRequest = prefs.getString('user_profile_v1');
      deviceAtRequest = prefs.getString('fitter_device_id');
      return _json(200, {
        'ok': true,
        'deleted': {
          'chat_messages': 2,
          'chat_reports': 1,
          'job_listings': 0,
          'device_secret': 1,
          'rate_counters': 3,
          'premium': 0,
        },
        'premium_retained': false,
        'message': 'Usunęliśmy Twoje dane z serwera.',
      });
    });

    await _openProfile(tester);
    await _confirmDelete(tester);

    final req = requests.single;
    expect(req.method, 'DELETE');
    expect(req.url.path, '/api/fitter/me');
    expect(req.headers[kDeviceIdHeader], _deviceId);
    expect(req.headers[kInstallSecretHeader], _secret);
    // Żądanie poszło, zanim cokolwiek zniknęło z telefonu.
    expect(profileAtRequest, isNotNull);
    expect(deviceAtRequest, _deviceId);

    expect(find.byType(RootGate), findsOneWidget);
    expect(_inDialog('Data deleted'), findsOneWidget);
    expect(_inDialog('Chat messages: 2'), findsOneWidget);
    expect(_inDialog('Reports: 1'), findsOneWidget);
    expect(_inDialog('installation identifier and secret'), findsWidgets);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_profile_v1'), isNull);
    expect(prefs.getString('legal_consent_v1'), isNull);
    // Nowa, niezwiązana z niczym tożsamość instalacji.
    expect(prefs.getString('fitter_device_id'), isNot(_deviceId));
    expect(prefs.getString('fitter_install_secret'), isNot(_secret));

    await tester.tap(find.text('Got it'));
    await _pumpFor(tester, 4);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('404 (stary backend): lokalnie usunięte, serwer — mailowo',
      (tester) async {
    backend((_) async => http.Response('Cannot DELETE /api/fitter/me', 404));
    await _openProfile(tester);
    await _confirmDelete(tester);

    expect(find.byType(RootGate), findsOneWidget);
    expect(_inDialog('Deleted from this device only'), findsOneWidget);
    expect(_inDialog('does not support deletion from the app'), findsOneWidget);
    expect(_inDialog('jakatora68@gmail.com'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_profile_v1'), isNull);
  });

  testWidgets(
      'bez sieci: pyta; Anuluj nic nie kasuje, „tylko z telefonu" kasuje',
      (tester) async {
    backend((_) async => throw http.ClientException('brak zasięgu'));
    await _openProfile(tester);
    await _confirmDelete(tester);

    expect(_inDialog('No connection'), findsOneWidget);
    expect(_inDialog('only by e-mail'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await _pumpFor(tester, 6);

    var prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_profile_v1'), isNotNull);
    expect(prefs.getString('fitter_device_id'), _deviceId,
        reason:
            'bez identyfikatora nie dałoby się ponowić usunięcia z serwera');
    expect(find.byType(ProfileScreen), findsOneWidget);

    await _confirmDelete(tester);
    await tester.tap(find.text('Delete from device only'));
    await _pumpFor(tester, 12);

    prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_profile_v1'), isNull);
    expect(find.byType(RootGate), findsOneWidget);
    expect(_inDialog('The server did not confirm deletion'), findsOneWidget);
  });

  testWidgets(
      'kasuje też zgodę skanera, historię asystenta i ukryte zgłoszenia',
      (tester) async {
    // Po „Usuń moje dane" skaner dalej wysyłał zdjęcia bez pytania o zgodę,
    // a historia asystenta (treść operacji) zostawała na telefonie.
    SharedPreferences.setMockInitialValues({
      'user_profile_v1':
          jsonEncode({'firstName': 'Marek', 'lastName': 'Kowalczyk'}),
      'fitter_device_id': _deviceId,
      'fitter_install_secret': _secret,
      ScanConsent.prefsKey: jsonEncode({
        'version': kLegalVersion,
        'acceptedAt': '2026-09-25T08:00:00.000',
      }),
      'assistant_history_v1': jsonEncode([
        {
          'id': 'h1',
          'kind': 'save_weld_parameter',
          'summary': 'TIG · SS · t 2 mm · 60 A',
          'recordId': 'r1',
          'at': 1790000000000,
          'byVoice': true,
          'undone': false,
        }
      ]),
      ReportedMessages.prefsKey: jsonEncode([11, 12]),
    });
    UserProfileService.instance.resetForTest();
    LegalConsent.instance.resetForTest();
    BlockedUsers.instance.resetForTest();
    PremiumService.instance.resetForTest();
    ScanConsent.resetForTest();

    ReportedMessages.instance.resetForTest();
    // Stan w pamięci jak po użyciu skanera i asystenta w tej sesji.
    await ScanConsent.load();

    await ReportedMessages.instance.load();
    expect(ScanConsent.isAccepted, isTrue);
    expect((await SharedPreferences.getInstance()).getString('assistant_history_v1'), isNotNull);
    expect(ReportedMessages.instance.isReported(11), isTrue);

    backend((_) async => _json(200, {
          'ok': true,
          'deleted': {'chat_messages': 0},
          'premium_retained': false,
        }));
    await _openProfile(tester);
    await tester.tap(find.text('Delete my data'));
    await _pumpFor(tester, 6);
    // Okno mówi wprost, że te zgody i historia też znikną.
    expect(_inDialog('scanner'), findsOneWidget);
    expect(_inDialog('assistant history'), findsOneWidget);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
    await _pumpFor(tester, 12);

    expect(ScanConsent.isAccepted, isFalse,
        reason: 'skaner nie może wysyłać zdjęć bez nowej zgody');
    expect(ReportedMessages.instance.isReported(11), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(ScanConsent.prefsKey), isNull);
    expect(prefs.getString('assistant_history_v1'), isNull);
    expect(prefs.getString(ReportedMessages.prefsKey), isNull);

    // Świeży odczyt z dysku też nie odtwarza zgody.
    ScanConsent.resetForTest();
    await ScanConsent.load();
    expect(ScanConsent.isAccepted, isFalse);

    expect(_inDialog('scanner consent'), findsOneWidget);
  });

  testWidgets(
      'instalacja bez kontaktu z serwerem: bez sieci nie straszy, '
      '„nie było czego usuwać"', (tester) async {
    // Monter liczył tylko kolana — nigdy nie był na czacie, w skanerze ani w
    // asystencie. Start aplikacji nie tworzy już identyfikatora, więc nie ma
    // czego szukać na serwerze i nic nie wychodzi z telefonu.
    SharedPreferences.setMockInitialValues({
      'user_profile_v1':
          jsonEncode({'firstName': 'Marek', 'lastName': 'Kowalczyk'}),
    });
    UserProfileService.instance.resetForTest();
    LegalConsent.instance.resetForTest();
    BlockedUsers.instance.resetForTest();
    PremiumService.instance.resetForTest();
    await PremiumService.instance.init(); // jak main.dart przy starcie

    backend((_) async => throw http.ClientException('brak zasięgu'));
    await _openProfile(tester);
    await _confirmDelete(tester);

    expect(requests, isEmpty,
        reason: 'pierwszym kontaktem nie może być DELETE');
    expect(_inDialog('No connection'), findsNothing);
    expect(_inDialog('Data deleted'), findsOneWidget);
    expect(_inDialog('No server deletion request was sent'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_profile_v1'), isNull);
    expect(prefs.getString('fitter_device_id'), isNull);
  });

  testWidgets('429: „spróbuj później" i nic nie znika', (tester) async {
    backend((_) async => _json(429, {
          'error': {'code': 'RATE_LIMITED', 'message': 'Za dużo żądań'}
        }));
    await _openProfile(tester);
    await _confirmDelete(tester);

    expect(
      find.descendant(
          of: find.byType(AlertDialog), matching: find.text('Try again later')),
      findsOneWidget,
    );
    expect(_inDialog('Nothing was deleted on this device'), findsOneWidget);
    await tester.tap(find.text('Got it'));
    await _pumpFor(tester, 4);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('user_profile_v1'), isNotNull);
    expect(prefs.getString('fitter_device_id'), _deviceId);
    expect(find.byType(ProfileScreen), findsOneWidget);
  });
}
