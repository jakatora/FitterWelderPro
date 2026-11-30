import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';

class PidSavedDrawingTile extends StatelessWidget {
  const PidSavedDrawingTile(
      {super.key, required this.item, required this.onTap});
  final Map<String, Object?> item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final register = (item['id'] as String).startsWith('register-');
    final updated = item['updated'];
    final date = updated is int && updated > 0
        ? MaterialLocalizations.of(context)
            .formatCompactDate(DateTime.fromMillisecondsSinceEpoch(updated))
        : null;
    return ListTile(
      leading: Icon(
          register ? Icons.table_chart_outlined : Icons.account_tree_outlined),
      title: Text(item['name'] as String,
          maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text([
        if (register) context.tr(pl: 'Wykaz projektu', en: 'Project register'),
        if (date != null) date,
      ].join(' · ')),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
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
  @override
  Widget build(BuildContext context) {
    final terms = query.trim().toLowerCase().split(RegExp(r'\s+'));
    final matches = widget.items.where((item) {
      final name = (item['name'] as String).toLowerCase();
      return terms.every(name.contains);
    }).toList();
    return Dialog(
      constraints: const BoxConstraints(maxWidth: 600),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 600),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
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
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: context.tr(
                      pl: 'Szukaj po nazwie pliku', en: 'Search by file name')),
              onChanged: (value) => setState(() => query = value),
            ),
          ),
          Flexible(
              child: matches.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(context.tr(
                          pl: 'Brak rysunków o takiej nazwie.',
                          en: 'No drawings match this name.')))
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: matches.length,
                      itemBuilder: (_, i) => PidSavedDrawingTile(
                          item: matches[i],
                          onTap: () => Navigator.pop(
                              context, matches[i]['id'] as String)))),
        ]),
      ),
    );
  }
}
