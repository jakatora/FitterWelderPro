import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../i18n/app_language.dart';
import 'haptic.dart';

/// Writes the whole value but keeps feedback short for multi-line reports.
/// Returns false when the OS denies clipboard access.
Future<bool> copyToClipboard(
  BuildContext context,
  String value, {
  String? label,
  String? confirmationLabel,
  bool showFeedback = true,
}) async {
  final language = context
          .getInheritedWidgetOfExactType<AppLanguageScope>()
          ?.notifier
          ?.value ??
      AppLanguageController.current;
  final english = language == AppLanguage.en;
  var written = false;
  try {
    await Clipboard.setData(ClipboardData(text: value));
    written = true;
  } on PlatformException {
    // A restricted, locked, or busy clipboard can reject the platform call.
  } on MissingPluginException {
    // The current platform does not expose a clipboard implementation.
  }
  if (written) await Haptic.copied();
  // A modal can show the status next to its copy button, above the barrier.
  if (!showFeedback || !context.mounted) return written;

  final compact = !value.contains('\n') && value.length <= 72;
  final success = confirmationLabel ??
      (compact
          ? '${label ?? (english ? 'Copied' : 'Skopiowano')}: $value'
          : (english ? 'Copied to clipboard' : 'Skopiowano do schowka'));
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(written
            ? success
            : (english
                ? 'Could not copy. The clipboard is unavailable.'
                : 'Nie udało się skopiować. Schowek jest niedostępny.')),
        duration: Duration(milliseconds: written ? 1400 : 3500),
      ),
    );
  return written;
}

/// Wraps any child in an InkWell that copies [value] on long-press.
/// Adds a subtle ripple so the fitter sees the touch landed even in sunlight.
class CopyOnLongPress extends StatelessWidget {
  final String value;
  final String? label;
  final Widget child;
  final VoidCallback? onTap;

  const CopyOnLongPress({
    super.key,
    required this.value,
    required this.child,
    this.onTap,
    this.label,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      onLongPress: () => copyToClipboard(context, value, label: label),
      borderRadius: BorderRadius.circular(10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: kMinInteractiveDimension,
          minHeight: kMinInteractiveDimension,
        ),
        child: Center(widthFactor: 1, heightFactor: 1, child: child),
      ),
    );
  }
}
