// Drobne widżety modułu wycen: sekcja-karta, pole liczbowe z jednostką,
// wiersz kwoty, chip wyboru.

import 'package:flutter/material.dart';
import '../../widgets/workshop_calculation.dart';

import '../../domain/quotes/quote_calculator.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../utils/clipboard_helper.dart';
import '../../widgets/number_field.dart';
import '../../widgets/field_caption.dart';

export '../../widgets/field_pair.dart' show FieldPair;

/// Liczba do pola: bez zbędnych zer, przecinek w PL.
String numText(double? v, {int decimals = 2}) {
  if (v == null || !v.isFinite) return '';
  final s = formatQty(v, decimals: decimals);
  return AppLanguageController.isEnglish ? s.replaceAll(',', '.') : s;
}

class QuoteSection extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> children;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  final bool adaptToDark;

  const QuoteSection({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.trailing,
    this.adaptToDark = false,
    this.padding = const EdgeInsets.fromLTRB(14, 12, 14, 14),
  });

  ColorScheme? _dark(BuildContext context) =>
      adaptToDark && Theme.of(context).brightness == Brightness.dark
          ? Theme.of(context).colorScheme
          : null;

  @override
  Widget build(BuildContext context) {
    // Material, nie dekorowany Container: ListTile i przyciski w sekcji
    // malują atrament kliknięcia na najbliższym Material — pod kolorowym
    // Containerem byłby niewidoczny (i Flutter zgłasza asercję).
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: _dark(context)?.surfaceContainerLow ?? kCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: _dark(context)?.outlineVariant ?? kBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: padding,
          child: _body(context),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title.toUpperCase(),
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: _dark(context)?.onSurface ?? kText,
                      ),
                ),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              Flexible(
                  child:
                      Align(alignment: Alignment.centerRight, child: trailing!))
            ],
          ],
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(subtitle!,
              style: TextStyle(
                  fontSize: 13,
                  color: _dark(context)?.onSurfaceVariant ?? kTextSec,
                  height: 1.4)),
        ],
        const SizedBox(height: 10),
        ...children,
      ],
    );
  }
}

/// Pole liczbowe trzymające własny kontroler. Wartość zmieniona z zewnątrz
/// (np. zmiana materiału podmienia ceny spoiw) trafia do pola, gdy monter
/// w nim nie pisze — pole nigdy nie pokazuje innej liczby niż ta, z której
/// liczy się cena. Puste pole to błąd (cena liczy się dalej z poprzedniej
/// wartości), chyba że [allowEmpty].
class QuoteNumberField extends StatefulWidget {
  final String label;
  final double? value;
  final String? unit;
  final String? helper;
  final ValueChanged<double?> onChanged;
  final bool decimal;
  final int decimals;
  final String? Function(double? v)? validate;

  /// Puste pole jest dozwolone (np. opcjonalna stawka rynkowa).
  final bool allowEmpty;

  /// Keep exact input for orders where rounded dimensions change the item.
  final bool preservePrecision;

  /// Allow long numeric input to wrap on compact displays.
  final int maxLines;

  /// Distinguish invalid pasted or partial text from an empty optional field.
  final VoidCallback? onInvalidInput;

  /// Keep an unfinished edit when a form recycles a field off-screen.
  final String? invalidDraft;
  final ValueChanged<String>? onInvalidDraft;

  const QuoteNumberField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.unit,
    this.helper,
    this.decimal = true,
    this.decimals = 2,
    this.validate,
    this.allowEmpty = false,
    this.preservePrecision = false,
    this.maxLines = 1,
    this.onInvalidInput,
    this.invalidDraft,
    this.onInvalidDraft,
  });

  @override
  State<QuoteNumberField> createState() => _QuoteNumberFieldState();
}

class _QuoteNumberFieldState extends State<QuoteNumberField> {
  String _formatted(double? value) => widget.preservePrecision && value != null
      ? formatQuoteInput(value, en: AppLanguageController.isEnglish)
      : numText(value, decimals: widget.decimals);

  late final TextEditingController _c = TextEditingController(
      text: widget.invalidDraft ?? _formatted(widget.value));
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // Po zejściu z pustego pola wraca liczba, z której naprawdę liczymy.
    _focus.addListener(() {
      if (!_focus.hasFocus &&
          !widget.allowEmpty &&
          widget.onInvalidInput == null &&
          widget.onInvalidDraft == null &&
          _c.text.trim().isEmpty) {
        setState(() => _c.text = _formatted(widget.value));
      }
    });
  }

  @override
  void didUpdateWidget(QuoteNumberField old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value && !_focus.hasFocus) {
      final shown = parseDecimal(_c.text);
      final v = widget.value;
      if (shown == null || v == null || (shown - v).abs() > 1e-9) {
        _c.text = _formatted(v);
      }
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final parsed = parseDecimal(_c.text);
    final empty = _c.text.trim().isEmpty;
    final error = empty
        ? (widget.allowEmpty
            ? null
            : context.tr(pl: 'Wpisz wartość', en: 'Enter a value'))
        : parsed == null
            ? context.tr(pl: 'Wpisz liczbę', en: 'Enter a number')
            : widget.validate?.call(parsed);
    return FieldCaption(
      label: widget.label,
      helper: widget.helper,
      builder: (fieldLabel, fieldHelper) => TextField(
        controller: _c,
        focusNode: _focus,
        minLines: 1,
        maxLines: widget.maxLines,
        textInputAction: widget.maxLines > 1 ? TextInputAction.done : null,
        keyboardType: numberKeyboard(decimal: widget.decimal),
        inputFormatters: numberInputFormatters(decimal: widget.decimal),
        onChanged: (t) {
          setState(() {});
          final value = parseDecimal(t);
          if ((widget.onInvalidInput != null ||
                  widget.onInvalidDraft != null) &&
              (value == null
                  ? (!widget.allowEmpty || t.trim().isNotEmpty)
                  : widget.validate?.call(value) != null)) {
            widget.onInvalidInput?.call();
            widget.onInvalidDraft?.call(t);
          } else {
            widget.onChanged(value);
          }
        },
        decoration: InputDecoration(
          labelText: fieldLabel,
          suffixText: widget.unit,
          helperText: fieldHelper,
          helperMaxLines: 4,
          errorMaxLines: 3,
          errorText: error,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }
}

/// Wiersz „etykieta ........ 1 234,56 zł" (przytrzymanie kopiuje kwotę).
class MoneyRow extends StatelessWidget {
  final bool adaptToDark;
  final String label;
  final int grosze;
  final bool strong;
  final bool hot;
  final bool english;
  final bool alignAmountEnd;
  final String? hint;

  const MoneyRow({
    this.adaptToDark = false,
    super.key,
    required this.label,
    required this.grosze,
    this.strong = false,
    this.hot = false,
    this.english = false,
    this.alignAmountEnd = false,
    this.hint,
  });

  @override
  Widget build(BuildContext context) {
    final value = formatPln(grosze, english: english);
    return CopyOnLongPress(
      value: value,
      label: label,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: LayoutBuilder(builder: (context, constraints) {
          final details = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(
                    fontSize: strong ? 15 : 13.5,
                    fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                    color: strong
                        ? (adaptToDark ? context.calcText : kText)
                        : (adaptToDark ? context.calcTextSec : kTextSec),
                  )),
              if (hint != null)
                Text(hint!,
                    style: TextStyle(
                        fontSize: 11.5,
                        color: (adaptToDark ? context.calcTextMut : kTextMut))),
            ],
          );
          final amount = FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              value,
              style: TextStyle(
                fontSize: strong ? 16 : 14,
                fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
                color: hot
                    ? (adaptToDark ? context.calcArc : kArc)
                    : (adaptToDark ? context.calcText : kText),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          );
          if (hint != null &&
              constraints.maxWidth <
                  235 * MediaQuery.textScalerOf(context).scale(14) / 14) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [details, const SizedBox(height: 3), amount],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: details),
              const SizedBox(width: 8),
              Flexible(
                  fit: alignAmountEnd ? FlexFit.tight : FlexFit.loose,
                  child: amount),
            ],
          );
        }),
      ),
    );
  }
}

/// Etykieta + wartość w siatce faktów („Roboczogodziny · 12,5 h").
class FactTile extends StatelessWidget {
  final bool adaptToDark;
  final String label;
  final String value;
  final String? sub;
  final IconData icon;

  const FactTile({
    this.adaptToDark = false,
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    this.sub,
  });

  @override
  Widget build(BuildContext context) {
    return CopyOnLongPress(
      value: value,
      label: label,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: (adaptToDark ? context.calcBg : kBg),
          borderRadius: BorderRadius.circular(10),
          border:
              Border.all(color: (adaptToDark ? context.calcBorder : kBorder)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(icon,
                  size: 16,
                  color: (adaptToDark ? context.calcTextMut : kTextMut)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(label,
                    softWrap: true,
                    style: TextStyle(
                        fontSize: 11.5,
                        color: (adaptToDark ? context.calcTextMut : kTextMut),
                        fontWeight: FontWeight.w600)),
              ),
            ]),
            const SizedBox(height: 6),
            Text(value,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: (adaptToDark ? context.calcText : kText),
                  fontFeatures: [FontFeature.tabularFigures()],
                )),
            if (sub != null)
              Text(sub!,
                  style: TextStyle(
                      fontSize: 11.5,
                      color: (adaptToDark ? context.calcTextSec : kTextSec))),
          ],
        ),
      ),
    );
  }
}

/// Komunikat ostrzegawczy w treści (nie SnackBar — nie wędruje za
/// użytkownikiem na inne ekrany).
class QuoteNotice extends StatelessWidget {
  final String text;
  final bool adaptToDark;
  final Color color;
  final IconData icon;

  const QuoteNotice({
    super.key,
    required this.text,
    this.adaptToDark = false,
    this.color = kWarn,
    this.icon = Icons.info_outline,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = adaptToDark && colors.brightness == Brightness.dark;
    final color =
        dark && this.color == kWarn ? const Color(0xffffd18b) : this.color;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 13.5,
                    color: dark ? colors.onSurface : kText,
                    height: 1.4)),
          ),
        ],
      ),
    );
  }
}
