part of 'chat_service.dart';

class CommunityScore {
  final int posts, answers, guesses, played, exact;
  int get total => posts + answers + guesses;
  CommunityScore.fromJson(Map<String, dynamic> o)
      : posts = o['posts'] as int,
        answers = o['answers'] as int,
        guesses = o['guesses'] as int,
        played = o['played'] as int,
        exact = o['exact'] as int {
    if (posts < 0 ||
        answers < 0 ||
        guesses < 0 ||
        exact < 0 ||
        played < exact ||
        guesses < 20 * exact ||
        guesses > 20 * exact + 10 * (played - exact) ||
        (o.containsKey('total') && total != o['total'])) {
      throw const FormatException('Inconsistent community score');
    }
  }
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
    if (attempts < 0 ||
        (guess != null && (attempts == 0 || post.mine == true)) ||
        [answer, guess].whereType<int>().any((v) => v < 1 || v > 2000) ||
        !post.isWeld ||
        !post.hasPhoto ||
        post.room != 'board' ||
        (answer != null) != (post.mine == true || guess != null) ||
        (points != null) != (guess != null)) {
      throw const FormatException('Incomplete weld round');
    }
    if (guess != null) {
      // Check the contract using the same inclusive integer boundaries as the server.
      final distance = (guess! - answer!).abs() * 100;
      final expected = distance == 0
          ? 20
          : distance <= answer! * 5
              ? 10
              : distance <= answer! * 10
                  ? 5
                  : 0;
      if (points != expected) throw const FormatException('Inconsistent award');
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
    if (items.map((r) => r.post.id).toSet().length != items.length ||
        items.any((r) =>
            (before != null && r.post.id >= before) ||
            switch (view) {
              'pending' => r.guess != null || r.post.mine == true,
              'played' => r.guess == null,
              'mine' => r.post.mine != true,
              _ => false,
            }) ||
        (post != null && (items.length != 1 || items.single.post.id != post)) ||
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
