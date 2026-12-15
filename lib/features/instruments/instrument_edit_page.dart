// Formularz przyrządu w rejestrze kalibracji.

import '../../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../domain/instruments/instrument.dart';
import '../../domain/qualification/qualification_dates.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../widgets/number_field.dart';
import '../qualification/form_bits.dart';
import '../quotes/quote_widgets.dart';
import '../../widgets/workspace_body.dart';
import '../../widgets/field_caption.dart';
import '../../widgets/local_record_scope.dart';

class InstrumentEditPage extends StatelessWidget {
  final Instrument? instrument;
  final Future<Instrument> Function(Instrument draft)? onSave;
  final LocalRecordSession? originSession;
  final DateTime Function() clock;
  const InstrumentEditPage(
      {super.key,
      this.instrument,
      this.onSave,
      this.originSession,
      this.clock = DateTime.now});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        originSession: originSession,
        builder: (_, __) => _InstrumentEditor(
            instrument: instrument, onSave: onSave, clock: clock),
      );
}

class _InstrumentEditor extends StatefulWidget {
  final Instrument? instrument;
  final Future<Instrument> Function(Instrument draft)? onSave;
  final DateTime Function() clock;
  const _InstrumentEditor(
      {required this.instrument, required this.onSave, required this.clock});

  @override
  State<_InstrumentEditor> createState() => _InstrumentEditPageState();
}

class _InstrumentEditPageState extends State<_InstrumentEditor> {
  bool _saving = false;
  late Instrument _i = widget.instrument ??
      Instrument(
        id: const Uuid().v4(),
        kind: InstrumentKind.pressureGauge,
        intervalMonths: InstrumentKind.pressureGauge.defaultIntervalMonths,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
  late final _name = TextEditingController(text: _i.name);
  late final _serial = TextEditingController(text: _i.serialNo);
  late final _location = TextEditingController(text: _i.location);
  late final _interval = TextEditingController(
      text: validCalibrationInterval(_i.intervalMonths)
          ? '${_i.intervalMonths}'
          : '');
  late final _cert = TextEditingController(text: _i.certificateNo);
  late final _by = TextEditingController(text: _i.calibratedBy);
  late final _notes = TextEditingController(text: _i.notes);

  @override
  void dispose() {
    for (final c in [
      _name,
      _serial,
      _location,
      _interval,
      _cert,
      _by,
      _notes
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  int get _months => int.tryParse(_interval.text.trim()) ?? 0;

  CalibrationIssue? get _issue => !validCalibrationInterval(_months)
      ? CalibrationIssue.interval
      : _i.copyWith(intervalMonths: _months).issueOn(widget.clock());

  Widget _badDate(String raw, {required bool last}) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            context.tr(
                pl: 'Błędna data w zapisie: $raw',
                en: 'Invalid saved date: $raw'),
            style: TextStyle(color: colors.error)),
        TextButton.icon(
          key:
              ValueKey(last ? 'instrument-reset-last' : 'instrument-reset-due'),
          onPressed: () => setState(() => _i = last
              ? _i.copyWith(lastCalibration: '')
              : _i.copyWith(dueOverride: '')),
          icon: const Icon(Icons.clear),
          label: Text(
              context.tr(pl: 'Usuń błędną datę', en: 'Clear invalid date')),
        ),
      ]),
    );
  }

  Widget _kindButton(InstrumentKind kind, bool en) {
    final colors = Theme.of(context).colorScheme;
    final selected = _i.kind == kind;
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        key: ValueKey('instrument-kind-${kind.code}'),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, kMinTapTarget),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          backgroundColor: selected ? colors.secondaryContainer : null,
          foregroundColor:
              selected ? colors.onSecondaryContainer : colors.onSurface,
          side: BorderSide(
              color: selected ? colors.primary : colors.outlineVariant),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: () => setState(() {
          if (_months == _i.kind.defaultIntervalMonths) {
            _interval.text = '${kind.defaultIntervalMonths}';
          }
          _i = _i.copyWith(kind: kind);
        }),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (selected) ...[
            const Icon(Icons.check, size: 18),
            const SizedBox(width: 8)
          ],
          Flexible(child: Text(en ? kind.labelEn : kind.labelPl)),
        ]),
      ),
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    final interval = _months;
    final issue = _issue;
    if (issue != null) {
      Haptic.error();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(
                issue.label(english: context.language == AppLanguage.en))));
      return;
    }
    final draft = _i.copyWith(
      name: _name.text.trim(),
      serialNo: _serial.text.trim(),
      location: _location.text.trim(),
      intervalMonths: interval,
      certificateNo: _cert.text.trim(),
      calibratedBy: _by.text.trim(),
      notes: _notes.text.trim(),
    );
    Instrument saved;
    try {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _saving = true);
      saved = await (widget.onSave?.call(draft) ?? Future.value(draft));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      Haptic.error();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Nie udało się zapisać przyrządu. Dane są w formularzu. Spróbuj ponownie.',
          en: 'Could not save the instrument. Your entries are still here. Try again.',
        )),
      ));
      return;
    }
    if (!mounted) return;
    Haptic.saved();
    Navigator.of(context).pop(saved);
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final issue = _issue;
    final due = _i.copyWith(intervalMonths: _months).dueOn(widget.clock());
    final colors = Theme.of(context).colorScheme;
    final badLast = _i.lastCalibration.trim().isNotEmpty &&
        parseFlexibleDate(_i.lastCalibration) == null;
    final badDue = _i.dueOverride.trim().isNotEmpty &&
        parseFlexibleDate(_i.dueOverride) == null;
    return PopScope<Instrument>(
      canPop: !_saving,
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          title: Text(widget.instrument == null
              ? context.tr(pl: 'Nowy przyrząd', en: 'New instrument')
              : context.tr(pl: 'Przyrząd', en: 'Instrument')),
          actions: [
            TextButton(
              key: const ValueKey('instrument-save'),
              onPressed: _saving ? null : _save,
              child: Text(
                  _saving
                      ? context.tr(pl: 'Zapisywanie…', en: 'Saving…')
                      : context.tr(pl: 'Zapisz', en: 'Save'),
                  style: TextStyle(
                      color: colors.primary, fontWeight: FontWeight.w800)),
            ),
          ],
        ),
        body: WorkspaceBody(
            child: AbsorbPointer(
                absorbing: _saving,
                child: ListView(
                  padding: EdgeInsets.fromLTRB(16, 12, 16,
                      24 + MediaQuery.viewPaddingOf(context).bottom),
                  children: [
                    QuoteSection(
                      adaptToDark: true,
                      title: context.tr(pl: 'Rodzaj', en: 'Kind'),
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final k in InstrumentKind.values)
                              _kindButton(k, en),
                          ],
                        ),
                        if ((en ? _i.kind.hintEn : _i.kind.hintPl)
                            .isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(en ? _i.kind.hintEn : _i.kind.hintPl,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: colors.onSurfaceVariant)),
                        ],
                      ],
                    ),
                    QuoteSection(
                      adaptToDark: true,
                      title:
                          context.tr(pl: 'Identyfikacja', en: 'Identification'),
                      children: [
                        PlainField(
                            controller: _name,
                            label: context.tr(
                                pl: 'Nazwa / model', en: 'Name / model')),
                        const SizedBox(height: 10),
                        PlainField(
                            controller: _serial,
                            label:
                                context.tr(pl: 'Nr seryjny', en: 'Serial no.')),
                        const SizedBox(height: 10),
                        PlainField(
                            controller: _location,
                            label: context.tr(
                                pl: 'Gdzie / u kogo', en: 'Where / with whom')),
                      ],
                    ),
                    QuoteSection(
                      adaptToDark: true,
                      key: const ValueKey('instrument-calibration'),
                      title: context.tr(pl: 'Kalibracja', en: 'Calibration'),
                      children: [
                        DateField(
                          label: context.tr(
                              pl: 'Ostatnia kalibracja / walidacja',
                              en: 'Last calibration / validation'),
                          key: const ValueKey('instrument-last'),
                          value: parseFlexibleDate(_i.lastCalibration),
                          onChanged: (d) => setState(() => _i = _i.copyWith(
                              lastCalibration:
                                  d == null ? '' : formatIsoDate(d))),
                        ),
                        if (badLast) _badDate(_i.lastCalibration, last: true),
                        const SizedBox(height: 10),
                        FieldCaption(
                          label: context.tr(pl: 'Interwał', en: 'Interval'),
                          helper: context.tr(
                            pl: 'Wg procedury firmy / producenta.',
                            en: 'Per company procedure / manufacturer.',
                          ),
                          builder: (fieldLabel, fieldHelper) => TextField(
                            key: const ValueKey('instrument-interval'),
                            controller: _interval,
                            keyboardType: numberKeyboard(decimal: false),
                            inputFormatters:
                                numberInputFormatters(decimal: false),
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: fieldLabel,
                              suffixText: context.tr(pl: 'mies.', en: 'months'),
                              helperText: fieldHelper,
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        DateField(
                          label: context.tr(
                              pl: 'Termin ze świadectwa (opcjonalnie)',
                              en: 'Due date from the certificate (optional)'),
                          key: const ValueKey('instrument-due'),
                          value: parseFlexibleDate(_i.dueOverride),
                          helper: context.tr(
                              pl: 'Ma pierwszeństwo przed „ostatnia + interwał”.',
                              en: 'Takes precedence over "last + interval".'),
                          onChanged: (d) => setState(() => _i = _i.copyWith(
                              dueOverride: d == null ? '' : formatIsoDate(d))),
                        ),
                        if (badDue) _badDate(_i.dueOverride, last: false),
                        const SizedBox(height: 12),
                        if (issue != null)
                          QuoteNotice(
                            key: const ValueKey('instrument-issue'),
                            adaptToDark: true,
                            color: colors.error,
                            icon: Icons.error_outline,
                            text: issue.label(english: en),
                          )
                        else
                          Text(
                            due == null
                                ? context.tr(
                                    pl: 'Termin: brak (podaj datę kalibracji).',
                                    en:
                                        'Due: none (enter the calibration date).')
                                : context.tr(
                                    pl: 'Następna kalibracja: ${formatIsoDate(due)}',
                                    en: 'Next calibration: ${formatIsoDate(due)}'),
                            key: const ValueKey('instrument-preview'),
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: colors.onSurface),
                          ),
                        const SizedBox(height: 10),
                        PlainField(
                            controller: _cert,
                            label: context.tr(
                                pl: 'Nr świadectwa', en: 'Certificate no.')),
                        const SizedBox(height: 10),
                        PlainField(
                            controller: _by,
                            label: context.tr(
                                pl: 'Kalibrował (laboratorium)',
                                en: 'Calibrated by (laboratory)')),
                        const SizedBox(height: 10),
                        PlainField(
                            controller: _notes,
                            maxLines: 4,
                            label: context.tr(pl: 'Uwagi', en: 'Notes')),
                      ],
                    ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        backgroundColor: kArc,
                        foregroundColor: kOnArc,
                      ),
                      onPressed: _saving ? null : _save,
                      icon: const Icon(Icons.check),
                      label: Text(context.tr(pl: 'Zapisz', en: 'Save'),
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  ],
                ))),
      ),
    );
  }
}
