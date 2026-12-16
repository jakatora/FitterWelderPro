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

final invalidSheetCharacter =
    RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');

bool validSheetInput(String text) =>
    text.length <= 80 && !invalidSheetCharacter.hasMatch(text);

String? _label(String text) {
  final label = text.trim();
  return label.isNotEmpty && validSheetInput(label) ? label : null;
}

String? scanSheetSnapshot(String ref, Object? envelope, {String? correction}) {
  final label = printedScanSheet(envelope);
  final key = scanSheetKey(ref);
  if (key != null && correction != null) {
    final text = correction.trim();
    if (text.isNotEmpty && _label(text) == null) {
      throw const FormatException('Invalid sheet label');
    }
    // A deliberate blank must survive re-opening and ZIP restore. It is
    // different from a legacy project without a stored sheet snapshot.
    return jsonEncode([key, text, 'edited']);
  }
  return key == null || label == null ? null : jsonEncode([key, label]);
}

/// Export only a short sheet code, never arbitrary OCR text, a file name
/// or a delimiter that could start a spreadsheet cell.
String? cutSheetCaption(String? value,
    {required bool english, bool edited = false}) {
  if (value == null || value.length > 32) return null;
  final code = RegExp(
      r'^(?:[a-z]{1,3}|(?:[a-z]{1,4}-?)?\d+[a-z]?(?: *[./_-] *[a-z]{0,4}\d+[a-z]?){0,3}|\d+ (?:of|z|von) \d+)$',
      caseSensitive: false);
  if (!code.hasMatch(value)) return null;
  if (edited) {
    return english ? 'Corrected sheet · $value' : 'Arkusz po korekcie · $value';
  }
  return english ? 'Scanned sheet · $value' : 'Arkusz wg skanu · $value';
}

typedef ScanSheetSnapshot = ({String? label, bool edited});

ScanSheetSnapshot? savedScanSheet(Map<String, Object?> row) {
  if (row case {'scan_sheet': String data, 'scan_ref': String ref}
      when data.length <= 600) {
    try {
      final key = scanSheetKey(ref);
      return switch (jsonDecode(data)) {
        [String k, String text, 'edited']
            when k == key && validSheetInput(text) =>
          (label: _label(text), edited: true),
        [String k, String text] when k == key && _label(text) != null => (
            label: _label(text),
            edited: false
          ),
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }
  return null;
}
