import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/feedback/feedback_store.dart';
import 'package:cut_list_app/feedback/feedback_uploader.dart';
import 'package:cut_list_app/feedback/report_photo_cache.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/screens/account_screen.dart';
import 'package:cut_list_app/screens/product_feedback_screen.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import '../screens/iso_reference_photo_test.dart' show ReferencePicker;
import '../support/test_account.dart';
import '../features/idea_board_test.dart' show IdeasFixture, titlePl, bodyPl;
import 'feedback_test_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = FeedbackStore.instance;
  final bytes = img.encodeJpg(img.Image(width: 124, height: 90));
  setUp(() async {
    seedFeedback();
    await seedGuestAccount();
  });
  Future<void> start(WidgetTester t, Widget home) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(720, 1500);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: home)));
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, Finder button, {bool io = false}) async {
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    if (io) {
      await t.runAsync(() async {
        await t.tap(button);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
    } else {
      await t.tap(button);
    }
    await t.pumpAndSettle();
  }

  Future<void> loaded(WidgetTester t) async {
    for (int i = 0; i < 60; i++) {
      await t.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pumpAndSettle();
      if (find
          .byType(RawImage)
          .evaluate()
          .any((e) => (e.widget as RawImage).image != null)) {
        return;
      }
    }
    fail('No preview');
  }

  testWidgets(
      'admin explicitly loads a photo, cancels and then confirms deleting it without deleting the text',
      (t) async {
    final calls = <String>[];
    final fake = AccountService.forTesting(MockClient((r) async {
      final path = r.url.path;
      calls.add('${r.method} $path');
      return http.Response(
          jsonEncode(path.endsWith('/login')
              ? {
                  'token': 'test',
                  'account': {
                    'id': 'admin',
                    'role': 'admin',
                    'displayName': 'Reviewer'
                  }
                }
              : path.endsWith('/reports')
                  ? {
                      'items': [
                        {
                          'id': 'x',
                          'hasPhoto': 1,
                          'text': 'DN 100',
                          'tool': 'home.tool',
                          'status': 'new'
                        }
                      ]
                    }
                  : path.endsWith('/photo') && r.method == 'GET'
                      ? {'jpeg': base64Encode(bytes)}
                      : {'ok': true}),
          200);
    }));
    AccountService.instance = fake;
    await fake.signIn('a@example.invalid', 'mock-only');
    await start(t, const AdminReportsScreen());
    expect(calls.where((e) => e.endsWith('/photo')), isEmpty);
    expect(find.text('Brakujące narzędzie'), findsOneWidget);
    final show = find.text('Pokaż zdjęcie');
    await press(t, show);
    await loaded(t);
    await press(t, find.text('Usuń zdjęcie'));
    await press(t, find.text('Anuluj'));
    expect(calls.where((e) => e.startsWith('DELETE')), isEmpty);
    await press(t, find.text('Usuń zdjęcie'));
    await press(t, find.text('Usuń zdjęcie').last);
    expect(calls.where((e) => e.startsWith('DELETE')), hasLength(1));
    expect(show, findsNothing);
    expect(find.text('DN 100'), findsOneWidget);
  });
  for (final guest in [false, true]) {
    testWidgets(
        'private tool request survives community visit with photo and chosen inputs, guest=$guest',
        (t) async {
      final root = Directory.systemTemp.createTempSync('private-tool-');
      addTearDown(() {
        ReportPhotoCache.testDirectory = null;
        root.deleteSync(recursive: true);
      });
      ReportPhotoCache.testDirectory = Directory('${root.path}/queue');
      final photo = File('${root.path}/private.jpg')..writeAsBytesSync(bytes);
      FilePicker.platform = ReferencePicker(photo.path);
      final f = IdeasFixture();
      await f.start(guest: guest);
      final sent = <String>[];
      await start(
          t,
          ProductFeedbackScreen(
            module: (id: 'iso_scanner', name: 'Skaner ISO'),
            parameters: const ['OD 114.3 mm', 'Suma CUT 1196.0 mm'],
            sendReport: (id) async {
              sent.add(id);
              return const UploadOutcome(status: UploadStatus.offline);
            },
          ));
      Finder key(String id) => find.byKey(Key(id));
      Future<void> tap(String id) => press(t, key(id));
      await tap('home.tool');
      await t.enterText(find.byType(TextFormField), 'Prywatny pomiar');
      await tap('report-details');
      expect(key('report-param-1'), findsNothing);
      await press(t, find.text('OD 114.3 mm'));
      await tap('report-apply');
      await press(t, key('report-photo-add'), io: true);
      await loaded(t);
      await tap('community-ideas');
      await tap('idea-add');
      expect(key('report-photo-remove'), findsNothing);
      expect(find.textContaining('Prywatny'), findsNothing);
      if (guest) {
        expect(find.text('Masz prywatny szkic'), findsOneWidget);
        await press(t, find.text('Wróć do szkicu'));
        expect(f.posts, isEmpty);
      } else {
        await t.enterText(key('idea-title'), titlePl);
        await t.enterText(key('idea-details'), bodyPl);
        await press(t, find.text('Nowe narzędzie'));
        await tap('idea-consent');
        await tap('idea-submit');
        final data = f.posts.single;
        expect(data['kind'], 'tool');
        expect(data['area'], 'iso');
        expect(data['description'], bodyPl);
        expect(data.keys.toSet(), {
          'title',
          'description',
          'kind',
          'area',
          'publishAfterReview',
          'requestId'
        });
        expect(jsonEncode(data), isNot(contains('114.3')));
        expect(jsonEncode(data), isNot(contains('Prywatny')));
        await t.pageBack();
        await t.pumpAndSettle();
      }
      expect(t.widget<ChoiceChip>(key('home.tool')).selected, isTrue);
      expect(key('report-photo-remove'), findsOneWidget);
      expect(find.text('Prywatny pomiar\nOD 114.3 mm'), findsOneWidget);
      expect(sent, isEmpty);
      expect(await store.list(), isEmpty);
      await press(t, find.text('Sprawdź przed wysłaniem'));
      await loaded(t);
      expect(find.textContaining('1196'), findsNothing);
      if (guest) {
        ReportPhotoCache.testDirectory = Directory(photo.path);
        await press(t, key('private-photo-send'), io: true);
        for (int i = 0;
            i < 50 &&
                find.textContaining('Sprawdź wolne miejsce').evaluate().isEmpty;
            i++) {
          await t.runAsync(() async =>
              Future<void>.delayed(const Duration(milliseconds: 25)));
          await t.pumpAndSettle();
        }
        expect(find.textContaining('Sprawdź wolne miejsce'), findsOneWidget);
        expect(sent, isEmpty);
        expect(await store.list(), isEmpty);
        expect(photo.readAsBytesSync(), bytes);
        expect(key('report-photo-remove'), findsOneWidget);
        ReportPhotoCache.testDirectory = Directory('${root.path}/queue');
        await press(t, find.text('Sprawdź przed wysłaniem'));
        await loaded(t);
      }
      await press(t, key('private-photo-send'), io: true);
      for (int i = 0; i < 30 && sent.isEmpty; i++) {
        await t.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pumpAndSettle();
      }
      final item = (await store.list()).single;
      expect(item.id, sent.single);
      expect(item.tool, 'home.tool');
      expect(item.text, '[Skaner ISO]\nPrywatny pomiar\nOD 114.3 mm');
      expect((await store.photoIds()).single, item.id);
      expect(find.text('Rodzaj • brakujące narzędzie'), findsOneWidget);
    });
  }
  testWidgets(
      'only final approval queues the stripped image with masked text and retry needs a new review',
      (t) async {
    final root = Directory.systemTemp.createTempSync('private-report-');
    addTearDown(() {
      ReportPhotoCache.testDirectory = null;
      root.deleteSync(recursive: true);
    });
    ReportPhotoCache.testDirectory = Directory('${root.path}/queue');
    final photo = File('${root.path}/sheet.jpg')..writeAsBytesSync(bytes);
    FilePicker.platform = ReferencePicker(photo.path);
    final sent = <String>[];
    await start(t, ProductFeedbackScreen(sendReport: (id) async {
      sent.add(id);
      return const UploadOutcome(status: UploadStatus.offline);
    }));
    await t.enterText(find.byType(TextFormField), 'DN 100 a@example.com');
    await press(t, find.text('Dodaj zdjęcie'), io: true);
    await loaded(t);
    await press(t, find.text('Sprawdź przed wysłaniem'));
    await loaded(t);
    expect(find.textContaining('a@example.com'), findsNothing);
    expect(await store.list(), isEmpty);
    await press(t, find.text('Wyślij ze zdjęciem'), io: true);
    for (int i = 0; i < 30 && sent.isEmpty; i++) {
      await t.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pumpAndSettle();
    }
    expect(sent, hasLength(1));
    expect((await store.photoIds()).single, sent.single);
    await press(t, find.byTooltip('Ponów wysyłkę'), io: true);
    await loaded(t);
    await press(t, find.text('Wróć'));
    expect(sent, hasLength(1));
    expect(photo.readAsBytesSync(), bytes);
  });
}
