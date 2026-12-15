import 'dart:async';
import 'dart:convert';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/community_activity_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/community_push.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/firebase_messaging');
  const owner = 'community_push_owner_v1',
      pending = 'community_push_revoking_v1';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late final push = CommunityPush.instance;
  final calls = <String>[],
      requests = <bool>[],
      auto = <bool>[],
      tokens = <String>[];
  late SharedPreferences prefs;
  int permission = 1;
  bool offline = false, failDelete = false, failEnable = false;
  Completer<void>? waitPermission, entered;
  Future<void> prepare() async {
    setupFirebaseCoreMocks();
    SharedPreferences.setMockInitialValues({});
    PremiumService.instance.resetForTest();
    await seedSignedInAccount();
    prefs = await SharedPreferences.getInstance();
    calls.clear();
    requests.clear();
    auto.clear();
    tokens.clear();
    permission = 1;
    offline = failDelete = failEnable = false;
    waitPermission = entered = null;
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c.method);
      if (c.method == 'Messaging#requestPermission') {
        entered?.complete();
        await waitPermission?.future;
        return {'authorizationStatus': permission};
      }
      if (c.method == 'Messaging#getNotificationSettings') {
        return {'authorizationStatus': permission};
      }
      if (c.method == 'Messaging#setAutoInitEnabled') {
        auto.add(c.arguments['enabled'] as bool);
        return {'isAutoInitEnabled': auto.last};
      }
      if (c.method == 'Messaging#deleteToken' && failDelete) {
        throw PlatformException(code: 'offline');
      }
      if (c.method == 'Messaging#getToken') {
        return {'token': 'test-registration-local-token'};
      }
      return null;
    });
    ApiClient.instance.debugSetClient(MockClient((r) async {
      if (r.url.path.endsWith('/activity/settings')) {
        return http.Response('{"settings":{"like":false}}', 200);
      }
      expectSync(r.url.path, endsWith('/activity/device'));
      final body = jsonDecode(r.body);
      final active = body['enabled'] as bool;
      requests.add(active);
      if (active) tokens.add(body['token'] as String);
      if ((!active && offline) || (active && failEnable)) {
        return http.Response('{}', 503);
      }
      return http.Response(jsonEncode({'enabled': active}), 200);
    }));
    await push.restore();
  }

  tearDown(() {
    ApiClient.instance.debugSetClient(null);
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets(
      'refresh checks system consent again, logout stops delivery immediately',
      (t) async {
    await prepare();
    Future<void> refresh(String token) async {
      await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall('Messaging#onTokenRefresh', token)),
          (_) {});
      await t.pumpAndSettle();
    }

    await push.enable();
    await refresh('local-rotated-token-fixture');
    expect(tokens.last, 'local-rotated-token-fixture',
        reason: '$calls $requests ${push.enabled}');
    permission = 0;
    await refresh('revoked-token');
    expect(requests, [true, true, false]);
    expect(push.enabled, isFalse);
    permission = 1;
    await push.enable();
    await AccountService.instance.forgetSession();
    expect(push.enabled, isFalse);
    await refresh('do-not-register');
    await push.restore();
    expect(requests, [true, true, false, true]);
    expect(auto.last, isFalse);
    expect(prefs.getString(owner), isNull);
  });
  for (final value in [0, -1]) {
    testWidgets(
        'permission $value blocks new opt-in and cancels a previous grant',
        (t) async {
      await prepare();
      permission = value;
      expect(await push.enable(), isFalse);
      expect(requests, isEmpty);
      expect(auto, isEmpty);
      await prefs.setString(owner, 'test-account');
      await push.restore();
      expect(push.enabled, isFalse);
      expect(requests, [false]);
      expect(auto, [false]);
      expect(calls, contains('Messaging#deleteToken'));
      expect(calls, isNot(contains('Messaging#getToken')));
    });
  }
  testWidgets('withdrawal offline stays off and retries after reconnect',
      (t) async {
    await prepare();
    expect(await push.enable(), isTrue);
    expect(push.enabled, isTrue);
    expect(prefs.getString(owner), 'test-account');
    offline = true;
    await expectLater(push.disable(), throwsA(isA<ApiException>()));
    expect(push.enabled, isFalse);
    expect(push.pendingRemoval, isTrue);
    expect(prefs.getString(owner), isNull);
    expect(prefs.getString(pending), 'test-account');
    expect(auto, [true, false]);
    expect(calls, contains('Messaging#deleteToken'));
    offline = false;
    await push.restore();
    expect(push.pendingRemoval, isFalse);
    expect(requests, [true, false, false]);
    expect(prefs.getString(pending), isNull);
    await push.restore();
    expect(requests, [true, false, false]);
  });
  testWidgets('token deletion failure never skips API opt-out', (t) async {
    await prepare();
    permission = 2;
    expect(await push.enable(), isTrue);
    failDelete = true;
    await expectLater(push.disable(), throwsA(anything));
    expect(requests, [true, false]);
    expect(push.pendingRemoval, isTrue);
    failDelete = false;
    await push.disable();
    expect(push.pendingRemoval, isFalse);
    expect(requests, [true, false, false]);
  });
  testWidgets(
      'registration failure rolls back token, registration and auto-init',
      (t) async {
    await prepare();
    failEnable = true;
    await expectLater(push.enable(), throwsA(isA<ApiException>()));
    expect(auto, [true, false]);
    expect(requests, [true, false]);
    expect(push.enabled, isFalse);
    expect(prefs.getString(owner), isNull);
    expect(calls, contains('Messaging#deleteToken'));
  });
  testWidgets('queued consent does not apply to a new login', (t) async {
    await prepare();
    entered = Completer<void>();
    waitPermission = Completer<void>();
    final first = expectLater(push.enable(), throwsStateError);
    await entered!.future;
    final queued = expectLater(push.enable(), throwsStateError);
    await AccountService.instance.forgetSession();
    await seedSignedInAccount();
    waitPermission!.complete();
    await Future.wait([first, queued]);
    expect(
        calls.where((e) => e == 'Messaging#requestPermission'), hasLength(1));
    expect(requests, isEmpty);
    expect(push.enabled, isFalse);
  });
  testWidgets(
      'phone switch can finish a failed withdrawal without a fresh opt-in',
      (t) async {
    await prepare();
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: CommunityNotificationSettings())));
    await t.pumpAndSettle();
    final phone =
        find.widgetWithText(SwitchListTile, 'Powiadomienia na tym telefonie');
    await t.tap(phone);
    await t.pumpAndSettle();
    expect(t.widget<SwitchListTile>(phone).value, true);
    offline = true;
    await t.tap(phone);
    await t.pumpAndSettle();
    expect(t.widget<SwitchListTile>(phone).value, false);
    expect(t.widget<SwitchListTile>(phone).onChanged, isNull);
    offline = false;
    await t.tap(find.text('Ponów wyłączanie'));
    await t.pumpAndSettle();
    expect(find.text('Ponów wyłączanie'), findsNothing);
    expect(requests, [true, false, false]);
    await t.pumpWidget(const SizedBox());
  });
}
