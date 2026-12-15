import 'package:flutter/material.dart';

import '../../domain/quotes/quote_validity.dart';
import '../../i18n/app_language.dart';
import '../../widgets/number_field.dart';

/// The parent owns the text so an invalid edit survives tab changes and
/// scrolling. Never replace a blank value with the last saved term on blur.
class QuoteValidityField extends StatelessWidget {
  const QuoteValidityField({
    super.key,
    required this.controller,
    required this.onChanged,
  });

  final TextEditingController controller;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final days = parseQuoteValidity(controller.text, today);
    final until = days == null ? null : quoteExpiryDate(today, days);
    return TextField(
      controller: controller,
      keyboardType: numberKeyboard(decimal: false),
      inputFormatters: numberInputFormatters(decimal: false),
      onChanged: (v) => onChanged(parseQuoteValidity(v, DateTime.now())),
      decoration: InputDecoration(
        labelText: context.tr(pl: 'Ważna (dni)', en: 'Valid (days)'),
        helperText: until == null
            ? null
            : context.tr(
                pl: 'Oferta wystawiona dziś będzie ważna do ${quoteDate(until)}',
                en: 'If issued today, valid until ${quoteDate(until)}'),
        helperMaxLines: 5,
        errorText: until != null
            ? null
            : (int.tryParse(controller.text) ?? 0) <= 0
                ? context.tr(
                    pl: 'Wpisz co najmniej 1 dzień.',
                    en: 'Enter at least 1 day.')
                : context.tr(
                    pl: 'Termin wykracza poza rok 9999.',
                    en: 'Expiry exceeds the year 9999.'),
        errorMaxLines: 4,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }
}
