import 'dart:convert';
import 'package:crypto/crypto.dart';

/// ZIP restore can change the local ID. The reading time and content
/// digest identify the same source independently of that ID.
String? scanSheetKey(String? ref) {
  if (ref == null) return null;
  try {
    if (jsonDecode(ref) case [String id, int created, String hash]
        when id.isNotEmpty && RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      return sha256
          .convert(utf8.encode(jsonEncode([created, hash])))
          .toString();
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// Only the printed sheet label survives with the CUT, never the source
/// photo, full title block or response. This is not a weld identifier.
String? printedScanSheet(Object? envelope) {
  if (envelope case {'result': {'titleBlock': {'sheet': final raw}}}
      when raw is String || raw is num) {
    return _label(raw.toString());
  }
  return null;
}

String? _label(String text) {
  final label = text.trim();
  if (label.isEmpty ||
      label.length > 80 ||
      RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(label)) {
    return null;
  }
  return label;
}

String? scanSheetSnapshot(String ref, Object? envelope) {
  final label = printedScanSheet(envelope);
  final key = scanSheetKey(ref);
  return key == null || label == null ? null : jsonEncode([key, label]);
}

/// Export only a short sheet code, never arbitrary OCR text, a file name
/// or a delimiter that could start a spreadsheet cell.
String? cutSheetCaption(String? value, {required bool english}) {
  if (value == null || value.length > 32) return null;
  final code = RegExp(
      r'^(?:[a-z]{1,3}|(?:[a-z]{1,4}-?)?\d+[a-z]?(?: *[./_-] *[a-z]{0,4}\d+[a-z]?){0,3}|\d+ (?:of|z|von) \d+)$',
      caseSensitive: false);
  if (!code.hasMatch(value)) return null;
  return english ? 'Scanned sheet · $value' : 'Arkusz wg skanu · $value';
}

String? savedScanSheet(Map<String, Object?> row) {
  if (row case {'scan_sheet': String data, 'scan_ref': String ref}
      when data.length <= 600) {
    try {
      if (jsonDecode(data) case [String key, String text]
          when key == scanSheetKey(ref)) {
        return _label(text);
      }
    } on FormatException {
      return null;
    }
  }
  return null;
}
