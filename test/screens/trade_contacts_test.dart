import 'dart:convert';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/trade_contacts_screen.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';

void main() {
  testWidgets(
      'widok kontaktów rozdziela zaproszenia i przenosi przyjętą osobę do kontaktów',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    BlockedUsers.instance.resetForTest();
    await seedSignedInAccount();
    final rows = [
      {
        'id': 'r',
        'author_id': 'a1',
        'name': 'Anna Mazur',
        'profession': 'Monterka',
        'state': 'pending',
        'outgoing': false
      },
      {
        'id': 'o',
        'author_id': 'a2',
        'name': 'Jan Nowak',
        'profession': 'Spawacz TIG',
        'state': 'pending',
        'outgoing': true
      },
      {
        'id': 'c',
        'author_id': 'a3',
        'name': 'Marek Wrona',
        'profession': 'Spawacz',
        'state': 'accepted',
        'outgoing': false
      }
    ];
    ApiClient.instance.debugSetClient(MockClient((request) async {
      final path = request.url.path;
      if (request.method == 'GET')
        return http.Response(jsonEncode({'contacts': rows}), 200);
      if (request.method == 'POST' && path.endsWith('/r/reply')) {
        expect(jsonDecode(request.body)['action'], 'accept');
        rows.first['state'] = 'accepted';
      } else if (request.method == 'DELETE' && path.endsWith('/o')) {
        rows.removeWhere((r) => r['id'] == 'o');
      } else {
        fail('Unexpected request');
      }
      return http.Response('{}', 200);
    }));
    addTearDown(() => ApiClient.instance.debugSetClient(null));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: buildAppTheme(), home: const TradeContactsScreen())));
    await t.pumpAndSettle();
    expect(find.text('Otrzymane zaproszenia'), findsOneWidget);
    expect(find.text('Marek Wrona'), findsOneWidget);
    await t.tap(find.text('Akceptuj'));
    await t.pumpAndSettle();
    expect(find.text('Otrzymane zaproszenia'), findsNothing);
    expect(find.text('Anna Mazur'), findsOneWidget);
    await t.ensureVisible(find.text('Wycofaj zaproszenie'));
    await t.tap(find.text('Wycofaj zaproszenie'));
    await t.pumpAndSettle();
    expect(find.text('Wysłane zaproszenia'), findsNothing);
  });
}
