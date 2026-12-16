// Opt-in: flutter test --dart-define=FWP_TEST_BACKEND=<backend checkout> test/feedback/local_report_roundtrip.dart
// Node starts an isolated test database, no delivery workers or payment jobs.
import 'dart:convert';
import 'dart:io';
import 'package:cut_list_app/feedback/feedback_consent.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/services/account_cleanup.dart';
import 'package:cut_list_app/feedback/feedback_signal.dart';
import 'package:cut_list_app/feedback/feedback_store.dart';
import 'package:cut_list_app/feedback/feedback_uploader.dart';
import 'package:cut_list_app/feedback/report_photo_cache.dart';
import 'package:cut_list_app/features/ideas/idea_service.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/widgets/local_record_scope.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:image/image.dart' as img;
import 'feedback_test_utils.dart';

const serverScript = r'''
import {startTestServer,api} from './test/helpers/server.js';
const server=await startTestServer();
const {db}=await import('./src/db/index.js');
const result=await api(server.base,'POST','/api/fitter/account/register',{
  body:{email:'review@example.invalid',displayName:'Reviewer',password:'Private-only-123',legalVersion:7}
});
if(result.status!==201)throw Error('Local registration failed');
db.prepare("UPDATE fitter_account SET role='admin' WHERE id=?").run(result.json.account.id);
console.log(server.base);
process.stdin.resume();
process.stdin.on('end',async()=>{await server.close();});
''';

// The default client of widget tests rejects every socket. Constrain this
// explicit transport to the one ephemeral IPv4 loopback server and no proxy.
class _LocalSockets extends HttpOverrides {}

class LoopbackClient extends http.BaseClient {
  LoopbackClient(this.base);
  final Uri base;
  final _io = IOClient(
      _LocalSockets().createHttpClient(null)..findProxy = (_) => 'DIRECT');
  final ideas = <String>[];
  bool simulateLostReply = true;
  int deletions = 0, checks = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest source) async {
    final url = source.url;
    if (base.host != '127.0.0.1' ||
        base.scheme != 'http' ||
        !base.hasPort ||
        source is! http.Request ||
        !url.path.startsWith('/api/fitter/')) {
      throw StateError('Expected a local test endpoint');
    }
    final request = http.Request(source.method,
        base.replace(path: url.path, query: url.hasQuery ? url.query : null))
      ..followRedirects = false
      ..headers.addAll(source.headers)
      ..bodyBytes = source.bodyBytes;
    if (url.path.contains('/ideas')) ideas.add(source.body);
    if (url.path.endsWith('/deletion-receipt')) {
      checks++;
      expect(source.method, 'GET');
      expect(source.body, isEmpty);
    }
    final result = await _io.send(request);
    if (url.path.endsWith('/deletion-receipt') && checks == 2) {
      expect(result.statusCode, 200);
      await result.stream.drain<void>();
      throw const SocketException(
          'Lost confirmation for the account with reports');
    }
    if (source.method == 'DELETE' && url.path.endsWith('/account/me')) {
      deletions++;
      expect(result.statusCode, 200);
      await result.stream.drain<void>();
      throw const SocketException('Lost account deletion reply');
    }
    if (simulateLostReply &&
        url.path.endsWith('/feedback/photo') &&
        result.statusCode == 200) {
      simulateLostReply = false;
      await result.stream.drain<void>();
      throw const SocketException('Lost receipt after commit');
    }
    return result;
  }

  @override
  void close() => _io.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'private guest feedback, lost receipt, admin removal and separate moderated idea on real local API',
      () async {
    const path = String.fromEnvironment('FWP_TEST_BACKEND');
    expect(path, isNotEmpty,
        reason: 'Pass the local backend checkout explicitly');
    expect(File('$path/test/helpers/server.js').existsSync(), isTrue);
    final process = await Process.start(
        'node',
        [
          '--disable-warning=ExperimentalWarning',
          '--input-type=module',
          '--eval',
          serverScript
        ],
        workingDirectory: path);
    process.stderr.drain<void>();
    addTearDown(() async {
      await process.stdin.close();
      expect(await process.exitCode.timeout(const Duration(seconds: 10)), 0);
    });
    final url = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((s) => s.startsWith('http://127.0.0.1:'));
    final local = LoopbackClient(Uri.parse(url));
    addTearDown(local.close);
    final folder = Directory.systemTemp.createTempSync('private-iso-api-');
    ReportPhotoCache.testDirectory = folder;
    addTearDown(() {
      ReportPhotoCache.testDirectory = null;
      folder.deleteSync(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({});
    final guestReport = FeedbackSignal.create(
        id: uid(1),
        kind: FeedbackKind.explicit,
        tool: 'home.idea',
        text: 'Previous offline draft');
    seedFeedback({
      FeedbackStore.prefsKey: queueJson([guestReport])
    });
    var auth = AccountService.forTesting(local, baseUrl: url);
    AccountService.instance = auth;
    await auth.load();
    final store = FeedbackStore.instance;
    final item = FeedbackSignal.create(
        id: uid(2),
        kind: FeedbackKind.explicit,
        skill: 'iso_scanner',
        tool: 'home.tool',
        text: '[ISO] DN 100 · 60″ • prywatny pomiar 1220 mm');
    final bytes = img.encodeJpg(img.Image(width: 640, height: 360));
    expect(await store.add(item, approvedPhoto: bytes), isTrue);
    Future<UploadOutcome> send() =>
        FeedbackUploader.instance.sendExplicit(item.id, client: local);
    final lost = await send();
    expect(lost.status, UploadStatus.offline);
    expect((await store.photoFor(item))!.bytes, bytes);
    final retry = await send();
    expect(retry.duplicates, 1);
    expect(retry.sent, 1);
    expect((await store.list()).single.text, guestReport.text);
    expect(folder.listSync(recursive: true).whereType<File>(), isEmpty);
    const pw = 'Private-only-123';
    await auth.register('fitter@example.invalid', pw, displayName: 'Monter');
    expect(await store.list(), isEmpty);
    await expectLater(auth.request('GET', '/reports/${item.id}/photo'),
        throwsA(isA<AccountException>()));
    IdeaService board() => IdeaService(LocalRecordSession.capture());
    final author = board();
    expect((await author.list('top', '')).items, isEmpty);
    final idea = await author.submit(IdeaDraft('Obrót szkicu',
        'Chcę widzieć kierunek po obrocie izometrii.', 'iso', 'tool'));
    expect(idea.status, 'pending');
    await auth.signOut();
    await expectLater(
        author.list('mine', ''), throwsA(isA<AccountException>()));
    await auth.signIn('review@example.invalid', pw);
    expect(auth.isAdmin, isTrue);
    final inbox = await auth.request('GET', '/reports');
    final report = (inbox['items'] as List).single;
    expect(report['text'], item.text);
    expect(report['tool'], 'home.tool');
    expect(report['hasPhoto'], 1);
    expect(inbox['pendingIdeas'], 1);
    final pathPhoto = '/reports/${item.id}/photo';
    final photo = await auth.request('GET', pathPhoto);
    expect(img.decodeJpg(base64Decode(photo['jpeg'] as String))!.width, 640);
    final review = board();
    final pending = (await review.list('pending', '')).items.single;
    expect(pending.id, idea.id);
    await review.decide(pending, 'open', '');
    await auth.request('DELETE', pathPhoto);
    await expectLater(
        auth.request('GET', pathPhoto), throwsA(isA<AccountException>()));
    expect(
        ((await auth.request('GET', '/reports'))['items'] as List)
            .single['hasPhoto'],
        0);
    await auth.signOut();
    expect((await store.list()).single.text, guestReport.text);
    final public = (await board().list('top', '')).items.single;
    expect(public.description, idea.description);
    expect(local.ideas.join(), isNot(contains('prywatny')));
    expect(local.ideas.join(), isNot(contains('jpeg')));
    await auth.register('worker@example.invalid', pw, displayName: 'Welder');
    final vote = await board().vote(public, true);
    expect(vote.votes, 1);
    expect((await board().vote(vote, true)).votes, 1);
    expect((await board().list('supported', 'obrot')).items.single.id, idea.id);
    expect((await board().vote(vote, false)).votes, 0);
    expect((await board().list('supported', '')).items, isEmpty);
    await auth.signOut();
    await auth.signIn('review@example.invalid', pw);
    final open = (await board().list('new', '')).items.single;
    final planned = await board().decide(open, 'planned', 'Skaner ISO');
    final working =
        await board().decide(planned, 'working', 'Sprawdzamy obrót');
    await expectLater(board().decide(planned, 'planned', 'Spóźniona zmiana'),
        throwsA(isA<AccountException>()));
    await board().decide(working, 'done', 'Wersja testowa • ISO → Obrót');
    await auth.signOut();
    expect((await board().list('done', 'obrot')).items.single.response,
        'Wersja testowa • ISO → Obrót');
    await auth.signIn('worker@example.invalid', pw);
    await expectLater(board().withdraw(idea), throwsA(isA<AccountException>()));
    // Immediate confirmation after a lost DELETE, no private report ID.
    await deleteAccountWithReports(auth, pw, auth.sessionRevision);
    expect(local.deletions, 1);
    expect(local.checks, 1);
    expect(auth.account, isNull);
    await auth.signIn('fitter@example.invalid', pw);
    await board().withdraw(idea);
    expect((await board().list('top', '')).items, isEmpty);

    final authorOwner = await LocalRecordOwner.capture();
    final consent = FeedbackConsent.instance;
    await consent.grant();
    final reportA = FeedbackSignal.create(
        id: uid(3),
        kind: FeedbackKind.explicit,
        text: 'Member private report',
        tool: 'home.problem');
    final unsent = FeedbackSignal.create(
        id: uid(4),
        kind: FeedbackKind.explicit,
        text: 'Queued for retry',
        tool: 'home.tool');
    expect(await store.add(reportA, approvedPhoto: bytes), isTrue);
    expect(
        (await FeedbackUploader.instance
                .sendExplicit(reportA.id, client: local))
            .sent,
        1);
    expect(await store.add(unsent, approvedPhoto: bytes), isTrue);
    expect(folder.listSync(recursive: true).whereType<File>(), hasLength(1));
    expect(await consent.storedInstallId(), isNotNull);
    final originalId = await consent.storedInstallId();
    await expectLater(deleteAccountWithReports(auth, pw, auth.sessionRevision),
        throwsA(isA<AccountException>()));
    expect(local.checks, 2);
    expect((await store.photoFor(unsent))!.bytes, bytes);
    final persisted = await const FlutterSecureStorage().readAll();
    expect(persisted.values.join(), isNot(contains(pw)));
    expect(persisted.values.join(), isNot(contains(originalId!)));
    auth = AccountService.forTesting(local, baseUrl: url);
    AccountService.instance = auth;
    // Simulate unavailable cache access after the server confirms the receipt.
    ReportPhotoCache.testDirectory = null;
    // The tools and the settings tab can start reading at the same time.
    await Future.wait<Object?>([
      store.list(),
      consent.read(),
      auth.load().then((_) => null),
    ]).timeout(const Duration(seconds: 5));
    expect(local.deletions, 2);
    expect(local.checks, 3);
    expect(auth.account, isNull);
    expect(await consent.storedInstallId(owner: authorOwner), originalId);
    final cleanupState = await const FlutterSecureStorage().readAll();
    expect(cleanupState.keys, contains('railway_confirmed_cleanup_v1'));
    expect(cleanupState.keys, isNot(contains('railway_account_session_v1')));
    expect(cleanupState.values.join(), isNot(contains(originalId)));
    expect(folder.listSync(recursive: true).whereType<File>(), hasLength(1));
    ReportPhotoCache.testDirectory = folder;
    auth = AccountService.forTesting(local, baseUrl: url);
    AccountService.instance = auth;
    await Future.wait<Object?>([
      store.list(),
      consent.read(),
      auth.load().then((_) => null),
    ]).timeout(const Duration(seconds: 5));
    expect(local.deletions, 2);
    expect(local.checks, 3);
    expect(
        await const FlutterSecureStorage()
            .read(key: 'railway_confirmed_cleanup_v1'),
        isNull);
    expect(await consent.storedInstallId(owner: authorOwner), isNull);
    expect(folder.listSync(recursive: true).whereType<File>(), isEmpty);
    expect((await store.list()).single.text, guestReport.text);
    await auth.signIn('review@example.invalid', pw);
    final after = await auth.request('GET', '/reports');
    expect((after['items'] as List).single['id'], item.id);
    await expectLater(auth.request('GET', '/reports/${reportA.id}/photo'),
        throwsA(isA<AccountException>()));
  });
}
