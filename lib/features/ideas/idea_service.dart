import 'dart:convert';
import 'package:uuid/uuid.dart';
import '../../services/account_service.dart';
import '../../services/owned_prefs.dart';
import '../../widgets/local_record_scope.dart';

const ideaAreas = ['general', 'pid', 'iso', 'fitting', 'welding', 'community'];
const ideaStates = [
  'pending',
  'open',
  'planned',
  'working',
  'done',
  'declined'
];

class Idea {
  final String id, title, description, kind, area, status, response;
  final int votes, revision;
  final bool own, supported;
  Idea.from(Map<String, dynamic> x)
      : id = x['id'] as String,
        title = x['title'] as String,
        description = x['description'] as String,
        area = x['area'] as String,
        kind = x['kind'] as String,
        status = x['status'] as String,
        response = x['response'] as String,
        votes = x['votes'] as int,
        revision = x['revision'] as int,
        own = x['own'] == 1,
        supported = x['supported'] == 1 {
    if (!ideaStates.contains(status) ||
        !ideaAreas.contains(area) ||
        !Uuid.isValidUUID(fromString: id)) {
      throw const FormatException('Unknown idea');
    }
  }
}

typedef IdeaList = ({List<Idea> items, bool more, int pending});

class IdeaDraft {
  final String title, description, area, kind, id;
  IdeaDraft(this.title, this.description, this.area, this.kind,
      {String? requestId})
      : id = requestId ?? const Uuid().v4();
  Map<String, dynamic> toJson() => {
        'requestId': id,
        'area': area,
        'kind': kind,
        'title': title,
        'description': description,
        'publishAfterReview': true
      };
  factory IdeaDraft.decode(String raw) {
    final m = jsonDecode(raw) as Map<String, dynamic>;
    if (m['publishAfterReview'] != true ||
        !ideaAreas.contains(m['area']) ||
        !['tool', 'improvement'].contains(m['kind'])) {
      throw const FormatException('Bad draft');
    }
    return IdeaDraft(m['title'], m['description'], m['area'], m['kind'],
        requestId: m['requestId'] as String);
  }
}

class IdeaService {
  IdeaService(this.session);
  final LocalRecordSession session;
  AccountService get account => session.account;
  static const draftKey = 'community_idea_retry_v1';
  Future<Map<String, dynamic>> _call(String method, String path,
      [Map<String, dynamic>? data]) async {
    session.requireCurrent();
    await account.load();
    session.requireCurrent();
    if (method != 'GET' && account.account == null) {
      throw AccountException('Sign in', status: 401);
    }
    final json = await account.request(method, '/ideas$path', data);
    session.requireCurrent();
    return json;
  }

  Future<IdeaList> list(String view, String q, {int offset = 0}) async {
    final data = await _call('GET',
        '?view=$view&offset=$offset&q=${Uri.encodeQueryComponent(q.trim())}');
    return (
      items: (data['items'] as List)
          .map((j) => Idea.from(j as Map<String, dynamic>))
          .toList(),
      more: data['hasMore'] as bool,
      pending: data['pending'] as int? ?? 0
    );
  }

  Future<Idea> vote(Idea item, bool support) async => Idea.from(
      (await _call('PUT', '/${item.id}/vote', {'supported': support}))['item']);
  Future<Idea> decide(Idea item, String status, String note) async =>
      Idea.from((await _call('PUT', '/${item.id}/status', {
        'status': status,
        'revision': item.revision,
        'response': note.trim()
      }))['item']);
  Future<void> withdraw(Idea item) async {
    if ((await _call('DELETE', '/${item.id}'))['ok'] != true) {
      throw const FormatException('Deletion not confirmed');
    }
  }

  // Only a deliberate submission is stored. Nothing from the private report
  // enters this queue. Never send a pending idea without a fresh tap.
  Future<OwnedPrefs> _store() async {
    final prefs = await OwnedPrefs.instance(session.captureOwner);
    if (prefs.owner.key == 'guest') {
      throw AccountException('Sign in', status: 401);
    }
    await prefs.reload();
    session.requireCurrent();
    return prefs;
  }

  Future<IdeaDraft?> waiting() async {
    final raw = (await _store()).getString(draftKey);
    return raw == null ? null : IdeaDraft.decode(raw);
  }

  Future<void> discard(IdeaDraft draft) async {
    final prefs = await _store();
    final raw = prefs.getString(draftKey);
    if (raw == null) return;
    if (raw != jsonEncode(draft) || !await prefs.remove(draftKey)) {
      throw StateError('Queue changed');
    }
    session.requireCurrent();
  }

  Future<Idea> submit(IdeaDraft draft) async {
    final prefs = await _store();
    final raw = prefs.getString(draftKey);
    final encoded = jsonEncode(draft);
    if (raw != null && raw != encoded) throw StateError('Queue changed');
    if (raw == null && !await prefs.setString(draftKey, encoded)) {
      throw StateError('Save failed');
    }
    session.requireCurrent();
    final result = Idea.from((await _call('POST', '', draft.toJson()))['item']);
    if (!result.own ||
        result.title != draft.title ||
        result.description != draft.description ||
        result.area != draft.area ||
        result.kind != draft.kind) {
      throw const FormatException('Unconfirmed idea');
    }
    await discard(draft);
    return result;
  }
}
