// Opt in with --dart-define=FWP_TEST_BACKEND=<local test checkout>.
// No external requests, device registration for push, or delivery workers.
import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/api_client.dart';
import 'package:cut_list_app/services/blocked_users.dart';
import 'package:cut_list_app/services/board_bookmarks.dart';
import 'package:cut_list_app/services/chat_service.dart';
import 'package:cut_list_app/services/community_activity.dart';
import 'package:cut_list_app/services/premium_service.dart';
import 'package:cut_list_app/services/trade_contacts.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import '../feedback/local_report_roundtrip.dart' show LoopbackClient;

const _server = r'''
import {startTestServer} from './test/helpers/server.js';
const server = await startTestServer();
console.log(server.base);
process.stdin.resume();
process.stdin.on('end',async()=>{await server.close();});
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('two accounts, photo question, activity, report, moderation and removal',
      () async {
    const path = String.fromEnvironment('FWP_TEST_BACKEND');
    expect(path, isNotEmpty);
    expect(File('$path/test/helpers/server.js').existsSync(), isTrue);
    final server = await Process.start(
        'node',
        [
          '--disable-warning=ExperimentalWarning',
          '--input-type=module',
          '--eval',
          _server
        ],
        workingDirectory: path);
    server.stderr.drain<void>();
    addTearDown(() async {
      await server.stdin.close();
      expect(await server.exitCode.timeout(const Duration(seconds: 10)), 0);
    });
    final url = await server.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((s) => s.startsWith('http://127.0.0.1:'));
    final local = LoopbackClient(Uri.parse(url));
    ApiClient.instance.debugSetClient(local);
    addTearDown(() {
      ApiClient.instance.debugSetClient(null);
      local.close();
    });
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    PremiumService.instance.resetForTest();
    final auth = AccountService.forTesting(local, baseUrl: url);
    AccountService.instance = auth;
    await auth.load();
    const a = 'anna@example.invalid',
        b = 'jan@example.invalid',
        pass = 'Only-fixture-123456';
    Future<void> switchTo(String email) async {
      await auth.signOut();
      await auth.signIn(email, pass);
    }

    final chat = ChatService.instance;
    await auth.register(a, pass, displayName: 'Anna');
    final jpeg = img.encodeJpg(img.Image(width: 48, height: 32));
    final key = ChatService.newIdempotencyKey();
    Future<ChatMessage> ask() => chat.postMessage(
        room: 'board',
        text: 'Który odcinek jest na zdjęciu?',
        photo: jpeg,
        isQuestion: true,
        idempotencyKey: key);
    final post = await ask();
    expect((await ask()).id, post.id);
    expect(post.isQuestion && post.hasPhoto, isTrue);
    final thread = 'thread-${post.id}';
    final photo = Uri.parse('$url/api/fitter/chat/board/${post.id}/photo');
    await auth.signOut();
    await auth.register(b, pass, displayName: 'Jan');
    final visible = (await chat.listMessages('board')).single;
    expect(visible.mine, isFalse);
    expect(visible.nickname, 'Anna');
    final picture = await local.get(photo, headers: await auth.headers());
    expect(picture.statusCode, 200);
    expect(img.decodeJpg(picture.bodyBytes)!.width, 48);
    final reader = await LocalRecordOwner.capture();
    await BoardBookmarks.toggle(reader, post.id);
    expect(await BoardBookmarks.read(reader), [post.id]);
    await TradeContacts.follow(post.id);
    expect((await TradeContacts.following()).single.name, 'Anna');
    await TradeContacts.invite(post.id);
    expect((await chat.setPostLike(post.id, true))['likes'], 1);
    expect((await chat.setPostLike(post.id, true))['likes'], 1);
    final reply = await chat.postMessage(room: thread, text: 'Odcinek SP-03');
    final other = await chat.postMessage(room: thread, text: 'Korekta SP-04');

    await switchTo(a);
    expect(
        await BoardBookmarks.read(await LocalRecordOwner.capture()), isEmpty);
    await expectLater(
        BoardBookmarks.read(reader), throwsA(isA<AccountException>()));
    final events = (await CommunityActivity.page(null)).items;
    expect(events.map((e) => e.kind),
        ['comment', 'comment', 'like', 'invite', 'published']);
    expect(events.take(2).map((e) => e.commentId), [other.id, reply.id]);
    final contact = (await TradeContacts.load()).single;
    await TradeContacts.reply(contact.id, true);
    final chosen = await chat.chooseAnswer(post.id, other.id, null);
    expect(chosen.answer!.text, 'Korekta SP-04');
    expect(
        (await chat.listMessageBatch(thread)).question!.answer!.id, other.id);

    expect((await chat.listMessageBatch('board')).score!.posts, 3);
    await chat.report(reply.id);
    await ReportedMessages.instance.add(reply.id);
    ReportedMessages.instance.resetForTest();
    await ReportedMessages.instance.load();
    expect(events[1].hiddenOnDevice, isTrue);
    expect(events[0].hiddenOnDevice, isFalse);
    expect(await BlockedUsers.instance.block(reply.blockKey, reply.nickname),
        isTrue);
    BlockedUsers.instance.resetForTest();
    await BlockedUsers.instance.load();
    expect(events[0].hiddenOnDevice, isTrue);
    expect(events.last.hiddenOnDevice, isFalse);
    await BlockedUsers.instance.unblock(reply.blockKey);
    await CommunityActivity.read([events.first.id]);
    expect(
        (await CommunityActivity.page(null, unreadOnly: true))
            .items
            .map((e) => e.id),
        isNot(contains(events.first.id)));
    await CommunityActivity.setPreference('comment', false);
    expect((await CommunityActivity.preferences())['comment'], isFalse);

    Future<void> hide(int id) async {
      final result = await local.post(
          Uri.parse('$url/api/fitter/chat/moderation/$id'),
          headers: {
            'x-admin-token': 'test-admin-token',
            'content-type': 'application/json'
          },
          body: jsonEncode({'hidden': true}));
      expect(result.statusCode, 200);
    }

    await hide(reply.id);
    expect((await chat.listMessages(thread)).single.id, other.id);
    expect((await CommunityActivity.page(null)).items.map((e) => e.commentId),
        isNot(contains(reply.id)));
    await switchTo(b);
    expect(
        await BoardBookmarks.read(await LocalRecordOwner.capture()), [post.id]);
    expect((await CommunityActivity.page(null)).items.first.kind, 'accepted');
    expect((await chat.listMessageBatch('board')).score!.answers, 10);
    final muted = await chat.postMessage(room: thread, text: 'Rewizja C');
    await switchTo(a);
    expect((await CommunityActivity.page(null)).items.map((e) => e.commentId),
        isNot(contains(muted.id)));
    await hide(post.id);
    expect(await chat.listMessages('board'), isEmpty);
    expect((await local.get(photo, headers: await auth.headers())).statusCode,
        404);
    await chat.deletePost(post.id);
    expect((await CommunityActivity.page(null)).items, isEmpty);
    await switchTo(b);
    expect(await chat.listMessages('board'), isEmpty);
    expect((await local.get(photo, headers: await auth.headers())).statusCode,
        404);
    await expectLater(chat.listMessages(thread), throwsA(isA<ApiException>()));
    expect((await chat.listMessageBatch('board')).score!.total, 0);
    final weldKey = ChatService.newIdempotencyKey();
    Future<ChatMessage> weld({String? key}) => chat.postMessage(
        room: 'board',
        text: '',
        photo: jpeg,
        weld: (amps: 120, process: 'TIG'),
        idempotencyKey: key ?? weldKey);
    final w = await weld();
    expect((await weld()).id, w.id);
    // New login and new publication key, same author and unchanged photo.
    await switchTo(b);
    final resumed = await weld(key: ChatService.newIdempotencyKey());
    expect(resumed.id, w.id);
    expect(resumed.mine, isTrue);
    expect(w.isWeld && w.hasPhoto, isTrue);
    expect((await chat.welds(view: 'mine')).items.single.answer, 120);
    await expectLater(chat.guessAmps(w.id, 120), throwsA(isA<ApiException>()));
    await switchTo(a);
    final unseen = (await chat.welds(view: 'pending')).items.single;
    expect(unseen.answer, isNull);
    expect(unseen.post.isWeld, isTrue);
    final hit = await chat.guessAmps(w.id, 126);
    expect(hit.score.total, 10);
    expect(hit.item.answer, 120);
    expect((await chat.guessAmps(w.id, 120)).item.guess, 126);
    expect((await chat.welds(view: 'pending')).items, isEmpty);
    expect((await chat.welds(view: 'played')).items.single.points, 10);
    await switchTo(b);
    expect((await chat.welds(post: w.id)).items.single.attempts, 1);
    expect((await chat.listMessageBatch('board')).score!.total, 0);
    await switchTo(a);
    expect((await chat.listMessageBatch('board')).score!.total, 10);
    await hide(w.id);
    expect((await chat.welds()).score.total, 0);
    await expectLater(chat.welds(post: w.id), throwsA(isA<ApiException>()));
  }, timeout: const Timeout(Duration(seconds: 70)));
}
