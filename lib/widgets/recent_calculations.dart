import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import '../services/calculation_history.dart';
import 'account_session_popup.dart';
import 'local_record_scope.dart';
import 'tool_registry.dart';

class RecentCalculations extends StatelessWidget {
  const RecentCalculations({super.key});
  @override
  Widget build(BuildContext context) =>
      LocalRecordScope(builder: (_, session) => _Panel(session));
}

class _Panel extends StatefulWidget {
  const _Panel(this.session);
  final LocalRecordSession session;
  @override
  State<_Panel> createState() => _PanelState();
}

class _PanelState extends State<_Panel> {
  List<CalculationRecord> _rows = const [];
  bool _expanded = false;
  int _revision = 0;
  @override
  void initState() {
    super.initState();
    CalculationHistory.changed.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    CalculationHistory.changed.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final tag = ++_revision;
    try {
      final rows = await CalculationHistory.read(widget.session);
      if (!mounted || tag != _revision || !widget.session.isCurrent) return;
      setState(() {
        _rows = rows.where((r) => toolById(r.tool) != null).toList();
        if (_rows.isEmpty) _expanded = false;
      });
    } catch (_) {
      if (mounted && tag == _revision) setState(() => _rows = const []);
    }
  }

  Future<void> _clear() async {
    if (!widget.session.isCurrent) return;
    final yes = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(
                    ctx.tr(pl: 'Wyczyścić historię?', en: 'Clear history?')),
                content: Text(ctx.tr(
                    pl: 'Usuniesz ostatnie obliczenia tego profilu na tym urządzeniu. Projekty pozostaną bez zmian.',
                    en: 'Remove recent calculations for this profile on this device. Projects will stay unchanged.')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(ctx.tr(pl: 'Anuluj', en: 'Cancel'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(ctx.tr(pl: 'Wyczyść', en: 'Clear'))),
                ]));
    if (yes != true || !mounted || !widget.session.isCurrent) return;
    try {
      await CalculationHistory.clear(widget.session);
    } catch (_) {
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie udało się wyczyścić historii.',
                en: 'Could not clear history.'))));
      }
    }
  }

  Widget _entry(CalculationRecord row) {
    final tool = toolById(row.tool)!;
    final theme = Theme.of(context);
    final title = switch (row.fields['tab']) {
      'purge' => context.tr(pl: 'Formowanie rur', en: 'Pipe purge'),
      'pressure' => context.tr(pl: 'Ciśnienie', en: 'Pressure'),
      'gas' => context.tr(pl: 'Zużycie gazu', en: 'Gas consumption'),
      _ when row.tool == 'heat_input' =>
        context.tr(pl: 'Energia liniowa', en: 'Heat input'),
      _ => tool.title(context),
    };
    final summary = context.tr(pl: row.pl, en: row.en).replaceAllMapped(
        RegExp(r'(\d) (kg|mm|m|L|s|V|A|kJ|J|bar|ppm|psi)\b'),
        (m) => '${m[1]}\u00a0${m[2]}');
    return InkWell(
        onTap: () {
          if (widget.session.isCurrent) {
            openTool(context, tool, calculation: row);
          }
        },
        child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 14),
            child: Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(title, style: theme.textTheme.titleSmall),
                    const SizedBox(height: 4),
                    Text(summary, style: theme.textTheme.bodyMedium),
                  ])),
              const Icon(Icons.chevron_right),
            ])));
  }

  @override
  Widget build(BuildContext context) {
    if (_rows.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Card(
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                  child: Row(children: [
                    Icon(Icons.history,
                        size: 21, color: theme.colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(
                            context.tr(
                                pl: 'Ostatnie obliczenia',
                                en: 'Recent calculations'),
                            style: theme.textTheme.titleMedium)),
                    const SizedBox(width: 6),
                    Text('${_rows.length}'),
                    Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                  ]))),
          for (final row in _rows.take(_expanded ? _rows.length : 1)) ...[
            const Divider(height: 1),
            _entry(row)
          ],
          if (_expanded)
            Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                    onPressed: _clear,
                    icon: const Icon(Icons.delete_outline),
                    label: Text(context.tr(
                        pl: 'Wyczyść historię', en: 'Clear history')))),
        ]));
  }
}
