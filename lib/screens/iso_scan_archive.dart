import 'package:flutter/material.dart';
import '../database/iso_scan_dao.dart';
import '../i18n/app_language.dart';
import '../services/iso_scanner_ai.dart';
import '../utils/search_text.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

class StoredIsoReading {
  StoredIsoReading(this.record) {
    final result = record.envelope?['result'];
    final header = result is Map ? result['titleBlock'] : null;
    titleBlock =
        AiTitleBlock.fromJson(header is Map<String, dynamic> ? header : null);
    final d = DateTime.fromMillisecondsSinceEpoch(record.createdAt);
    String two(int v) => v.toString().padLeft(2, '0');
    date =
        '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    final fields = [
      record.name,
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
  late final AiTitleBlock titleBlock;
  late final String date;
  late final String search;

  String title(BuildContext context) => (record.name ?? '').trim().isNotEmpty
      ? record.name!.trim()
      : titleBlock.lineNumber ??
          titleBlock.drawingNumber ??
          context.tr(pl: 'Skan bez nazwy', en: 'Unnamed scan');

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

  String details(BuildContext context) => [drawing(context), edition(context)]
      .where((part) => part.isNotEmpty)
      .join(' · ');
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
  static final _qualifier = RegExp(
    r'\b(rew(?:izja)?|rev(?:ision)?|arkusz|sheet)\.?\s+([\w]+(?:[./-][\w]+)*)',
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
        words = foldSearchText(plain)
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
      return words.every(r.search.contains) &&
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
                              pl: 'Linia, rysunek, rewizja…',
                              en: 'Line, drawing, revision…'),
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
