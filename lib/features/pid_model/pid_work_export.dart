import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import '../../services/write_selected_file.dart';

/// Only these display fields can reach the file. No sheet name, account,
/// anchor, photo, hidden reference or unchecked memo is serialized.
typedef PidWorkRow = ({
  String title,
  String place,
  String status,
  String fluid,
  String note,
});

String _cell(String text) {
  final clean = text
      .replaceAll('\u00a0', ' ')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ')
      .trim();
  final dangerous =
      RegExp(r'^[\s\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFEFF]*[=+@\-＝＋＠－]');
  final value = dangerous.hasMatch(clean) ? "'$clean" : clean;
  return '"${value.replaceAll('"', '""')}"';
}

Uint8List pidWorkCsv(List<PidWorkRow> rows, {required bool polish}) {
  if (rows.isEmpty) throw const FormatException('empty report');
  final notes = rows.any((row) => row.note.isNotEmpty);
  final output = StringBuffer('\uFEFF');
  void line(List<String> cells) {
    output.write(cells.map(_cell).join(polish ? ';' : ','));
    output.write('\r\n');
  }

  line(polish
      ? [
          'Element',
          'Położenie na arkuszu',
          'Stan pracy',
          'Kod medium',
          if (notes) 'Notatka'
        ]
      : [
          'Item',
          'Position on sheet',
          'Work status',
          'Fluid code',
          if (notes) 'Note'
        ]);
  for (final row in rows) {
    line([row.title, row.place, row.status, row.fluid, if (notes) row.note]);
  }
  return Uint8List.fromList(utf8.encode(output.toString()));
}

Future<bool> savePidWorkCsv(
  List<PidWorkRow> rows, {
  required bool polish,
  required bool Function() current,
  required Future<void> Function() verify,
}) async {
  if (!current()) return false;
  final bytes = pidWorkCsv(rows, polish: polish);
  await verify();
  if (!current()) return false;
  final desktop =
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
  final stamp =
      DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-');
  final destination = await FilePicker.platform.saveFile(
    dialogTitle: polish ? 'Zapisz wykaz prac' : 'Save work log',
    fileName: 'PID_${polish ? "prace" : "work"}_$stamp.csv',
    type: FileType.custom,
    allowedExtensions: const ['csv'],
    bytes: desktop ? null : bytes,
  );
  if (destination == null || !current()) return false;
  if (!desktop) return true;
  await verify();
  if (!current()) return false;
  return writeSelectedFile(destination, bytes, canDeliver: current);
}
