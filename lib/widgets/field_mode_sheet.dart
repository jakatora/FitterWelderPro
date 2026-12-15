import 'package:flutter/material.dart';
import '../services/field_mode.dart';
import '../i18n/app_language.dart';

class FieldModeScope extends InheritedNotifier<FieldMode> {
  const FieldModeScope(
      {super.key, required FieldMode mode, required super.child})
      : super(notifier: mode);
  static FieldMode? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FieldModeScope>()?.notifier;
}

class FieldModeButton extends StatelessWidget {
  const FieldModeButton({super.key});

  @override
  Widget build(BuildContext context) {
    final mode = FieldModeScope.maybeOf(context);
    if (mode == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final active = mode.enhanced || mode.awake;
    return IconButton(
      key: const ValueKey('field-settings'),
      tooltip: context.tr(pl: 'Praca w terenie', en: 'Field settings'),
      isSelected: active,
      icon: const Icon(Icons.wb_sunny_outlined),
      selectedIcon: Icon(Icons.wb_sunny, color: colors.primary),
      onPressed: () {
        FocusManager.instance.primaryFocus?.unfocus();
        showModalBottomSheet<void>(
          context: context,
          useRootNavigator: true,
          isScrollControlled: true,
          useSafeArea: true,
          constraints: const BoxConstraints(maxWidth: 560),
          builder: (_) => const _FieldPanel(),
        );
      },
    );
  }
}

class _FieldPanel extends StatelessWidget {
  const _FieldPanel();
  @override
  Widget build(BuildContext context) {
    final mode = FieldModeScope.maybeOf(context)!;
    final theme = Theme.of(context);
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    Widget error(String text) => Semantics(
        liveRegion: true,
        child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child:
                Text(text, style: TextStyle(color: theme.colorScheme.error))));
    return SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
                child: Row(children: [
                  Expanded(
                      child: Text(tr('Praca w terenie', 'Field settings'),
                          style: theme.textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold))),
                  IconButton(
                      key: const ValueKey('field-close'),
                      tooltip: tr('Zamknij', 'Close'),
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close)),
                ])),
            Flexible(
                child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              children: [
                SwitchListTile(
                  key: const ValueKey('field-enhance'),
                  title: Text(tr('Tryb terenowy', 'Field mode')),
                  subtitle: Text(tr(
                      'Większe przyciski i mocniejszy kontrast na tym urządzeniu.',
                      'Larger buttons and higher contrast on this device.')),
                  value: mode.enhanced,
                  onChanged: mode.saving ? null : mode.setEnhanced,
                ),
                if (mode.displayFailed)
                  error(tr(
                      'Nie udało się zapisać ustawienia. Spróbuj ponownie.',
                      'Could not save this setting. Try again.')),
                const Divider(indent: 16, endIndent: 16, height: 25),
                SwitchListTile(
                  key: const ValueKey('field-awake'),
                  title: Text(tr('Nie wygaszaj ekranu', 'Keep screen on')),
                  subtitle: Text(tr(
                      'Tylko w tej sesji, gdy aplikacja jest widoczna. Zużywa więcej baterii.',
                      'While the app is visible this session. Uses more battery.')),
                  value: mode.awake,
                  onChanged: mode.switching ? null : mode.setAwake,
                ),
                if (mode.screenFailed)
                  error(tr(
                      'Nie udało się zmienić wygaszania. Spróbuj ponownie.',
                      'Could not change the screen timeout. Try again.')),
                Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                    child: Text(
                      tr('Podczas pracy timera ekran pozostaje włączony.',
                          'The screen stays on while the weld timer runs.'),
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    )),
              ],
            )),
          ],
        ));
  }
}
