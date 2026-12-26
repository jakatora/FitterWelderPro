import 'dart:ui' as ui;
import '../../database/local_record_owner.dart';
import '../../widgets/account_session_popup.dart';
import 'pid_sheet_code.dart';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';

import 'pid_project.dart';

part 'pid_source_comparison.dart';

// The camera plug-in generates UUIDs (sometimes with a decimal suffix).
// Keep the full source name in storage, search and the title dialog.
final _cameraName = RegExp(
    r'^(?:scaled_|image_picker_?)?([0-9a-f]{6})[0-9a-f]{2}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\d*\.(?:jpe?g|png|heic)$',
    caseSensitive: false);

String pidDisplayName(BuildContext context, String file, String? personal) {
  if (personal != null && personal.isNotEmpty) return personal;
  final match = _cameraName.firstMatch(file);
  if (match == null) return file;
  final code = match[1]!.toUpperCase();
  return context.tr(pl: 'Zdjęcie · $code', en: 'Photo · $code');
}

/// The same filename can be reused for several issues of a sheet. The
/// import date says nothing about which revision is approved. Use a short
/// code tied to the complete sheet ID (including PDF page and DEXPI link).
Map<String, String> pidDuplicateCodes(
    BuildContext context, List<Map<String, Object?>> items) {
  final groups = <String, List<String>>{};
  for (final item in items) {
    final key = _groupTitle(context, item);
    (groups[key] ??= []).add(item['id'] as String);
  }
  final hashes = <String, String>{
    for (final group in groups.values)
      if (group.length > 1)
        for (final id in group) id: pidSheetFingerprint(id)
  };
  final used = <String, int>{};
  for (final value in hashes.values) {
    final prefix = value.substring(0, 6);
    used[prefix] = (used[prefix] ?? 0) + 1;
  }
  return hashes.map((id, value) {
    final prefix = value.substring(0, 6);
    if (used[prefix] == 1) return MapEntry(id, prefix);
    var n = 7;
    while (n < value.length &&
        hashes.entries.any(
            (e) => e.key != id && e.value.startsWith(value.substring(0, n)))) {
      n++;
    }
    return MapEntry(id, value.substring(0, n));
  });
}

String _groupTitle(BuildContext context, Map<String, Object?> item) =>
    pidDisplayName(
            context, item['name'] as String, item['personalTitle'] as String?)
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');

typedef PidComparisonSheet = ({String id, String file, String code});

Map<String, List<PidComparisonSheet>> pidComparisonGroups(BuildContext context,
    List<Map<String, Object?>> items, Map<String, String> codes) {
  final groups = <String, List<PidComparisonSheet>>{};
  for (final item in items) {
    final id = item['id'] as String;
    final code = codes[id];
    if (code == null ||
        item['origin'] == 'dexpi' ||
        item['origin'] == 'register' ||
        id.startsWith('register-')) {
      continue;
    }
    (groups[_groupTitle(context, item)] ??= [])
        .add((id: id, file: item['name'] as String, code: code));
  }
  return {
    for (final group in groups.values)
      if (group.length > 1)
        for (final sheet in group) sheet.id: group,
  };
}

class PidTitleDialog extends StatefulWidget {
  const PidTitleDialog({super.key, required this.file, this.current});
  final String file;
  final String? current;
  @override
  State<PidTitleDialog> createState() => _PidTitleDialogState();
}

class _PidTitleDialogState extends State<PidTitleDialog> {
  late final _title = TextEditingController(text: widget.current);
  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = _title.text.trim();
    final changed = text != (widget.current ?? '');
    void save() => Navigator.pop(context, text);
    final room = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final short = room < 280;
    return AlertDialog(
      contentPadding: short ? const EdgeInsets.fromLTRB(16, 10, 16, 0) : null,
      actionsPadding: short
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 4)
          : null,
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      scrollable: true,
      title: short
          ? null
          : Text(context.tr(pl: 'Moja nazwa rysunku', en: 'My drawing title'),
              style: Theme.of(context).textTheme.titleMedium),
      content: SizedBox(
          width: 420,
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('pid-title-input'),
                  controller: _title,
                  maxLength: PidStore.maxTitleLength,
                  textInputAction: TextInputAction.done,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) {
                    if (changed) save();
                  },
                  decoration: InputDecoration(
                    counterText: short ? '' : null,
                    labelText: context.tr(pl: 'Nazwa', en: 'Title'),
                    hintText: context.tr(
                        pl: 'np. Hala 3 · CW-12', en: 'e.g. Hall 3 · CW-12'),
                    suffixIcon: _title.text.isEmpty
                        ? null
                        : IconButton(
                            key: const Key('pid-title-clear'),
                            tooltip: context.tr(
                                pl: 'Wyczyść nazwę', en: 'Clear title'),
                            onPressed: () => setState(_title.clear),
                            icon: const Icon(Icons.clear)),
                  ),
                ),
                if (!short)
                  Text(text.isEmpty && widget.current != null
                      ? context.tr(
                          pl: 'Po zapisaniu wróci nazwa domyślna.',
                          en: 'Saving restores the default title.')
                      : context.tr(
                          pl: 'Tylko w Twojej historii na tym urządzeniu. Plik i kopia ZIP zachowają nazwę źródłową.',
                          en: 'Only in your history on this device. The file and ZIP backup keep the original name.')),
                if (!short) ...[
                  const SizedBox(height: 12),
                  if (_cameraName.hasMatch(widget.file))
                    Text(pidDisplayName(context, widget.file, null),
                        style: Theme.of(context).textTheme.bodySmall)
                  else
                    SelectableText(widget.file,
                        style: Theme.of(context).textTheme.bodySmall),
                ],
              ])),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
        FilledButton(
            key: const Key('pid-title-save'),
            onPressed: changed ? save : null,
            child: Text(context.tr(pl: 'Zapisz', en: 'Save'))),
      ],
    );
  }
}

String _shortFileName(
    BuildContext context, String title, TextStyle? style, double width) {
  final measure = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1);
  bool fits(String candidate) {
    measure.text = TextSpan(text: candidate, style: style);
    measure.layout(maxWidth: width);
    return !measure.didExceedMaxLines;
  }

  try {
    if (fits(title)) return title;
    final chars = title.characters;
    var low = 1, high = chars.length - 1;
    String shorten(int count) {
      final end = (count * 0.55).ceil();
      return '${chars.take(count - end)}…${chars.takeLast(end)}';
    }

    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (fits(shorten(mid))) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return shorten(low);
  } finally {
    measure.dispose();
  }
}

/// Disambiguate local titles with the actual source, never with an inferred
/// revision. Camera captures retain their short display code.
class PidSourceName extends StatelessWidget {
  const PidSourceName(this.file, {super.key});

  final String file;

  @override
  Widget build(BuildContext context) {
    final text = pidDisplayName(context, file, null);
    final style = Theme.of(context).textTheme.bodyMedium;
    return LayoutBuilder(builder: (context, area) {
      final visible = _shortFileName(context, text, style, area.maxWidth);
      return Tooltip(
        message: text,
        child: Text(visible,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            semanticsLabel: text,
            style: style),
      );
    });
  }
}

class PidSavedDrawingTile extends StatelessWidget {
  const PidSavedDrawingTile(
      {super.key,
      required this.item,
      required this.onOpen,
      this.duplicateCode,
      this.matchingCode,
      this.peers});
  final String? duplicateCode, matchingCode;
  final List<PidComparisonSheet>? peers;
  final Map<String, Object?> item;
  final ValueChanged<String>? onOpen;

  Future<void> _compare(BuildContext context) async {
    final id = await comparePidSources(context, peers!, item['id'] as String);
    if (id != null && context.mounted) onOpen?.call(id);
  }

  @override
  Widget build(BuildContext context) {
    final register = (item['id'] as String).startsWith('register-');
    final file = item['name'] as String;
    final personal = item['personalTitle'] as String?;
    final label = pidDisplayName(context, file, personal);
    final updated = item['updated'];
    final date = updated is int && updated > 0
        ? DateTime.fromMillisecondsSinceEpoch(updated)
        : null;
    final camera = _cameraName.hasMatch(file);
    final pdf =
        RegExp(r'^(.+\.pdf) · (?:strona|page) (\d+/\d+)$', caseSensitive: false)
            .firstMatch(file);
    final pl = context.language == AppLanguage.pl;
    String two(int value) => value.toString().padLeft(2, '0');
    final meta = [
      if (duplicateCode != null)
        context.tr(
            pl: 'Ta sama nazwa · #${matchingCode ?? duplicateCode}',
            en: 'Same title · #${matchingCode ?? duplicateCode}'),
      if (duplicateCode == null && matchingCode != null) '#$matchingCode',
      if (register) context.tr(pl: 'Wykaz projektu', en: 'Project register'),
      if (pdf != null) context.tr(pl: 'Strona ${pdf[2]}', en: 'Page ${pdf[2]}'),
      if (date != null)
        [
          if (pl)
            '${two(date.day)}.${two(date.month)}.${date.year}'
          else
            MaterialLocalizations.of(context).formatCompactDate(date),
          if (camera || duplicateCode != null)
            pl
                ? '${two(date.hour)}:${two(date.minute)}'
                : TimeOfDay.fromDateTime(date).format(context)
        ].join(' · '),
    ];
    return LayoutBuilder(builder: (context, box) {
      final compact =
          box.maxWidth < 400 || MediaQuery.textScalerOf(context).scale(14) > 18;
      final title = personal ?? pdf?[1] ?? label;
      final style = Theme.of(context)
          .textTheme
          .bodyLarge
          ?.copyWith(fontWeight: FontWeight.w600);
      // Keep at least the revision and the full extension visible on narrow phones.
      return ListTile(
        contentPadding: EdgeInsets.symmetric(horizontal: compact ? 10 : 16),
        leading: compact
            ? null
            : Icon(register
                ? Icons.table_chart_outlined
                : camera
                    ? Icons.photo_camera_outlined
                    : Icons.account_tree_outlined),
        title: Tooltip(
            message: personal == null ? file : '$personal\n$file',
            child: personal != null || camera || !title.contains('.')
                ? Text(title,
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: style)
                : LayoutBuilder(builder: (context, area) {
                    final visible =
                        _shortFileName(context, title, style, area.maxWidth);
                    return Text(visible,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                        semanticsLabel: title);
                  })),
        subtitle: meta.isEmpty
            ? null
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (duplicateCode != null &&
                    personal != null &&
                    personal != file)
                  PidSourceName(pdf?[1] ?? file),
                Wrap(spacing: 12, children: [
                  for (final label in meta)
                    Text(label,
                        style: label == meta.first && duplicateCode != null
                            ? Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.w700)
                            : Theme.of(context).textTheme.bodySmall),
                ]),
              ]),
        trailing: peers == null
            ? const Icon(Icons.chevron_right)
            : IconButton(
                key: ValueKey('pid-compare-${item['id']}'),
                tooltip:
                    context.tr(pl: 'Porównaj zdjęcia', en: 'Compare photos'),
                icon: const Icon(Icons.compare_outlined),
                onPressed: onOpen == null ? null : () => _compare(context)),
        onTap: onOpen == null ? null : () => onOpen!(item['id'] as String),
      );
    });
  }
}

class PidSavedDrawings extends StatefulWidget {
  const PidSavedDrawings(this.items, {super.key});
  final List<Map<String, Object?>> items;

  @override
  State<PidSavedDrawings> createState() => _PidSavedDrawingsState();
}

class _PidSavedDrawingsState extends State<PidSavedDrawings> {
  String query = '';
  final _codes = <String, String>{};
  @override
  void didUpdateWidget(PidSavedDrawings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items != oldWidget.items) _codes.clear();
  }

  @override
  Widget build(BuildContext context) {
    final codes = pidDuplicateCodes(context, widget.items);
    final groups = pidComparisonGroups(context, widget.items, codes);
    final text = query.trim().toLowerCase();
    final archive = RegExp(
            r'^pid_([a-f0-9]{10})_\d{4}-\d{2}-\d{2}t\d{2}-\d{2}-\d{2}.*\.zip$')
        .firstMatch(text);
    final terms =
        archive == null ? text.split(RegExp(r'\s+')) : ['#${archive[1]}'];
    final codePattern = RegExp(r'^#?[a-f0-9]{6,10}$');
    final byCode = terms.any(codePattern.hasMatch);
    final matching = <String, String>{};
    final matches = widget.items.where((item) {
      final file = item['name'] as String;
      final id = item['id'] as String;
      final haystack = [
        file,
        pidDisplayName(context, file, null),
        if (item['personalTitle'] case final String title) title
      ].join(' ').toLowerCase();
      final code = byCode && !id.startsWith('register-')
          ? _codes.putIfAbsent(id, () => pidArchiveCode(id))
          : null;
      return terms.every((term) {
        if (code != null && codePattern.hasMatch(term)) {
          if (code.toLowerCase().startsWith(term.replaceFirst('#', ''))) {
            matching[id] = code;
            return true;
          }
          if (term.startsWith('#')) return false;
        }
        return haystack.contains(term) ||
            (codes[id] != null && '#${codes[id]}'.toLowerCase().contains(term));
      });
    }).toList();
    return Dialog(
      constraints: const BoxConstraints(maxWidth: 600),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 600),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (MediaQuery.viewInsetsOf(context).bottom == 0 &&
              MediaQuery.sizeOf(context).height > 420)
            ListTile(
              title: Text(
                  context.tr(pl: 'Zapisane rysunki', en: 'Saved drawings'),
                  style: Theme.of(context).textTheme.titleLarge),
              trailing: IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: context.tr(pl: 'Zamknij', en: 'Close'),
                  onPressed: () => Navigator.pop(context)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: TextField(
              key: const Key('pid-history-search'),
              decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: context.tr(
                      pl: 'Nazwa, plik lub kod', en: 'Title, file or code')),
              onChanged: (value) => setState(() => query = value),
            ),
          ),
          Flexible(
              child: matches.isEmpty
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Text(context.tr(
                          pl: 'Brak rysunków o takiej nazwie.',
                          en: 'No drawings match this name.')))
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: matches.length,
                      itemBuilder: (_, i) => PidSavedDrawingTile(
                          item: matches[i],
                          duplicateCode: codes[matches[i]['id']],
                          matchingCode: matching[matches[i]['id']],
                          peers: groups[matches[i]['id']],
                          onOpen: (id) => Navigator.pop(context, id)))),
        ]),
      ),
    );
  }
}
