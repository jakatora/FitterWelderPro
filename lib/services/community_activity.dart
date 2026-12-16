import 'api_client.dart';
import 'blocked_users.dart';
import 'community_session.dart';

class ActivityItem {
  ActivityItem.fromJson(Map<String, dynamic> j)
      : id = j['id'] as int,
        kind = j['kind'] as String,
        author = j['author_id'] as String,
        name = j['name'] as String,
        postId = j['post_id'] as int?,
        commentId = j['kind'] == 'comment' ? j['comment_id'] as int? : null,
        seen = j['seen'] == true,
        at = DateTime.fromMillisecondsSinceEpoch(j['created_at'] as int)
            .toLocal();
  final int id;
  final int? postId, commentId;

  // Older servers only include the parent. Never hide all comments on a
  // post just because the user reported one reply.
  bool get hiddenOnDevice {
    final reports = ReportedMessages.instance;
    return BlockedUsers.instance.isBlocked(author) ||
        (postId != null && reports.isReported(postId!)) ||
        (commentId != null && reports.isReported(commentId!));
  }

  final String kind, author, name;
  final DateTime at;
  final bool seen;
}

class CommunityActivity {
  static const path = '/api/fitter/activity';
  static Future<
          ({List<ActivityItem> items, int? next, int? unread, int? through})>
      page(int? before, {bool unreadOnly = false}) async {
    final json = await withCommunitySession((h) => ApiClient.instance
            .getJson(path, headers: h, query: {
          if (before != null) 'before': '$before',
          if (unreadOnly) 'filter': 'unread'
        }));
    return (
      items: (json['items'] as List)
          .map((v) => ActivityItem.fromJson(v as Map<String, dynamic>))
          .toList(),
      next: json['next'] as int?,
      unread: json['unread'] as int?,
      through: json['through'] as int?
    );
  }

  static Future<void> read(List<int> ids) async {
    await withCommunitySession((h) => ApiClient.instance
        .postJson('$path/read', headers: h, body: {'ids': ids}));
  }

  static Future<void> readThrough(int through) async {
    await withCommunitySession((h) => ApiClient.instance.postJson(
        '$path/read-through',
        headers: h,
        body: {'through': through}));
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
