import 'dart:async';
import 'package:cut_list_app/services/jobs_service.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/config/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import '../support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useGuestAccount();
  final headers = {
    kDeviceIdHeader: 'test-device',
    kInstallSecretHeader: 'x' * 43
  };
  final listing = <String, dynamic>{
    'id': 'demo',
    'title': 'Monter',
    'description': 'Montaż prefabrykatów',
    'location': 'Łódź',
    'company': 'Test',
    'is_paid': 1,
    'created_at': '2026-02-01T10:00:00.000Z',
    'expires_at': '2099-01-01T00:00:00.000Z',
    'contact_phone': '555-test',
    'rate': '30 EUR',
    'requirements_csv': 'TIG, 141'
  };
  test('disabled board does not contact the server or read credentials',
      () async {
    expect(kJobsEnabled, isFalse);
    var calls = 0;
    ApiClient.instance.debugSetClient(MockClient((_) async {
      calls++;
      throw StateError('unexpected HTTP');
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    expect(await JobsService.instance.listPublic(), isEmpty);
    expect(await JobsService.instance.listMine(), isEmpty);
    expect(calls, 0);
  });
  test('location, bounds, no private headers, no expired or draft contact',
      () async {
    final reader = JobReader((path, {query, headers}) async {
      expect(path, '/api/fitter/jobs');
      expect(query, {'location': 'Łódź', 'limit': '100'});
      expect(headers, isNull);
      return {
        'listings': [
          listing,
          {...listing, 'id': 'draft', 'is_paid': 0},
          for (final x in [null, 'n/a', '2020-01-01T00:00:00Z', -1])
            {...listing, 'id': 'old', 'expires_at': x}
        ]
      };
    }, () async => throw StateError('unexpected credentials'));
    final one =
        (await reader.listPublic(locationLike: ' Łódź ', limit: 999)).single;
    expect(one.id, 'demo');
    expect(one.requirements, ['TIG', '141']);
    expect(one.contactPhone, '555-test');
    expect(one.createdAt, DateTime.utc(2026, 2, 1, 10).millisecondsSinceEpoch);
    await expectLater(
        reader.listPublic(locationLike: 'X' * 121), throwsFormatException);
  });
  test('status-only on shared installation, identity never goes in query',
      () async {
    final reader = JobReader((path, {query, headers}) async {
      expect(path, '/api/fitter/jobs/mine');
      expect(query, isNull);
      expect(headers![kDeviceIdHeader], 'test-device');
      expect(headers[kInstallSecretHeader], 'x' * 43);
      return {
        'listings': [
          listing,
          {'id': 'draft', 'is_paid': 0, 'expires_at': null}
        ]
      };
    }, () async => headers);
    final statuses = await reader.listMine();
    expect(statuses.first, (
      id: 'demo',
      isPaid: true,
      expiresAt: DateTime.utc(2099).millisecondsSinceEpoch
    ));
    expect(statuses.last, (id: 'draft', isPaid: false, expiresAt: null));
    expect(statuses.toString(), isNot(contains('555-test')));
  });
  test('discard reply after account switch, also when auth still pending',
      () async {
    for (final before in [true, false]) {
      await seedGuestAccount();
      var sent = false;
      final reader = JobReader((path, {query, headers}) async {
        sent = true;
        await seedGuestAccount();
        return {
          'listings': [listing]
        };
      }, () async {
        if (before) await seedGuestAccount();
        return headers;
      });
      await expectLater(reader.listMine(), throwsA(isA<AccountException>()));
      expect(sent, !before);
    }
  });
  test(
      'missing credentials, malformed data and offline are not a successful empty list',
      () async {
    final reader =
        JobReader((path, {query, headers}) async => {}, () async => {});
    await expectLater(reader.listMine(), throwsStateError);
    await expectLater(reader.listPublic(), throwsFormatException);
    final offline = JobReader(
        (path, {query, headers}) async => throw TimeoutException('offline'),
        () async => headers);
    await expectLater(offline.listMine(), throwsA(isA<TimeoutException>()));
    await expectLater(offline.listPublic(), throwsA(isA<TimeoutException>()));
  });
}
