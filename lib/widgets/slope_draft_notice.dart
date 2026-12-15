import 'dart:async';

import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../services/slope_draft.dart';
import 'local_record_scope.dart';

enum _Issue { read, save, stale, format }

class SlopeDraftController extends ChangeNotifier {
  SlopeDraftController(LocalRecordSession session)
      : _store = SlopeDraft(session) {
    _lifecycle = AppLifecycleListener(onPause: flush, onHide: flush);
    _load();
  }
  final SlopeDraft _store;
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  bool _closed = false, _busy = false, _dirty = false;
  int _revision = 0;
  _Issue? _issue;
  Map<String, String>? _offer, _pending;

  bool get _active => !_closed && _store.session.isCurrent;

  Future<void> _load() async {
    final revision = _revision;
    try {
      final data = await _store.read();
      if (!_active || revision != _revision) return;
      _offer = data;
      _issue = null;
    } catch (_) {
      if (!_active || revision != _revision) return;
      _issue = _Issue.read;
    }
    if (_active) notifyListeners();
  }

  /// A fresh edit always takes precedence over a delayed read or a tap
  /// awaiting verification. Copy only inputs before the form is disposed.
  void update(Map<String, String>? next) {
    if (!_active) return;
    _revision++;
    _busy = false;
    _offer = null;
    _issue = null;
    _pending = next;
    _dirty = true;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 350), flush);
    notifyListeners();
  }

  void flush() {
    _timer?.cancel();
    if (!_dirty || !_active) return;
    _dirty = false;
    _write();
  }

  Future<void> _write() async {
    final revision = _revision;
    try {
      await _store.replace(_pending);
      if (!_active || revision != _revision) return;
      _issue = null;
    } catch (error) {
      if (!_active || revision != _revision) return;
      _issue = error is SlopeDraftChanged
          ? _Issue.stale
          : error is FormatException
              ? _Issue.format
              : _Issue.save;
    }
    if (_active) notifyListeners();
  }

  Future<void> _choose(ValueChanged<Map<String, String>>? apply) async {
    final fields = _offer;
    if (!_active || _busy || fields == null) return;
    _busy = true;
    notifyListeners();
    final revision = _revision;
    try {
      if (apply == null) {
        await _store.replace(null);
      } else {
        await _store.verify();
      }
      if (!_active || revision != _revision) return;
      _offer = null;
      _issue = null;
      apply?.call(fields);
    } catch (error) {
      if (!_active || revision != _revision) return;
      if (error is SlopeDraftChanged) _offer = null;
      _issue = error is SlopeDraftChanged ? _Issue.stale : _Issue.read;
    } finally {
      if (_active && revision == _revision) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    flush();
    _closed = true;
    _lifecycle.dispose();
    super.dispose();
  }
}

class SlopeDraftNotice extends StatelessWidget {
  const SlopeDraftNotice(
      {super.key, required this.controller, required this.onRestore});
  final SlopeDraftController controller;
  final ValueChanged<Map<String, String>> onRestore;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final draft = controller._offer;
        final issue = controller._issue;
        if (!controller._active || (draft == null && issue == null)) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        String tr(String pl, String en) => context.tr(pl: pl, en: en);
        String number(String input) =>
            tr(input.replaceAll('.', ','), input.replaceAll(',', '.'));
        String slope(String input) {
          final text = number(input.trim());
          if (text.endsWith(':')) return '$text…';
          return text.contains(RegExp('[:%]')) ? text : '$text%';
        }

        final message = switch (issue) {
          _Issue.read =>
            tr('Nie udało się otworzyć szkicu.', 'Could not open the draft.'),
          _Issue.save =>
            tr('Nie udało się zapisać szkicu.', 'Could not save the draft.'),
          _Issue.stale => tr('Szkic zmienił się. Otwórz kalkulator ponownie.',
              'Draft changed. Reopen the calculator.'),
          _Issue.format => tr(
              'Szkic nie został zapisany. Sprawdź wpisane liczby.',
              'Draft not saved. Check the numbers entered.'),
          null => tr('Dokończyć obliczenie?', 'Continue calculation?'),
        };
        return Container(
          key: const ValueKey('slope-draft'),
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          decoration: BoxDecoration(
            color:
                issue == null ? colors.primaryContainer : colors.errorContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Semantics(
                liveRegion: issue != null,
                child: Text(message,
                    style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: issue == null
                            ? colors.onPrimaryContainer
                            : colors.onErrorContainer))),
            if (issue == null && draft != null) ...[
              const SizedBox(height: 4),
              Wrap(spacing: 12, runSpacing: 4, children: [
                for (final item in [
                  if (draft['length']!.trim().isNotEmpty)
                    "${tr('Rzut', 'Run')} ${number(draft['length']!)}\u00a0mm",
                  if (draft['rise']!.trim().isNotEmpty)
                    "${tr('Wznios', 'Rise')} ${number(draft['rise']!)}\u00a0mm",
                  if (draft['slope']!.trim().isNotEmpty)
                    "${tr('Spadek', 'Slope')} ${slope(draft['slope']!)}",
                  if (draft['start']!.trim().isNotEmpty)
                    "${tr('Rzędna', 'Elevation')} ${number(draft['start']!)}\u00a0m",
                ])
                  Text(item,
                      style: TextStyle(color: colors.onPrimaryContainer)),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 4, children: [
                FilledButton(
                    key: const ValueKey('slope-resume'),
                    onPressed: controller._busy
                        ? null
                        : () => controller._choose(onRestore),
                    child: Text(tr('Wznów', 'Resume'))),
                TextButton(
                    key: const ValueKey('slope-discard'),
                    onPressed: controller._busy
                        ? null
                        : () => controller._choose(null),
                    child: Text(tr('Odrzuć', 'Discard'))),
              ]),
            ] else if (issue == _Issue.read || issue == _Issue.save)
              TextButton(
                  onPressed: issue == _Issue.read
                      ? controller._load
                      : controller._write,
                  child: Text(tr('Ponów', 'Retry'))),
          ]),
        );
      });
}
