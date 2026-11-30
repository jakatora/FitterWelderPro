import 'package:flutter/widgets.dart';

/// Validates all mounted fields and scrolls the first error into view once
/// its message has been laid out. Long forms using this helper build their
/// fields eagerly so an offscreen required input also participates.
bool validateAndReveal(FormState? form) {
  if (form == null) return false;
  final invalid = form.validateGranularly();
  if (invalid.isEmpty) return true;
  final first = invalid.first;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (first.mounted) {
      Scrollable.ensureVisible(first.context,
          alignment: 0.12, duration: const Duration(milliseconds: 180));
    }
  });
  return false;
}
