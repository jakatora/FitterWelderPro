import 'dart:convert';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/root_gate.dart';
import 'package:cut_list_app/screens/trade_contacts_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/legal_consent.dart';
import 'package:cut_list_app/theme/app_theme.dart';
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
  testWidgets(
      'Zamknięta aplikacja, powrót z tła i zdarzenie na pierwszym planie',
      (t) async {
    setupFirebaseCoreMocks();
    SharedPreferences.setMockInitialValues(
        {'community_push_owner_v1': 'test-account'});
    await seedSignedInAccount();
    await LegalConsent.instance.accept();
    const channel = MethodChannel('plugins.flutter.io/firebase_messaging');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Map<String, dynamic> message(int id) => {
          'messageId': 'push-$id',
          'data': {'screen': 'activity', 'activity_id': '$id'}
        };
    final calls = <String>[];
    var permission = 1;
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c.method);
      if (c.method == 'Messaging#getInitialMessage') return message(31);
      if (c.method == 'Messaging#getNotificationSettings') {
        return {'authorizationStatus': permission};
      }
      if (c.method == 'Messaging#setAutoInitEnabled') {
        return {'isAutoInitEnabled': c.arguments['enabled']};
      }
      if (c.method == 'Messaging#getToken') {
        return {'token': 'test-registration'};
      }
      return null;
    });
    final read = <int>[];
    ApiClient.instance.debugSetClient(MockClient((r) async {
      final path = r.url.path;
      Map<String, dynamic> json = {};
      if (path.endsWith('/activity/device')) {
        json = {'enabled': jsonDecode(r.body)['enabled']};
      }
      if (path.endsWith('/activity')) {
        json = {
          'items': [
            for (final id in [33, 32, 31])
              {
                'id': id,
                'kind': 'invite',
                'created_at': 1,
                'author_id': 'a$id',
                'name': 'TIG',
                'seen': false
              }
          ]
        };
      }
      if (path.endsWith('/read')) {
        read.addAll((jsonDecode(r.body)['ids'] as List).cast<int>());
      }
      if (path.endsWith('/contacts')) {
        json = {
          'contacts': [
            for (final id in [33, 32, 31])
              {
                'id': 'r$id',
                'author_id': 'a$id',
                'name': 'TIG',
                'profession': 'Monter $id',
                'outgoing': false,
                'state': 'pending'
              }
          ]
        };
      }
      if (path.endsWith('/messages')) json = {'messages': []};
      return http.Response(jsonEncode(json), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(theme: buildAppTheme(), home: const RootGate())));
    await t.pumpAndSettle();
    expect(calls, contains('Messaging#getInitialMessage'));
    void contact(int n) {
      expect(
          t
              .widget<TradeContactsScreen>(find.byType(TradeContactsScreen))
              .authorId,
          'a$n');
      expect(find.text('Monter $n'), findsOneWidget);
    }

    contact(31);
    Future<void> returnToActivity(int id) async {
      await t.pageBack();
      await t.pumpAndSettle();
      expect(read.last, id);
    }

    await returnToActivity(31);
    Future<void> msg(String method, int id) async {
      await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall(method, message(id))),
          (_) {});
      await t.pumpAndSettle();
    }

    await msg('Messaging#onMessageOpenedApp', 32);
    contact(32);
    await returnToActivity(32);
    await msg('Messaging#onMessage', 33);
    await t.tap(find.text('Otwórz'));
    await t.pumpAndSettle();
    contact(33);
    await returnToActivity(33);
    // A withdrawn or moderated activity cannot open a different post.
    await msg('Messaging#onMessageOpenedApp', 34);
    expect(find.text('To powiadomienie jest już niedostępne.'), findsOneWidget);
    expect(read, [31, 32, 33]);
    permission = 0;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(calls, contains('Messaging#deleteToken'));
    await msg('Messaging#onMessageOpenedApp', 31);
    expect(find.byType(TradeContactsScreen), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  });
}
