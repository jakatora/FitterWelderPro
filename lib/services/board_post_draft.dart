import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';

/// One local draft the author chose to keep on this device.
class BoardPostDraft {
  const BoardPostDraft(
      {required this.text, required this.requestId, this.photo});
  final String text;
  final String requestId;
  final Uint8List? photo;

  static String _key(LocalRecordOwner owner) =>
      'board_post_draft_v1_${owner.key}';

  static BoardPostDraft? _decode(String? raw) {
    if (raw == null) return null;
    final row = jsonDecode(raw) as Map<String, dynamic>;
    final text = row['text'] as String;
    final id = row['requestId'] as String;
    final encoded = row['photo'] as String?;
    if (id.isEmpty || (encoded != null && encoded.length > 480000)) {
      throw const FormatException('Invalid post draft');
    }
    return BoardPostDraft(
        text: text,
        requestId: id,
        photo: encoded == null ? null : base64Decode(encoded));
  }

  static Future<BoardPostDraft?> read(LocalRecordOwner owner) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    return _decode(prefs.getString(_key(owner)));
  }

  // Check and submit the preference write before yielding. Separate composers
  // cannot replace or remove a newer local draft that they never opened.
  static Future<void> replace(
      LocalRecordOwner owner, String? expectedId, BoardPostDraft? next) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    final key = _key(owner);
    final raw = prefs.getString(key);
    final currentId =
        raw == null ? null : (jsonDecode(raw) as Map)['requestId'];
    if (currentId != expectedId) {
      throw StateError('The saved draft has changed');
    }
    try {
      final ok = next == null
          ? await prefs.remove(key)
          : await prefs.setString(
              key,
              jsonEncode({
                'text': next.text,
                'requestId': next.requestId,
                if (next.photo != null) 'photo': base64Encode(next.photo!),
              }));
      if (!ok) throw StateError('Draft write failed');
    } catch (_) {
      await prefs.reload();
      rethrow;
    }
  }

  static Future<void> clear(LocalRecordOwner owner) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    if (!await prefs.remove(_key(owner))) {
      throw StateError('Draft removal failed');
    }
  }
}
