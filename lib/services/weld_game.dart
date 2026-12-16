part of 'chat_service.dart';

class CommunityScore {
  final int posts, answers, guesses, played, exact;
  int get total => posts + answers + guesses;
  CommunityScore.fromJson(Map<String, dynamic> o)
      : posts = o['posts'] as int,
        answers = o['answers'] as int,
        guesses = o['guesses'] as int,
        played = o['played'] as int,
        exact = o['exact'] as int;
}

class WeldRound {
  final ChatMessage post;
  final String process;
  final int attempts;
  final int? guess, answer, points;
  WeldRound.fromJson(Map<String, dynamic> o)
      : post = ChatMessage.fromJson(o['post'] as Map<String, dynamic>),
        process = o['process'] as String,
        attempts = o['attempts'] as int,
        guess = o['guess'] as int?,
        answer = o['answer'] as int?,
        points = o['points'] as int? {
    if (!post.isWeld ||
        !post.hasPhoto ||
        post.room != 'board' ||
        (answer != null) != (post.mine == true || guess != null) ||
        (points != null) != (guess != null)) {
      throw const FormatException('Incomplete weld round');
    }
  }
}

extension WeldGameApi on ChatService {
  Future<Map<String, dynamic>> _gameRequest(String path,
      {Map<String, String>? query, int? amps}) async {
    final account = AccountService.instance;
    final revision = account.sessionRevision;
    final headers = await account.headers();
    _requireChatSession(account, revision);
    if (account.account == null) throw StateError('Signed out');
    final api = ApiClient.instance;
    final body = await (amps == null
            ? api.getJson(path, query: query, headers: headers)
            : api.postJson(path, body: {'guess': amps}, headers: headers))
        .catchError((Object error) => _accountError(error, account, revision));
    _requireChatSession(account, revision);
    return body;
  }

  Future<({List<WeldRound> items, CommunityScore score, int? next})> welds(
      {int? before, int? post, String? view}) async {
    final body = await _gameRequest('/api/fitter/chat/board/welds', query: {
      if (view != null) 'view': view,
      if (before != null) 'before_id': '$before',
      if (post != null) 'post_id': '$post'
    });
    final items = (body['items'] as List)
        .map((o) => WeldRound.fromJson(o as Map<String, dynamic>))
        .toList();
    final next = body['next'] as int?;
    if ((post != null && (items.length != 1 || items.single.post.id != post)) ||
        (next != null &&
            (items.isEmpty ||
                items.last.post.id != next ||
                (before != null && next >= before)))) {
      throw const FormatException('Unexpected page');
    }
    return (
      items: items,
      score: CommunityScore.fromJson(body['score']),
      next: next
    );
  }

  Future<({WeldRound item, CommunityScore score})> guessAmps(
      int id, int amps) async {
    final body =
        await _gameRequest('/api/fitter/chat/board/$id/guess', amps: amps);
    final item = WeldRound.fromJson(body['item']);
    if (item.post.id != id || item.guess == null) {
      throw const FormatException('Guess not confirmed');
    }
    return (item: item, score: CommunityScore.fromJson(body['score']));
  }
}
