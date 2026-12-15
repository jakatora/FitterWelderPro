import 'package:flutter/material.dart';
import '../i18n/app_language.dart';

/// Use the app language even when the device uses the default US locale.
String communityTimestamp(BuildContext context, DateTime timestamp) {
  final local = timestamp.toLocal();
  if (context.language == AppLanguage.pl) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year} · '
        '${two(local.hour)}:${two(local.minute)}';
  }
  return '${MaterialLocalizations.of(context).formatShortDate(local)} · '
      '${TimeOfDay.fromDateTime(local).format(context)}';
}
