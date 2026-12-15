import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../theme/app_theme.dart';
import '../utils/clipboard_helper.dart';
import 'local_record_scope.dart';

extension CalculationTheme on BuildContext {
  ColorScheme? get _dark => Theme.of(this).brightness == Brightness.dark
      ? Theme.of(this).colorScheme
      : null;
  Color get calcText => _dark?.onSurface ?? kText;
  Color get calcTextSec => _dark?.onSurfaceVariant ?? kTextSec;
  Color get calcTextMut => _dark?.onSurfaceVariant ?? kTextMut;
  Color get calcBorder => _dark?.outlineVariant ?? kBorder;
  Color get calcBg => _dark?.surface ?? kBg;
  Color get calcCard => _dark?.surfaceContainerLow ?? kCard;
  Color get calcPass => _dark == null ? kPass : const Color(0xff92e2b1);
  Color get calcWarn => _dark == null ? kWarn : const Color(0xffffd18b);
  Color get calcFail => _dark == null ? kFail : const Color(0xffffa69c);
  Color get calcArc => _dark == null ? kArc : const Color(0xFF8EE6D7);
}

/// Show the same snapshot as the share action without opening another app.
class CalculationReportButton extends StatelessWidget {
  const CalculationReportButton(
      {super.key, required this.reportBuilder, this.session});
  final String Function()? reportBuilder;
  final LocalRecordSession? session;
  @override
  Widget build(BuildContext context) {
    final make = reportBuilder;
    final title = context.tr(pl: 'Podgląd wyniku', en: 'Preview result');
    return IconButton(
        key: const ValueKey('calculation-report'),
        tooltip: title,
        icon: const Icon(Icons.summarize_outlined),
        onPressed: make == null
            ? null
            : () {
                final owner = session ?? LocalRecordSession.capture();
                if (!owner.isCurrent) return;
                FocusScope.of(context).unfocus();
                final report = make();
                showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    builder: (_) => LocalRecordScope(
                          originSession: owner,
                          restartOnAccountChange: false,
                          builder: (context, current) => _ReportSheet(
                              title: title, report: report, session: current),
                        ));
              });
  }
}

class _ReportSheet extends StatefulWidget {
  const _ReportSheet(
      {required this.title, required this.report, required this.session});
  final String title;
  final String report;
  final LocalRecordSession session;

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  bool? _copied;
  bool _busy = false;

  Future<void> _copy() async {
    if (_busy || !widget.session.isCurrent) return;
    setState(() => _busy = true);
    final ok =
        await copyToClipboard(context, widget.report, showFeedback: false);
    if (!mounted || !widget.session.isCurrent) return;
    setState(() {
      _busy = false;
      _copied = ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final header = Row(children: [
      Expanded(
          child: Text(widget.title,
              style: Theme.of(context).textTheme.titleMedium)),
      IconButton(
          key: const ValueKey('calculation-close'),
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop()),
    ]);
    final body = SingleChildScrollView(
        padding: const EdgeInsets.only(right: 8, bottom: 12),
        child: SelectableText(widget.report,
            style: TextStyle(
                height: 1.45, color: context.calcText, fontSize: 15)));
    final copy = FilledButton.icon(
        key: const ValueKey('calculation-copy'),
        onPressed: _busy ? null : _copy,
        icon: Icon(_copied == true ? Icons.check : Icons.copy_outlined),
        label: Text(switch (_copied) {
          true => context.tr(pl: 'Skopiowano', en: 'Copied'),
          false =>
            context.tr(pl: 'Nie skopiowano. Ponów', en: 'Copy failed. Retry'),
          null => context.tr(pl: 'Kopiuj wynik', en: 'Copy result'),
        }));
    return FractionallySizedBox(
        heightFactor: .88,
        child: SafeArea(
            child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [header, const Divider(), Expanded(child: body), copy],
          ),
        )));
  }
}
