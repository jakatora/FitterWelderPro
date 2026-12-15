import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:image/image.dart' show JpegDecoder;
import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';

/// One local draft the author chose to keep on this device.
class BoardPostDraft {
  const BoardPostDraft(
      {required this.text,
      required this.requestId,
      this.photo,
      this.isQuestion = false});
  final String text;
  final String requestId;
  final bool isQuestion;
  final Uint8List? photo;

  static String _key(LocalRecordOwner owner) =>
      'board_post_draft_v1_${owner.key}';

  static Uint8List? _readPhoto(Object? data, Object? digest) {
    if (data is! String || data.isEmpty || data.length > 480000) return null;
    try {
      final bytes = base64Decode(data);
      if (bytes.length < 4 ||
          bytes[bytes.length - 2] != 0xff ||
          bytes.last != 0xd9 ||
          !JpegDecoder().isValidFile(bytes)) {
        return null;
      }
      // Drafts from before the checksum was added remain readable.
      if (digest != null && digest != sha256.convert(bytes).toString()) {
        return null;
      }
      return bytes;
    } catch (_) {
      // A broken attachment must not also cost the author their text.
      return null;
    }
  }

  static BoardPostDraft? _decode(LocalRecordOwner owner, Object? raw) {
    if (raw == null) return null;
    Object? row;
    if (raw is String) {
      try {
        row = jsonDecode(raw);
      } on FormatException {
        // Never show raw JSON, internal keys or base64 in the editor.
      }
    }
    if (row is! Map<String, dynamic>) {
      throw DamagedBoardDraft._(owner, raw, '', null);
    }
    final text = row['text'];
    final id = row['requestId'];
    final question = row['isQuestion'] == true;
    final attached = row['photo'] != null || row['photoSha256'] != null;
    final photo = _readPhoto(row['photo'], row['photoSha256']);
    if (text is! String ||
        id is! String ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id) ||
        (attached && photo == null) ||
        (text.trim().isEmpty && photo == null)) {
      throw DamagedBoardDraft._(
          owner, raw, text is String ? text : '', photo, question);
    }
    return BoardPostDraft(
        text: text, requestId: id, photo: photo, isQuestion: question);
  }

  static Future<BoardPostDraft?> read(LocalRecordOwner owner) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    return _decode(owner, prefs.get(_key(owner)));
  }

  // The network idempotency key may survive a whitespace edit. It is
  // not a revision number for the local text and attachment.
  bool _matches(BoardPostDraft? stored) =>
      stored != null &&
      stored.requestId == requestId &&
      stored.text == text &&
      stored.isQuestion == isQuestion &&
      listEquals(stored.photo, photo);

  Future<bool> isSaved(LocalRecordOwner owner) async =>
      _matches(await read(owner));

  // Check and submit the preference write before yielding. Separate composers
  // cannot replace or remove a newer local draft that they never opened.
  static Future<void> replace(LocalRecordOwner owner, BoardPostDraft? expected,
      BoardPostDraft? next) async {
    final prefs = await SharedPreferences.getInstance();
    owner.requireCurrent();
    final key = _key(owner);
    final raw = prefs.get(key);
    if (expected == null
        ? raw != null
        : !expected._matches(_decode(owner, raw))) {
      throw StateError('The saved draft has changed');
    }
    return _write(prefs, key, next);
  }

  static Future<void> _write(
      SharedPreferences prefs, String key, BoardPostDraft? next) async {
    try {
      final ok = next == null
          ? await prefs.remove(key)
          : await prefs.setString(
              key,
              jsonEncode({
                'text': next.text,
                'requestId': next.requestId,
                if (next.isQuestion) 'isQuestion': true,
                if (next.photo != null) ...{
                  'photo': base64Encode(next.photo!),
                  'photoSha256': sha256.convert(next.photo!).toString(),
                },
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

/// A failed read does not modify the device. Only explicit recovery or
/// confirmed removal may replace this exact snapshot in its original session.
class DamagedBoardDraft implements Exception {
  DamagedBoardDraft._(this._owner, this._raw, this.text, this.photo,
      [this._isQuestion = false]);
  final bool _isQuestion;

  final LocalRecordOwner _owner;
  final Object _raw;
  final String text;
  final Uint8List? photo;

  bool get canRecover => text.trim().isNotEmpty || photo != null;

  // A legacy JPEG may have valid headers but unreadable pixels.
  DamagedBoardDraft withoutPhoto() =>
      DamagedBoardDraft._(_owner, _raw, text, null, _isQuestion);

  Future<void> recover(String newId) {
    if (!canRecover) throw StateError('Nothing to recover');
    return _resolve(BoardPostDraft(
        text: text, requestId: newId, photo: photo, isQuestion: _isQuestion));
  }

  Future<void> discard() => _resolve(null);

  Future<void> _resolve(BoardPostDraft? next) async {
    final prefs = await SharedPreferences.getInstance();
    _owner.requireCurrent();
    final key = BoardPostDraft._key(_owner);
    final current = prefs.get(key);
    final previous = _raw;
    if (current is List && previous is List
        ? !listEquals(current, previous)
        : current != previous) {
      throw StateError('Draft changed during recovery');
    }
    await BoardPostDraft._write(prefs, key, next);
  }
}
