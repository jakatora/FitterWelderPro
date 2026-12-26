import 'package:flutter/material.dart';
import '../database/iso_scan_dao.dart';
import '../i18n/app_language.dart';
import '../services/iso_scanner_ai.dart';
import '../utils/search_text.dart';
import '../utils/decimal_parse.dart';
import '../services/scan_outputs.dart' show scanWithSegmentIds;
import 'scan_review_screen.dart' show ScanReviewScreen;
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

class StoredIsoReading {
  factory StoredIsoReading.fromDraft(IsoScanRecord row, ScanCutDraft? draft) {
    try {
      if (draft != null && draft.ref != row.projectRef) {
        return StoredIsoReading(row, invalidReview: true);
      }
      final inputs = draft?.inputs;
      if (inputs == null) return StoredIsoReading(row);
      final original =
          scanWithSegmentIds(AiScanResult.fromEnvelope(row.envelope!));
      final edits = ScanReviewScreen.decodeDraft(inputs, original);
      return StoredIsoReading(row,
          identification: edits.identification, reviewed: edits.directions.apply(edits.scan).segments);
    } catch (_) {
      return StoredIsoReading(row, invalidReview: true);
    }
  }

  StoredIsoReading(this.record,
      {Map<String, String> identification = const {},
      this.invalidReview = false,
      this.reviewed}) {
    final envelope = record.envelope;
    final result = envelope?['result'];
    // Only ISO dimensions, never pipe diameters, projections or CUT lengths.
    final raw = result is Map ? result['segments'] : null;
    final values =
        reviewed?.where((s) => !s.auxiliary).map((s) => s.dimensionMm) ??
            (raw is List ? raw : const [])
                .whereType<Map>()
                .where((s) => s['auxiliary'] != true)
                .map<Object?>((s) => s['dimensionMm']);
    dimensions = invalidReview
        ? const []
        : values
            .whereType<num>()
            .where((n) => n.isFinite && n > 0)
            .map((n) => n.toDouble())
            .toList();
    offline = envelope?['localIso'] == true;
    final header = result is Map ? result['titleBlock'] : null;
    final data = <String, dynamic>{
      if (header is Map<String, dynamic>) ...header,
    };
    final original = AiTitleBlock.fromJson(data);
    // An explicitly cleared field must not fall back to the OCR value.
    const keys = {
      'line': 'lineNumber',
      'iso': 'drawingNumber',
      'revision': 'revision',
      'spec': 'pipeClass',
      'sheet': 'sheet'
    };
    for (final entry in keys.entries) {
      if (identification.containsKey(entry.key)) {
        data[entry.value] = identification[entry.key]!.trim();
      }
    }
    titleBlock = AiTitleBlock.fromJson(data);
    revisionCleared = original.revision != null && titleBlock.revision == null;
    sheetCleared = original.sheet != null && titleBlock.sheet == null;
    corrected = titleBlock.sheet != original.sheet ||
        titleBlock.lineNumber != original.lineNumber ||
        titleBlock.drawingNumber != original.drawingNumber ||
        titleBlock.revision != original.revision ||
        titleBlock.pipeClass != original.pipeClass;
    // The usual automatic name follows the line. Preserve user aliases.
    archiveName = record.name == original.lineNumber
        ? titleBlock.lineNumber
        : record.name;
    final d = DateTime.fromMillisecondsSinceEpoch(record.createdAt);
    String two(int v) => v.toString().padLeft(2, '0');
    date =
        '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    final fields = [
      archiveName,
      titleBlock.lineNumber,
      titleBlock.drawingNumber,
      titleBlock.revision,
      titleBlock.sheet,
      date
    ].whereType<String>().map(foldSearchText);
    search =
        fields.expand((field) => [field, field.replaceAll(' ', '')]).join(' ');
  }

  final IsoScanRecord record;
  late final String? archiveName;
  final bool invalidReview;
  final List<AiSegment>? reviewed;
  late final List<double> dimensions;
  late final bool offline;
  late final bool corrected;
  late final bool revisionCleared;
  late final bool sheetCleared;
  late final String date;
  late final String search;
  late final AiTitleBlock titleBlock;

  String? notice(BuildContext context) {
    if (invalidReview) {
      return context.tr(
          pl: 'Oryginał • błąd odczytu poprawek',
          en: 'Original • edits could not be read');
    }
    if (sheetCleared) {
      return context.tr(
          pl: 'Po korekcie • brak numeru arkusza',
          en: 'Edited • no sheet number');
    }
    if (revisionCleared) {
      return context.tr(
          pl: 'Po korekcie • brak rewizji', en: 'Edited • no revision');
    }
    return corrected ? context.tr(pl: 'Po korekcie', en: 'Edited') : null;
  }

  String title(BuildContext context) => (archiveName ?? '').trim().isNotEmpty
      ? archiveName!.trim()
      : titleBlock.lineNumber ?? titleBlock.drawingNumber ?? _fallback(context);

  String _fallback(BuildContext context) {
    if (!offline || dimensions.isEmpty) {
      return context.tr(pl: 'Skan bez nazwy', en: 'Unnamed scan');
    }
    final label = context.tr(pl: 'Szkic ISO', en: 'ISO draft');
    final sample = dimensions.take(2).map((mm) {
      final number = mm.toString().replaceFirst(RegExp(r'\.0$'), '');
      final localized = context.tr(pl: number.replaceAll('.', ','), en: number);
      return '$localized\u00a0mm';
    }).join(', ');
    if (dimensions.length == 1) return '$label · $sample';
    return '$label (${dimensions.length})\n$sample${dimensions.length > 2 ? '…' : ''}';
  }

  String drawing(BuildContext context) {
    final t = titleBlock;
    final caption = title(context);
    return [
      if (t.drawingNumber != null && t.drawingNumber != caption)
        t.drawingNumber,
      if (t.lineNumber != null &&
          t.lineNumber != caption &&
          !caption.split(RegExp(r'\s+')).contains(t.lineNumber))
        t.lineNumber,
    ].join(' · ');
  }

  String edition(BuildContext context) {
    final t = titleBlock;
    return [
      if (t.revision != null)
        context.tr(pl: 'Rew. ${t.revision}', en: 'Rev. ${t.revision}'),
      if (t.sheet != null)
        context.tr(pl: 'Arkusz ${t.sheet}', en: 'Sheet ${t.sheet}'),
    ].join(' · ');
  }

  String details(BuildContext context) => [
        drawing(context),
        edition(context),
        notice(context) ?? ''
      ].where((part) => part.isNotEmpty).join(' · ');
}

class IsoScanArchive extends StatefulWidget {
  const IsoScanArchive({super.key, required this.readings});
  final List<StoredIsoReading> readings;
  @override
  State<IsoScanArchive> createState() => _IsoScanArchiveState();
}

class _IsoScanArchiveState extends State<IsoScanArchive> {
  final query = TextEditingController();
  List<String> words = const [];
  final revisions = <String>[];
  final sheets = <String>[];
  final lengths = <double>[];
  static final _mm = RegExp(r'(?:^|\s)([0-9]+(?:[.,][0-9]+)?)\s*mm(?=\s|$)',
      caseSensitive: false);
  static final _qualifier = RegExp(
    r'\b(rew(?:izja)?|rev(?:ision)?|arkusz|sheet)\.?\s+(\w+(?:(?:\s*/\s*|[.-])\w+)*)',
    caseSensitive: false,
  );
  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  void filter(String value) => setState(() {
        revisions.clear();
        sheets.clear();
        final plain = value.replaceAllMapped(_qualifier, (m) {
          final isSheet =
              const {'arkusz', 'sheet'}.contains(m[1]!.toLowerCase());
          (isSheet ? sheets : revisions).add(foldSearchText(m[2]!));
          return ' ';
        });
        lengths.clear();
        final remaining = plain.replaceAllMapped(_mm, (m) {
          final length = parseDecimal(m[1]);
          if (length == null) return m[0]!;
          lengths.add(length);
          return ' ';
        });
        words = foldSearchText(remaining)
            .split(' ')
            .where((s) => s.isNotEmpty)
            .toList();
      });

  @override
  Widget build(BuildContext context) {
    final found = widget.readings.where((r) {
      final revision = foldSearchText(r.titleBlock.revision ?? '');
      final sheet = foldSearchText(r.titleBlock.sheet ?? '');
      final sheetNumber =
          foldSearchText((r.titleBlock.sheet ?? '').split('/').first);
      return (!r.invalidReview || (revisions.isEmpty && sheets.isEmpty)) &&
          lengths.every(r.dimensions.contains) &&
          words.every(r.search.contains) &&
          revisions.every((v) => revision == v) &&
          sheets.every((v) => sheet == v || sheetNumber == v);
    }).toList();
    return Scaffold(
      appBar: workshopAppBar(context,
          title: Text(context.tr(pl: 'Zapisane skany', en: 'Stored scans'))),
      body: SafeArea(
          child: WorkspaceBody(
              maxWidth: 760,
              child: ListView.builder(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                itemCount: found.isEmpty ? 2 : found.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: TextField(
                        controller: query,
                        textInputAction: TextInputAction.search,
                        onChanged: filter,
                        decoration: InputDecoration(
                          labelText: context.tr(
                              pl: 'Szukaj w skanach', en: 'Search scans'),
                          hintText: context.tr(
                              pl: 'Linia lub 900 mm', en: 'Line or 900 mm'),
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: query.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip:
                                      context.tr(pl: 'Wyczyść', en: 'Clear'),
                                  icon: const Icon(Icons.close),
                                  onPressed: () {
                                    query.clear();
                                    filter('');
                                  },
                                ),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    );
                  }
                  if (found.isEmpty) {
                    return Text(context.tr(
                        pl: 'Brak pasujących skanów.',
                        en: 'No matching scans.'));
                  }
                  final r = found[index - 1];
                  final drawing = r.drawing(context);
                  final edition = r.edition(context);
                  final theme = Theme.of(context);
                  return Card(
                    child: ListTile(
                      key: ValueKey(r.record.id),
                      minVerticalPadding: 12,
                      title: Text(r.title(context)),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (drawing.isNotEmpty) Text(drawing),
                          if (edition.isNotEmpty)
                            Text(edition,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w700)),
                          if (r.notice(context) case final note?)
                            Text(note,
                                style: theme.textTheme.bodySmall?.copyWith(
                                    color: r.invalidReview
                                        ? theme.colorScheme.error
                                        : theme.colorScheme.onSurfaceVariant)),
                          Text(r.date, style: theme.textTheme.bodySmall),
                        ],
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(context, r.record),
                    ),
                  );
                },
              ))),
    );
  }
}
