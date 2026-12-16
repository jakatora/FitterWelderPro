import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/feedback/report_photo_cache.dart';

import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/feedback/feedback_signal.dart';
import 'package:cut_list_app/feedback/feedback_store.dart';
import 'package:cut_list_app/feedback/feedback_uploader.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/product_feedback_screen.dart';
import 'package:cut_list_app/screens/scan_review_screen.dart';
import 'package:cut_list_app/services/iso_scanner_ai.dart';
import 'package:cut_list_app/widgets/workshop_app_bar.dart';
import 'package:cut_list_app/services/account_cleanup.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/test_account.dart';
import 'feedback_test_utils.dart';

class FaultyReportStorage extends FlutterSecureStorage {
  static const ownerKey = 'railway_account_local_owner_v1';
  bool failRead = false;
  bool omitWrite = false;
  bool failWrite = false;
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (key == ownerKey && failRead) throw StateError('Storage offline');
    return super.read(key: key);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (key == ownerKey && value != null && value.contains('receiptBinding')) {
      if (failWrite) throw StateError('Write failed');
      if (omitWrite) return;
    }
    await super.write(key: key, value: value);
  }
}

void main() {
  useGuestAccount();
  final store = FeedbackStore.instance;
  final uploader = FeedbackUploader.instance;
  late AccountService account;
  var user = 'A';
  Future<void> start() async {
    seedFeedback();
    user = 'A';
    account =
        AccountService.forTesting(MockClient((request) async => http.Response(
            jsonEncode({
              'token': 'local-$user',
              'account': {
                'id': user,
                'displayName': 'User $user',
                'role': 'user'
              }
            }),
            200)));
    AccountService.instance = account;
    await account.load();
  }

  Future<void> login(String id) async {
    user = id;
    await account.signIn('$id@example.invalid', 'test-only');
  }

  FeedbackSignal report(String text) => FeedbackSignal.create(
      id: uid(9),
      kind: FeedbackKind.explicit,
      tool: 'home.problem',
      text: text);

  test('guest, A and B have separate private reports, even with identical IDs',
      () async {
    await start();
    expect(await store.add(report('Guest')), isTrue);
    await login('A');
    expect(await store.list(), isEmpty);
    await store.add(report('A'));
    await store.markBlocked([uid(9)]);
    final erase = await prepareAccountCleanup();
    await account.signOut();
    expect((await store.list()).single.text, 'Guest');
    await login('B');
    expect(await store.blockedIds(), isEmpty);
    expect(await store.list(), isEmpty);
    await store.add(report('B'));
    await erase();
    expect((await store.list()).single.text, 'B');
    await account.signOut();
    await login('A');
    expect(await store.list(), isEmpty);
    await account.signOut();
    expect((await store.list()).single.text, 'Guest');
  });

  test(
      'legacy guest ID and consent stay with guest, each account has its own IDs',
      () async {
    await start();
    const legacy = 'legacy_guest_0123456789abcdef';
    final consent = FeedbackConsent.instance;
    seedFeedback({
      FeedbackConsent.installIdKey: legacy,
      FeedbackStore.prefsKey: queueJson([report('Old guest report')])
    });
    await consent.grant();
    await login('A');
    expect(await consent.isGranted(), isFalse);
    expect(await consent.storedInstallId(), isNull);
    final a = await consent.installId();
    expect(a, isNot(legacy));
    await account.signOut();
    expect(await consent.storedInstallId(), legacy);
    expect(await consent.isGranted(), isTrue);
    expect((await store.list()).single.text, 'Old guest report');
    await login('B');
    final b = await consent.installId();
    expect(b, isNot(anyOf(a, legacy)));
    await account.signOut();
    await login('A');
    expect(await consent.installId(), a);
  });

  test(
      'delayed remote deletion of A leaves the queue, consent and ID of B unchanged',
      () async {
    await start();
    final consent = FeedbackConsent.instance;
    await login('A');
    await store.add(report('A'));
    final a = await consent.installId();
    final started = Completer<String>();
    final reply = Completer<bool>();
    final operation = uploader.eraseAll(deleteOnServer: (id) {
      started.complete(id);
      return reply.future;
    });
    expect(await started.future, a);
    await account.signOut();
    await login('B');
    await store.add(report('B'));
    final b = await consent.installId();
    await consent.grant();
    reply.complete(true);
    expect(await operation, FeedbackEraseResult.erased);
    expect((await store.list()).single.text, 'B');
    expect(await consent.storedInstallId(), b);
    expect(await consent.isGranted(), isTrue);
    await account.signOut();
    await login('A');
    expect(await consent.storedInstallId(), isNull);
    expect(await store.list(), isEmpty);
  });

  test('late confirmation cannot remove another account’s report', () async {
    await start();
    await login('A');
    await store.add(report('A'));
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final send = uploader.sendExplicit(uid(9), client: MockClient((_) {
      started.complete();
      return response.future;
    }));
    await started.future;
    await account.signOut();
    await login('B');
    await store.add(report('B'));
    response.complete(http.Response('{"accepted":1,"duplicates":0}', 200));
    expect((await send).sent, 0);
    expect((await store.list()).single.text, 'B');
    await account.signOut();
    await login('A');
    expect((await store.list()).single.text, 'A');
  });

  for (final change in [false, true]) {
    test(
        'account erasure waits for an upload and freezes its owner, switch=$change',
        () async {
      seedFeedback();
      final calls = <http.Request>[];
      account = AccountService.forTesting(MockClient((request) async {
        if (request.method == 'DELETE') {
          calls.add(request);
          return http.Response('{"ok":true,"feedbackErased":true}', 200);
        }
        final name = user;
        return http.Response(
            jsonEncode({
              'token': 'local-$name',
              'account': {
                'id': name,
                'displayName': 'User $name',
                'role': 'user'
              }
            }),
            200);
      }));
      AccountService.instance = account;
      await account.load();
      await login('A');
      final consent = FeedbackConsent.instance;
      await consent.grant();
      final a = await consent.installId();
      await store.add(report('A'));
      final started = Completer<void>();
      final upload = Completer<http.Response>();
      final send = uploader.sendExplicit(uid(9), client: MockClient((_) {
        started.complete();
        return upload.future;
      }));
      await started.future;
      final deletion = deleteAccountWithReports(
          account, 'private-test', account.sessionRevision);
      final done = change
          ? expectLater(deletion, throwsA(isA<AccountException>()))
          : deletion;
      await Future<void>.delayed(Duration.zero);
      expect(calls, isEmpty);
      expect((await uploader.flush()).status, UploadStatus.erasing);
      if (change) {
        await account.signOut();
        await login('B');
        await store.add(report('B'));
      }
      upload.complete(http.Response('{}', 503));
      await send;
      await done;
      if (change) {
        expect(calls, isEmpty);
        expect(account.account!['id'], 'B');
        expect((await store.list()).single.text, 'B');
        await account.signOut();
      } else {
        expect(calls.single.headers['X-Feedback-Id'], a);
        expect(account.account, isNull);
      }
      await login('A');
      expect(await consent.storedInstallId(), change ? a : null);
      expect(await consent.isGranted(), change);
      expect((await store.list()).length, change ? 1 : 0);
    });
  }

  test(
      'without proof no cleanup, missing confirmation cannot turn into a second DELETE',
      () async {
    seedFeedback();
    final calls = <http.Request>[];
    account = AccountService.forTesting(MockClient((request) async {
      if (request.url.path.endsWith('/login')) {
        return http.Response(
            '{"token":"test","account":{"id":"A","role":"user"}}', 200);
      }
      calls.add(request);
      return http.Response('{"ok":true}', 200);
    }));
    AccountService.instance = account;
    await account.load();
    await login('A');
    await store.add(report('keep this'));
    final id = await FeedbackConsent.instance.installId();
    await expectLater(
        deleteAccountWithReports(account, 'test', account.sessionRevision),
        throwsA(isA<AccountException>()));
    expect(calls.map((r) => r.method), ['DELETE', 'GET']);
    expect(calls.last.body, isEmpty);
    expect(calls.last.headers['X-Feedback-Id'], id);
    expect(account.account!['id'], 'A');
    expect((await store.list()).single.text, 'keep this');
    expect(await FeedbackConsent.instance.storedInstallId(), id);
  });

  for (final broken in ['too-short', 17]) {
    test('invalid stored report ID $broken blocks deletion without replacement',
        () async {
      seedFeedback();
      var calls = 0;
      account = AccountService.forTesting(MockClient((request) async {
        if (!request.url.path.endsWith('/login')) calls++;
        return http.Response('{"token":"test","account":{"id":"A"}}', 200);
      }));
      AccountService.instance = account;
      await login('A');
      final prefs = await SharedPreferences.getInstance();
      const key = '${FeedbackConsent.installIdKey}.owner.account%3AA';
      if (broken is String) {
        await prefs.setString(key, broken);
      } else {
        await prefs.setInt(key, broken as int);
      }
      await store.add(report('A'));
      await expectLater(
          deleteAccountWithReports(account, 'private', account.sessionRevision),
          throwsA(isA<AccountException>()));
      expect(calls, 0);
      expect(account.account!['id'], 'A');
      expect(prefs.get(key), broken);
      expect((await store.list()).single.text, 'A');
    });
  }

  for (final fault in ['read', 'write', 'silent']) {
    test('no DELETE until receipt marker is durable: $fault', () async {
      seedFeedback();
      var requests = 0;
      final storage = FaultyReportStorage();
      final client = MockClient((r) async {
        if (r.url.path.endsWith('/login')) {
          return http.Response('{"token":"qa","account":{"id":"A"}}', 200);
        }
        requests++;
        return http.Response('{"ok":true,"feedbackErased":true}', 200);
      });
      account = AccountService.forTesting(client, storage: storage);
      AccountService.instance = account;
      await account.load();
      await login('A');
      await store.add(report('A'));
      final id = await FeedbackConsent.instance.installId();
      storage.failRead = fault == 'read';
      storage.failWrite = fault == 'write';
      storage.omitWrite = fault == 'silent';
      await expectLater(
          deleteAccountWithReports(
              account, 'password', account.sessionRevision),
          throwsA(isA<AccountException>()));
      expect(requests, 0);
      expect(account.account!['id'], 'A');
      expect((await store.list()).single.text, 'A');
      expect(await FeedbackConsent.instance.storedInstallId(), id);
      storage.failRead = storage.failWrite = storage.omitWrite = false;
      await deleteAccountWithReports(
          account, 'password', account.sessionRevision);
      expect(requests, 1);
      expect(account.account, isNull);
      await login('A');
      expect(await store.list(), isEmpty);
      expect(await FeedbackConsent.instance.storedInstallId(), isNull);
    });
  }

  test(
      'a different token in system storage prevents deletion and survives the attempt',
      () async {
    seedFeedback();
    final storage = FaultyReportStorage();
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response('{"token":"qa","account":{"id":"A"}}', 200);
    });
    account = AccountService.forTesting(client, storage: storage);
    AccountService.instance = account;
    await account.load();
    await login('A');
    await store.add(report('A'));
    await storage.write(key: 'railway_account_session_v1', value: 'qa-B');
    await storage.write(
        key: FaultyReportStorage.ownerKey, value: 'other-owner');
    await expectLater(
        deleteAccountWithReports(account, 'password', account.sessionRevision),
        throwsA(isA<AccountException>().having(
            (e) => e.forLanguage(english: true),
            'session',
            contains('Sign in again'))));
    expect(calls, 1);
    expect(
        await storage.read(key: FaultyReportStorage.ownerKey), 'other-owner');
    expect(await storage.read(key: 'railway_account_session_v1'), 'qa-B');
    expect((await store.list()).single.text, 'A');
  });

  test(
      'a failed owner read on cold start cannot lose a successful deletion receipt',
      () async {
    seedFeedback();
    final storage = FaultyReportStorage();
    var deletes = 0, checks = 0, profiles = 0;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('/login')) {
        return http.Response('{"token":"qa","account":{"id":"A"}}', 200);
      }
      if (r.method == 'DELETE') {
        deletes++;
        throw http.ClientException('Lost');
      }
      if (r.url.path.endsWith('/deletion-receipt')) {
        if (++checks == 1) throw http.ClientException('Lost');
        return http.Response('{"ok":true,"feedbackErased":true}', 200);
      }
      profiles++;
      return http.Response('{}', 401);
    });
    void restart() {
      account = AccountService.forTesting(client, storage: storage);
      AccountService.instance = account;
    }

    restart();
    await account.load();
    await store.add(report('Guest'));
    await login('A');
    await store.add(report('A'));
    await FeedbackConsent.instance.installId();
    await expectLater(
        deleteAccountWithReports(account, 'password', account.sessionRevision),
        throwsA(isA<AccountException>()));
    restart();
    storage.failRead = true;
    await expectLater(account.load(), throwsA(isA<AccountException>()));
    expect((deletes, checks, profiles), (1, 1, 0));
    storage.failRead = false;
    await account.load().timeout(const Duration(seconds: 3));
    expect((deletes, checks, profiles), (1, 2, 0));
    expect(account.account, isNull);
    expect((await store.list()).single.text, 'Guest');
    await login('A');
    expect(await store.list(), isEmpty);
    expect(await FeedbackConsent.instance.storedInstallId(), isNull);
  });

  for (final mode in [
    'guest',
    'switch',
    'recovered',
    'changed',
    'multiple',
    'before-logout',
    'damaged',
    'after-first-file',
    'lost-marker',
    'backup-only',
    'partial'
  ]) {
    test(
        'resume interrupted private photo cleanup without server traffic: $mode',
        () async {
      seedFeedback();
      final dir = await Directory.systemTemp.createTemp('fw-private-retry');
      ReportPhotoCache.testDirectory = dir;
      addTearDown(() async {
        ReportPhotoCache.testDirectory = null;
        await dir.delete(recursive: true);
      });
      final photo = Uint8List.fromList([255, 216, 1, 2, 255, 217]);
      int files() => dir.listSync(recursive: true).whereType<File>().length;
      final consent = FeedbackConsent.instance;
      const storage = FlutterSecureStorage();
      var deletes = 0, checks = 0, profiles = 0;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/login')) {
          return http.Response(
              '{"token":"qa-token-$user","account":{"id":"$user"}}', 200);
        }
        if (req.method == 'DELETE') {
          deletes++;
          if (mode == 'recovered') throw http.ClientException('Lost');
        } else if (req.url.path.endsWith('/deletion-receipt')) {
          if (++checks == 1) throw http.ClientException('Lost');
        } else {
          profiles++;
          return http.Response('{"account":{"id":"$user"}}', 200);
        }
        return http.Response('{"ok":true,"feedbackErased":true}', 200);
      });
      Future<void> restart() async {
        account = AccountService.forTesting(client);
        AccountService.instance = account;
        await account.load().timeout(const Duration(seconds: 3));
      }

      await restart();
      expect(await store.add(report('Guest'), approvedPhoto: photo), isTrue);
      await login('A');
      final id = await consent.installId();
      await consent.grant();
      expect(await store.add(report('A'), approvedPhoto: photo), isTrue);
      final twoPhotos = const {'after-first-file', 'lost-marker', 'backup-only'}
          .contains(mode);
      final originalOwner = await LocalRecordOwner.capture();
      if (twoPhotos) {
        final second = FeedbackSignal.create(
            id: uid(10),
            kind: FeedbackKind.explicit,
            tool: 'home.problem',
            text: 'Second private attachment');
        expect(await store.add(second, approvedPhoto: photo), isTrue);
      }
      expect(files(), twoPhotos ? 3 : 2);
      // path_provider is unavailable on the simulated first launch.
      ReportPhotoCache.testDirectory = null;
      await expectLater(
          deleteAccountWithReports(
              account, 'password', account.sessionRevision),
          throwsA(isA<AccountException>()));
      if (mode == 'recovered') await restart();
      expect(account.account, isNull);
      expect(files(), twoPhotos ? 3 : 2);
      expect(await storage.read(key: 'railway_account_session_v1'), isNull);
      expect(await storage.read(key: FaultyReportStorage.ownerKey), isNull);
      final prefs = await SharedPreferences.getInstance();
      const key = '${FeedbackConsent.installIdKey}.owner.account%3AA';
      expect(prefs.getString(key), id);
      const journal = 'railway_confirmed_cleanup_v1';
      final saved = (await storage.read(key: journal))!;
      for (final sensitive in [id, 'qa-token-A', 'password', uid(9)]) {
        expect(saved, isNot(contains(sensitive)));
      }
      if (mode == 'changed') {
        await prefs.setString(key, FeedbackConsent.generateInstallId());
      }
      if (mode == 'before-logout') {
        await storage.write(
            key: 'railway_account_session_v1', value: 'qa-token-A');
        await storage.write(
            key: FaultyReportStorage.ownerKey,
            value: '{"id":"A","token":"qa-token-A"}');
      }
      if (mode == 'damaged') {
        final rows = jsonDecode(saved);
        rows.first['checksum'] = 'truncated';
        await storage.write(key: journal, value: jsonEncode(rows));
      }
      if (mode == 'partial') await prefs.remove(key);
      ReportPhotoCache.testDirectory = dir;
      if (twoPhotos) {
        // Simulate termination mid-directory, leaving the other file and
        // a guest's photo with the exact same ID as the first one.
        await ReportPhotoCache.remove(originalOwner, uid(9));
        expect(files(), 2);
        if (mode != 'after-first-file') {
          const suffix = '.owner.account%3AA';
          expect(await prefs.remove('feedback_photo_cache_v1$suffix'), isTrue);
          if (mode == 'backup-only') {
            const queue = '${FeedbackStore.prefsKey}$suffix';
            final raw = prefs.getString(queue)!;
            await prefs.setString('${FeedbackStore.corruptKey}$suffix',
                raw.substring(0, raw.length - 1));
            await prefs.remove(queue);
          }
          // No cache access yet. Keep the cleanup pending on this restart.
          ReportPhotoCache.testDirectory = null;
          await restart();
          expect(await storage.read(key: journal), isNotNull);
          expect(files(), 2);
          ReportPhotoCache.testDirectory = dir;
        }
      }
      if (mode == 'switch' || mode == 'multiple') {
        await login('B');
        await consent.installId();
        await store.add(report('B'), approvedPhoto: photo);
        if (mode == 'multiple') {
          ReportPhotoCache.testDirectory = null;
          await expectLater(
              deleteAccountWithReports(
                  account, 'password', account.sessionRevision),
              throwsA(isA<AccountException>()));
          ReportPhotoCache.testDirectory = dir;
        }
      }
      await restart();
      expect(deletes, mode == 'multiple' ? 2 : 1);
      expect(checks, mode == 'recovered' ? 2 : 0);
      expect(profiles, mode == 'switch' ? 1 : 0);
      if (mode == 'switch') {
        expect(account.account!['id'], 'B');
        expect((await store.list()).single.text, 'B');
        expect((await store.photoFor((await store.list()).single))?.bytes,
            isNotNull);
        await account.forgetSession();
      }
      expect((await store.list()).single.text, 'Guest');
      if (mode == 'damaged') {
        expect(files(), 2);
        await storage.write(key: journal, value: saved);
        await restart();
      }
      expect(await storage.read(key: journal), isNull);
      expect(await storage.read(key: 'railway_account_session_v1'), isNull);
      expect(files(), mode == 'changed' || mode == 'switch' ? 2 : 1);
      expect((await store.photoFor((await store.list()).single))?.bytes, photo);
      await login('A');
      if (mode == 'changed') {
        expect((await store.list()).single.text, 'A');
        expect(await consent.storedInstallId(), isNot(id));
      } else {
        expect(await store.list(), isEmpty);
        expect(await consent.storedInstallId(), isNull);
        expect(await consent.isGranted(), isFalse);
      }
    });
  }

  for (final mode in [
    'offline',
    'missing',
    'changed',
    'invalid',
    'switched',
    'changed-in-flight',
    'expired',
    'partial',
    'no-id'
  ]) {
    test('lost deletion replies on cold start with $mode', () async {
      seedFeedback();
      final consent = FeedbackConsent.instance;
      final calls = <http.Request>[];
      final receiptStarted = Completer<void>();
      final receiptRelease = Completer<void>();
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/login')) {
          return http.Response(
              '{"token":"t-$user","account":{"id":"$user"}}', 200);
        }
        calls.add(req);
        if (req.method == 'DELETE') {
          final cached = await const FlutterSecureStorage()
              .read(key: 'railway_account_local_owner_v1');
          expect(jsonDecode(cached!)['receiptBinding'], isA<String>());
          expect(cached, isNot(contains('password')));
          throw http.ClientException('Lost');
        }
        if (calls.length == 2) throw http.ClientException('Lost');
        if (req.url.path.endsWith('/deletion-receipt')) {
          if (mode == 'switched' || mode == 'changed-in-flight') {
            receiptStarted.complete();
            await receiptRelease.future;
          }
          if (mode == 'offline' && calls.length == 3) {
            throw http.ClientException('No connection');
          }
          if (mode == 'missing') return http.Response('{}', 404);
          if (mode == 'partial' || mode == 'no-id') {
            return http.Response('{"ok":true}', 200);
          }
          return http.Response('{"ok":true,"feedbackErased":true}', 200);
        }
        return http.Response('{"account":{"id":"A"}}', 200);
      });
      void restart() {
        account = AccountService.forTesting(client);
        AccountService.instance = account;
      }

      restart();
      await account.load();
      await store.add(report('guest'));
      await login('B');
      await store.add(report('B'));
      await login('A');
      await store.add(report('A'));
      final id = mode == 'no-id' ? null : await consent.installId();
      await expectLater(
          deleteAccountWithReports(
              account, 'password', account.sessionRevision),
          throwsA(isA<AccountException>()));
      final prefs = await SharedPreferences.getInstance();
      const key = '${FeedbackConsent.installIdKey}.owner.account%3AA';
      if (mode == 'changed' || mode == 'invalid') {
        await prefs.setString(
            key, mode == 'invalid' ? 'x' : 'different_identifier_112233');
      }
      if (mode == 'expired') {
        const storage = FlutterSecureStorage();
        const key = 'railway_account_local_owner_v1';
        final json = jsonDecode((await storage.read(key: key))!);
        json['deletionAt'] = DateTime.now()
            .subtract(const Duration(hours: 25))
            .millisecondsSinceEpoch;
        await storage.write(key: key, value: jsonEncode(json));
      }
      restart();
      final load = account.load();
      if (mode == 'switched' || mode == 'changed-in-flight') {
        await receiptStarted.future.timeout(const Duration(seconds: 2));
        if (mode == 'switched') {
          await login('B');
        } else {
          await prefs.setString(key, 'replacement_identifier_112233');
        }
        receiptRelease.complete();
      }
      await load.timeout(const Duration(seconds: 3));
      if (mode == 'offline') {
        expect(account.needsIdentityRefresh, isTrue);
        expect(calls, hasLength(3));
        await account.refreshIdentity();
      }
      final receipts =
          calls.where((r) => r.url.path.endsWith('/deletion-receipt'));
      expect(calls.where((r) => r.method == 'DELETE'), hasLength(1));
      expect(
          receipts,
          hasLength(switch (mode) {
            'offline' => 3,
            'changed' || 'expired' || 'invalid' => 1,
            _ => 2,
          }));
      for (final r in receipts) {
        expect(r.headers['Authorization'], 'Bearer t-A');
        expect(r.headers['X-Feedback-Id'], id);
        expect(r.body, isEmpty);
        expect(r.method, 'GET');
      }
      if (mode == 'switched') {
        expect(account.account!['id'], 'B');
        expect((await store.list()).single.text, 'B');
      } else if (mode == 'offline' || mode == 'no-id') {
        expect(account.needsIdentityRefresh, isFalse);
        expect(account.account, isNull);
        expect((await store.list()).single.text, 'guest');
        await login('A');
        expect(await store.list(), isEmpty);
      } else {
        expect((await store.list()).single.text, 'A');
        if (mode == 'changed-in-flight') {
          expect(
              await consent.storedInstallId(), 'replacement_identifier_112233');
        }
        if (mode != 'partial') expect(account.account!['id'], 'A');
        if (mode == 'missing') {
          restart();
          await account.load();
          expect(receipts, hasLength(2));
          expect((await store.list()).single.text, 'A');
        }
      }
    });
  }

  test('no report ID needed for a new account and guest reports stay separate',
      () async {
    seedFeedback();
    final calls = <http.Request>[];
    account = AccountService.forTesting(MockClient((request) async {
      if (request.url.path.endsWith('/login')) {
        return http.Response(
            '{"token":"test","account":{"id":"A","role":"user"}}', 200);
      }
      calls.add(request);
      return http.Response('{"ok":true}', 200);
    }));
    AccountService.instance = account;
    await account.load();
    final guestId = await FeedbackConsent.instance.installId();
    await store.add(report('Guest only'));
    await login('A');
    expect(await FeedbackConsent.instance.storedInstallId(), isNull);
    await deleteAccountWithReports(
        account, 'private-test', account.sessionRevision);
    expect(account.account, isNull);
    expect(calls.single.headers.containsKey('X-Feedback-Id'), isFalse);
    expect(jsonDecode(calls.single.body), {'password': 'private-test'});
    expect(await FeedbackConsent.instance.storedInstallId(), guestId);
    expect((await store.list()).single.text, 'Guest only');
  });

  test('legacy diagnostic consent never retries a private report', () async {
    await start();
    await FeedbackConsent.instance.grant();
    await store.add(report('Only on request'));
    await store.add(sig(2));
    final requests = <String>[];
    final result = await uploader.flush(client: MockClient((r) async {
      requests.add(r.body);
      return http.Response('{"accepted":1,"duplicates":0}', 200);
    }));
    expect(result.sent, 1);
    expect(requests.single, isNot(contains('Only on request')));
    expect((await store.list()).single.text, 'Only on request');
  });

  testWidgets('logout closes the open private report and clears the draft',
      (t) async {
    await start();
    await login('A');
    await store.add(report('Private queue A'));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: const MaterialApp(home: ProductFeedbackScreen())));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), 'Draft A');
    await t.pumpAndSettle();
    final pending = find.text('Private queue A');
    await t.ensureVisible(pending);
    await t.pumpAndSettle();
    await t.tap(pending);
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await account.signOut();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Private queue A'), findsNothing);
    expect(find.text('Draft A'), findsNothing);
    expect(find.byType(TextFormField), findsNothing);
  });

  testWidgets('parameters require selection and confirmation, no project data',
      (t) async {
    await start();
    var submissions = 0;
    await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.en),
      child: MaterialApp(
          home: ProductFeedbackScreen(
        module: (id: 'iso_scanner', name: 'ISO scanner'),
        initialProblem: true,
        parameters: const ['OD 114.3 mm', 'Gap 2 mm', 'Total CUT 1196.0 mm'],
        sendReport: (id) async {
          submissions++;
          return const UploadOutcome(status: UploadStatus.offline);
        },
      )),
    ));
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Finder key(String s) => find.byKey(Key(s));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), 'Check this length.');
    await t.pumpAndSettle();
    await tap(key('report-details'));
    String preview() => t.widget<Text>(key('report-preview')).data!;
    expect(preview(), '[ISO scanner]\nCheck this length.');
    await tap(find.text('Gap 2 mm'));
    await t.enterText(key('report-param-0'), 'DN 100, a@example.com');
    await t.pumpAndSettle();
    expect(preview(), contains('DN 100, ***'));
    expect(preview(), contains('Gap 2 mm'));
    expect(preview(), isNot(contains('114.3')));
    await t.enterText(key('report-param-2'), 'x' * 500);
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(key('report-apply')).onPressed, isNull);
    await t.enterText(key('report-param-2'), '1196 mm');
    await t.pumpAndSettle();
    final expected = preview();
    await tap(key('report-apply'));
    expect(submissions, 0);
    expect(await store.list(), isEmpty);
    await tap(find.text('Send privately'));
    expect((await store.list()).single.text, expected);
    expect(submissions, 1);
    await tap(find.byTooltip('Retry'));
    expect(submissions, 2);
    expect((await store.list()).single.text, expected);
    await tap(find.text(expected));
    await tap(find.text('Remove from queue'));
    expect(await store.list(), isEmpty);
  });

  testWidgets('ISO offers only optional numeric report values, not identifiers',
      (t) async {
    await start();
    List<String>? options;
    final scan = AiScanResult(
        sizeNotation: 'DN',
        titleBlock: AiTitleBlock(
            lineNumber: 'DN100-PRIVATE-ID',
            material: 'A312 TP304L',
            schedule: '10S'),
        segments: [
          AiSegment(
              id: 's1',
              dimensionMm: 1500,
              rawDimension: '1500',
              confidence: AiConfidence.high)
        ]);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: ToolFeedbackScope(
            label: (_, id) => id == 'iso_scanner' ? 'ISO scanner' : null,
            open: (_, __, ___) => fail('No details offered'),
            openWithParameters: (_, id, name, values) => options = values,
            child: MaterialApp(
                home: ScanReviewScreen(
                    scan: scan, suggestedName: 'Private project name')))));
    await t.pumpAndSettle();
    expect(options, isNull);
    await t.tap(find.byKey(const Key('tool-feedback')));
    expect(options, [
      'OD 114.3 mm',
      'Wall 3.05 mm',
      'Gap 0 mm',
      'Ready runs 1/1',
      'Total CUT 1500.0 mm'
    ]);
    expect(await store.list(), isEmpty);
  });
}
