import 'api_client.dart';
import 'community_session.dart';

class ActivityItem {
  ActivityItem.fromJson(Map<String, dynamic> j)
      : id = j['id'] as int,
        kind = j['kind'] as String,
        author = j['author_id'] as String,
        name = j['name'] as String,
        postId = j['post_id'] as int?,
        seen = j['seen'] == true,
        at = DateTime.fromMillisecondsSinceEpoch(j['created_at'] as int)
            .toLocal();
  final int id;
  final int? postId;
  final String kind, author, name;
  final DateTime at;
  final bool seen;
}

class CommunityActivity {
  static const path = '/api/fitter/activity';
  static Future<({List<ActivityItem> items, int? next})> page(
      int? before) async {
    final json = await withCommunitySession((h) => ApiClient.instance.getJson(
        path,
        headers: h,
        query: before == null ? null : {'before': '$before'}));
    return (
      items: (json['items'] as List)
          .map((v) => ActivityItem.fromJson(v as Map<String, dynamic>))
          .toList(),
      next: json['next'] as int?
    );
  }

  static Future<void> read(List<int> ids) async {
    await withCommunitySession((h) => ApiClient.instance
        .postJson('$path/read', headers: h, body: {'ids': ids}));
  }

  static Future<Map<String, bool>> preferences() async {
    final json = await withCommunitySession(
        (h) => ApiClient.instance.getJson('$path/settings', headers: h));
    return Map<String, bool>.from(json['settings'] as Map);
  }

  static Future<void> setPreference(String kind, bool enabled) async {
    await withCommunitySession((h) => ApiClient.instance.postJson(
        '$path/settings',
        headers: h,
        body: {'kind': kind, 'enabled': enabled}));
  }
}
