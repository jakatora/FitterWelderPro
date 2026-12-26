import 'dart:convert';
import 'package:crypto/crypto.dart';

/// Same source across copies, even if its local title changes.
/// Identifies the sheet, not its approval status or the contents of an edit.
String pidSheetFingerprint(String id) =>
    sha256.convert(utf8.encode(id)).toString().toUpperCase();

String pidArchiveCode(String id) => pidSheetFingerprint(id).substring(0, 10);
