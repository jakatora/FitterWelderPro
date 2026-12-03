import 'community_session.dart';
import 'api_client.dart';

class TradeContact {
  const TradeContact(this.id, this.authorId, this.name, this.profession,
      this.accepted, this.outgoing);
  factory TradeContact.fromJson(Map<String, dynamic> json) => TradeContact(
      json['id'] as String,
      json['author_id'] as String,
      json['name'] as String,
      json['profession'] as String? ?? '',
      json['state'] == 'accepted',
      json['outgoing'] == true);
  final String id, authorId, name, profession;
  final bool accepted, outgoing;
}

class FollowedAuthor {
  const FollowedAuthor(this.id, this.authorId, this.name, this.profession);
  final String id, authorId, name, profession;
}

class TradeContacts {
  static const _path = '/api/fitter/contacts';
  static Future<List<FollowedAuthor>> following() async {
    final result = await withCommunitySession(
        (h) => ApiClient.instance.getJson('$_path/following', headers: h));
    return [
      for (final row in result['following'] as List)
        FollowedAuthor(row['id'] as String, row['author_id'] as String,
            row['name'] as String, row['profession'] as String? ?? '')
    ];
  }

  static Future<void> follow(int postId) async {
    await withCommunitySession((h) => ApiClient.instance
        .postJson('$_path/following', headers: h, body: {'post_id': postId}));
  }

  static Future<void> unfollow(String id) async {
    await withCommunitySession((h) => ApiClient.instance
        .deleteJson('$_path/following/${Uri.encodeComponent(id)}', headers: h));
  }

  static Future<List<TradeContact>> load() async {
    final data = await withCommunitySession(
        (h) => ApiClient.instance.getJson(_path, headers: h));
    return (data['contacts'] as List)
        .map((v) => TradeContact.fromJson(v as Map<String, dynamic>))
        .toList();
  }

  static Future<Map<String, dynamic>> invite(int post) =>
      withCommunitySession((h) => ApiClient.instance
          .postJson(_path, headers: h, body: {'post_id': post}));
  static Future<void> reply(String id, bool accept) async {
    await withCommunitySession((h) => ApiClient.instance.postJson(
        '$_path/${Uri.encodeComponent(id)}/reply',
        headers: h,
        body: {'action': accept ? 'accept' : 'decline'}));
  }

  static Future<void> remove(String id) async {
    await withCommunitySession((h) => ApiClient.instance
        .deleteJson('$_path/${Uri.encodeComponent(id)}', headers: h));
  }
}
