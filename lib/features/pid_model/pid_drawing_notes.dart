import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_project.dart';

class PidDrawingNotes extends StatefulWidget {
  const PidDrawingNotes({super.key, required this.notes, required this.onOpen});
  final List<PidNote> notes;
  final ValueChanged<PidNote> onOpen;
  @override
  State<PidDrawingNotes> createState() => _PidDrawingNotesState();
}

class _PidDrawingNotesState extends State<PidDrawingNotes> {
  String query = '';
  int limit = 18;
  @override
  Widget build(BuildContext context) {
    if (widget.notes.isEmpty) return const SizedBox.shrink();
    final pl = context.language == AppLanguage.pl;
    String tr(String pol, String en) => context.tr(pl: pol, en: en);
    final term = query.toLowerCase().trim();
    final matches = widget.notes
        .where((n) =>
            term.isEmpty ||
            n.text.toLowerCase().contains(term) ||
            (n.caption(pl)?.toLowerCase().contains(term) ?? false))
        .toList();
    int rank(PidNote n) => term.isNotEmpty && n.text.toLowerCase() == term
        ? 2
        : n.caption(pl) != null
            ? 1
            : 0;
    matches.sort((a, b) {
      final byRank = rank(b).compareTo(rank(a));
      if (byRank != 0) return byRank;
      final byLine = a.box.top.compareTo(b.box.top);
      return byLine != 0 ? byLine : a.box.left.compareTo(b.box.left);
    });
    return ExpansionTile(
        title: Text(tr('Opisy z rysunku', 'Drawing descriptions')),
        leading: const Icon(Icons.translate),
        children: [
          if (widget.notes.length > 18)
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: TextField(
                    key: const ValueKey('pid-find-drawing-text'),
                    decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        labelText: tr('Szukaj oznaczenia lub opisu', 'Find a tag or description')),
                    onChanged: (v) => setState(() {
                          query = v;
                          limit = 18;
                        }))),
          if (matches.isEmpty)
            Padding(
                padding: const EdgeInsets.all(12),
                child: Text(tr('Brak pasujących opisów.', 'No matching descriptions.'))),
          for (final n in matches.take(limit))
            ListTile(
                title: Text(n.caption(pl) ?? n.text),
                subtitle: Text(n.caption(pl) != null
                    ? n.text
                    : n.pdfText
                        ? tr('Warstwa tekstowa PDF', 'PDF text layer')
                        : tr('Oryginał · brak tłumaczenia', 'Original · no translation available')),
                trailing: const Icon(Icons.my_location, size: 18),
                onTap: () => widget.onOpen(n)),
          if (matches.length > limit)
            TextButton(
                onPressed: () => setState(() => limit += 30),
                child: Text(tr('Pokaż kolejne (${matches.length - limit})',
                    'Show more (${matches.length - limit})')))
        ]);
  }
}
