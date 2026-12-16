import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/feedback/feedback_signal.dart';
import 'package:cut_list_app/feedback/feedback_store.dart';
import 'package:cut_list_app/feedback/feedback_uploader.dart';
import 'package:cut_list_app/feedback/report_photo_cache.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import '../support/test_account.dart';
import 'feedback_test_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = FeedbackStore.instance;
  final uploader = FeedbackUploader.instance;
  final data = img.encodeJpg(img.Image(width: 20, height: 30));
  late Directory dir;
  List<File> files() =>
      dir.listSync(recursive: true).whereType<File>().toList();
  setUp(() async {
    seedFeedback();
    await seedGuestAccount();
    dir = ReportPhotoCache.testDirectory =
        Directory.systemTemp.createTempSync('private-photos-');
  });
  tearDown(() {
    ReportPhotoCache.testDirectory = null;
    dir.deleteSync(recursive: true);
  });
  FeedbackSignal report() => FeedbackSignal.create(
      id: uid(4),
      text: 'DN100',
      kind: FeedbackKind.explicit,
      tool: 'home.problem');
  test(
      'offline → app restart → consent never flushes image → manual retry with valid receipt',
      () async {
    final item = report();
    expect(await store.add(item, approvedPhoto: data), isTrue);
    expect(
        (await SharedPreferences.getInstance())
            .getString(FeedbackStore.prefsKey),
        isNot(contains(base64Encode(data))));
    expect(
        (await uploader.sendExplicit(item.id,
                client: MockClient(
                    (_) async => throw const SocketException('offline'))))
            .sent,
        0);
    store.resetForTest();
    await FeedbackConsent.instance.grant();
    final requests = <http.Request>[];
    final client = MockClient((r) async {
      requests.add(r);
      return http.Response(
          requests.length == 1
              ? '{"accepted":1,"duplicates":0}'
              : '{"accepted":0,"duplicates":1,"photo":"stored"}',
          200);
    });
    await uploader.flush(client: client);
    expect(requests, isEmpty);
    expect((await uploader.sendExplicit(item.id, client: client)).status,
        UploadStatus.protocolError);
    expect(requests.single.url.path, endsWith('/feedback/photo'));
    expect(jsonDecode(requests.single.body)['attachment'],
        {'consent': true, 'jpeg': base64Encode(data)});
    expect(files(), hasLength(1));
    expect((await uploader.sendExplicit(item.id, client: client)).sent, 1);
    expect(files(), isEmpty);
    expect(await store.list(), isEmpty);
  });
  test(
      'missing tool is private through a cache failure, retry and diagnostic flush',
      () async {
    final item = FeedbackSignal.create(
        id: uid(6),
        kind: FeedbackKind.explicit,
        text: 'Szukam kalkulatora',
        tool: 'home.tool');
    final blocked = File('${dir.path}/unwritable')
      ..writeAsStringSync('occupied');
    ReportPhotoCache.testDirectory = Directory(blocked.path);
    expect(await store.add(item, approvedPhoto: data), isFalse);
    expect(await store.list(), isEmpty);
    expect(blocked.readAsStringSync(), 'occupied');
    ReportPhotoCache.testDirectory = dir;
    expect(await store.add(item, approvedPhoto: data), isTrue);
    await FeedbackConsent.instance.grant();
    final requests = <http.Request>[];
    final client = MockClient((r) async {
      requests.add(r);
      return http.Response(
          '{"accepted":1,"duplicates":0,"photo":"stored"}', 200);
    });
    await uploader.flush(client: client);
    expect(requests, isEmpty);
    expect((await store.photoFor(item))!.bytes, data);
    expect((await uploader.sendExplicit(item.id, client: client)).sent, 1);
    expect(
        jsonDecode(requests.single.body)['items'].single['tool'], 'home.tool');
    expect(await store.list(), isEmpty);
  });
  test('account and guest with same ID cannot see or erase one another’s file',
      () async {
    final item = report();
    expect(await store.add(item, approvedPhoto: data), isTrue);
    await seedSignedInAccount();
    expect(await store.photoFor(item), isNull);
    expect(await store.add(item, approvedPhoto: data), isTrue);
    expect(files(), hasLength(2));
    expect(await store.clear(), isTrue);
    expect(files(), hasLength(1));
    await AccountService.instance.signOut();
    expect((await store.photoFor(item))!.bytes, data);
    expect(await store.remove(item.id), isTrue);
    expect(files(), isEmpty);
  });
  test(
      'missing or altered file never sends only the text or another attachment',
      () async {
    final item = report();
    expect(await store.add(sig(2), approvedPhoto: data), isFalse);
    expect(await store.add(item, approvedPhoto: data), isTrue);
    int calls = 0;
    for (final missing in [false, true]) {
      if (missing) {
        files().single.deleteSync();
      } else {
        files().single.writeAsBytesSync([4]);
      }
      final result =
          await uploader.sendExplicit(item.id, client: MockClient((r) async {
        calls++;
        return http.Response('{}', 200);
      }));
      expect(result.sent, 0);
      expect(calls, 0);
      expect(await store.list(), hasLength(1));
    }
    expect(await store.remove(item.id), isTrue);
  });
}
