// ignore_for_file: prefer_const_constructors

import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/feature_flags.dart';
import '../widgets/workspace_body.dart';
import '../widgets/form_validation.dart';
import '../utils/validators.dart';
import '../i18n/app_language.dart';
import '../services/jobs_service.dart';

// Form for adding a new job listing. Posting costs 49 PLN one-time via Stripe
// — there is no free tier (even Premium subscribers pay per posting). Flow:
//   1. User fills form → tap "Opłać 49 PLN i opublikuj"
//   2. Backend creates a DRAFT row + Stripe Checkout Session, returns URL
//   3. Client launches the URL in an external browser
//   4. Stripe webhook flips the draft to is_paid=1 and sets expires_at=+30d
//   5. JobsScreen picks the listing up on next refresh

const _kAccent = Color(0xFFA83C39); // matches the home "PRACA" tile colour

class JobAddScreen extends StatefulWidget {
  const JobAddScreen({super.key});

  @override
  State<JobAddScreen> createState() => _JobAddScreenState();
}

class _JobAddScreenState extends State<JobAddScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleCtrl = TextEditingController();
  final _companyCtrl = TextEditingController();
  final _locationCtrl = TextEditingController();
  final _rateCtrl = TextEditingController();
  final _descriptionCtrl = TextEditingController();
  final _requirementsCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  bool _saving = false;
  bool _dirty = false;
  bool _discardDialogOpen = false;
  static const _requirementsLimit = 500;
  static const _commonReqs = [
    'TIG 141',
    'MMA 111',
    'MIG/MAG 135',
    'P-1 (CS)',
    'P-8 (SS)',
    'P-22 (P22)',
    '6G',
    '6GR',
    'NACE MR0175',
    'API 1104',
    'PED',
    'ISO 9606',
    // ASME B31.3 is the process-piping code referenced by virtually every
    // refinery / chemical-plant job spec — recruiters expect to see it on
    // both the listing and the welder's CV.
    'ASME B31.3',
    'WPS/WPQR',
  ];

  @override
  void initState() {
    super.initState();
    for (final controller in _fields) {
      controller.addListener(_updateDirty);
    }
  }

  List<TextEditingController> get _fields => [
    _titleCtrl, _companyCtrl, _locationCtrl, _rateCtrl, _descriptionCtrl,
    _requirementsCtrl, _emailCtrl, _phoneCtrl,
  ];

  void _updateDirty() {
    final dirty = _fields.any((field) => field.text.isNotEmpty);
    if (dirty != _dirty) setState(() => _dirty = dirty);
  }

  Future<bool> _confirmDiscard() async {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    // P3-07: PL copy switched from "Porzucić zmiany?" to "Odrzucić wpisane
    // dane?" (welder-friendly, plain language); "Wróć do edycji" → "Anuluj".
    // P1-29: naked English "Discard" replaced with localised "Porzuć zmiany"
    // / "Discard changes" so the destructive action reads in the active UI
    // language on both sides.
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        title: Text(
          context.tr(
            pl: 'Odrzucić wpisane dane?',
            en: 'Discard changes?',
          ),
          style: TextStyle(color: colors.onSurface),
        ),
        content: Text(
          context.tr(
            pl: 'Wpisane dane ogłoszenia zostaną utracone.',
            en: 'The data you entered will be lost.',
          ),
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Keep editing')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: actionColor),
            child: Text(
              context.tr(pl: 'Porzuć zmiany', en: 'Discard changes'),
            ),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _companyCtrl.dispose();
    _locationCtrl.dispose();
    _rateCtrl.dispose();
    _descriptionCtrl.dispose();
    _requirementsCtrl.dispose();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  void _toggleRequirement(String tag) {
    final parts = _requirementsCtrl.text.split(',').map((part) => part.trim())
        .where((part) => part.isNotEmpty).toList();
    if (!parts.remove(tag)) parts.add(tag);
    final next = parts.join(', ');
    if (next.length > _requirementsLimit) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
        pl: 'Brak miejsca na kolejną kwalifikację. Skróć opis wymagań.',
        en: 'There is no room for another qualification. Shorten the requirements.',
      ))));
      return;
    }
    _requirementsCtrl.value = TextEditingValue(
      text: next, selection: TextSelection.collapsed(offset: next.length),
    );
  }

  Future<void> _save() async {
    // P0-07: in-flight guard against duplicate Stripe charges. The Retry
    // SnackBarAction calls _save again on cellular-flake — without this
    // early-return a second tap during the createCheckout await creates a
    // parallel Stripe Checkout session, billing the welder 49 PLN twice.
    if (_saving) return;
    if (!validateAndReveal(_formKey.currentState)) return;
    setState(() => _saving = true);

    try {
      final session = await JobsService.instance.createCheckout(
        title: _titleCtrl.text.trim(),
        company: _companyCtrl.text.trim(),
        location: _locationCtrl.text.trim(),
        rate: _rateCtrl.text.trim().isEmpty ? null : _rateCtrl.text.trim(),
        description: _descriptionCtrl.text.trim(),
        requirementsCsv: _requirementsCtrl.text.trim(),
        contactEmail:
            _emailCtrl.text.trim().isEmpty ? null : _emailCtrl.text.trim(),
        contactPhone:
            _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
      );
      if (!mounted) return;
      final ok = await launchUrl(
        Uri.parse(session.checkoutUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        // P3-04: snackbar punctuation hygiene — drop trailing period.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
            pl: 'Nie udało się otworzyć przeglądarki',
            en: 'Failed to open browser',
          )),
        ));
        setState(() => _saving = false);
        return;
      }
      if (mounted) Navigator.pop(context, session.listingId);
    } catch (e) {
      debugPrint('JobAddScreen.save error: $e');
      if (!mounted) return;
      setState(() => _saving = false);
      // P1-29: SnackBarAction wording — PL "Ponów" → "Spróbuj ponownie"
      // (matches the standardised retry label used elsewhere).
      // P3-04: snackbar punctuation hygiene — drop trailing period.
      // P0-07: the in-flight guard `if (_saving) return;` at the top of
      // _save() already prevents duplicate Stripe Checkout sessions when the
      // welder reflex-taps Retry; do not add a second gate here.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Nie udało się utworzyć płatności. Sprawdź połączenie',
          en: 'Could not create the payment. Check your connection',
        )),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: context.tr(pl: 'Spróbuj ponownie', en: 'Retry'),
          onPressed: _save,
        ),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving || _discardDialogOpen) return;
        _discardDialogOpen = true;
        try {
          final discard = await _confirmDiscard();
          if (discard && context.mounted) Navigator.of(context).pop();
        } finally {
          _discardDialogOpen = false;
        }
      },
      child: Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context,
        backgroundColor: colors.surface,
        // P1-29: standardise AppBar title — "Nowe ogłoszenie" →
        // "Nowe ogłoszenie pracy" (matches the "ogłoszenie pracy"
        // phrasing the rest of the jobs flow uses, less ambiguous for
        // welders coming in from the home tile).
        title: Text(context.tr(
          pl: 'Nowe ogłoszenie pracy',
          en: 'New job listing',
        )),
      ),
      body: WorkspaceBody(maxWidth: 688, child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SectionLabel(context.tr(pl: 'Stanowisko', en: 'Job')),
            const SizedBox(height: 8),
            _Field(
              label: context.tr(pl: 'Tytuł ogłoszenia *', en: 'Title *'),
              ctrl: _titleCtrl,
              limit: 120,
              // P1-29: spell out "SS" (stainless steel / INOX) — the SS
              // abbreviation also denotes Single-Side on bevel prep, so the
              // hint was ambiguous to a welder skim-reading.
              // P3-04/P3-07: em-dash replaced with ASCII hyphen.
              hint: context.tr(
                pl: 'np. Spawacz TIG 141 - rurociągi INOX',
                en: 'e.g. TIG 141 welder - stainless steel piping',
              ),
              validator: (v) => _minimumLength(v, 3),
            ),
            const SizedBox(height: 10),
            _Field(
              label: context.tr(pl: 'Firma *', en: 'Company *'),
              ctrl: _companyCtrl,
              limit: 120,
              validator: (v) => _minimumLength(v, 2),
            ),
            const SizedBox(height: 10),
            _Field(
              label: context.tr(pl: 'Lokalizacja *', en: 'Location *'),
              ctrl: _locationCtrl,
              limit: 120,
              hint: context.tr(pl: 'Miasto / kraj', en: 'City / country'),
              validator: (v) => _minimumLength(v, 2),
            ),
            const SizedBox(height: 10),
            _Field(
              label: context.tr(pl: 'Stawka', en: 'Rate'),
              ctrl: _rateCtrl,
              limit: 64,
              hint: context.tr(pl: 'np. 150 PLN/h netto', en: 'e.g. 150 PLN/h net'),
            ),
            const SizedBox(height: 16),

            _SectionLabel(context.tr(pl: 'Wymagania', en: 'Requirements')),
            const SizedBox(height: 8),
            _Field(
              label: context.tr(pl: 'Kwalifikacje', en: 'Qualifications'),
              ctrl: _requirementsCtrl,
              limit: _requirementsLimit,
              hint: context.tr(
                pl: 'np. TIG 141, P-1, 6G, NACE',
                en: 'e.g. TIG 141, P-1, 6G, NACE',
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.touch_app_outlined,
                    size: 13, color: colors.onSurfaceVariant),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    context.tr(
                      pl: 'Wybierz wymagane kwalifikacje lub wpisz własne.',
                      en: 'Select the required qualifications or enter your own.',
                    ),
                    style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _requirementsCtrl,
              builder: (context, value, _) => Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tag in _commonReqs)
                    FilterChip(
                      label: Text(tag),
                      selected: value.text.split(',').any((part) => part.trim() == tag),
                      onSelected: _saving ? null : (_) => _toggleRequirement(tag),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            _SectionLabel(context.tr(pl: 'Opis', en: 'Description')),
            const SizedBox(height: 8),
            _Field(
              label: context.tr(pl: 'Opis stanowiska *', en: 'Description *'),
              ctrl: _descriptionCtrl,
              limit: 4000,
              maxLines: 5,
              // P3-04 / P3-07: drop the trailing ellipsis on the description
              // hint (ASCII-clean source). The trailing comma already signals
              // "and so on" without the Unicode glyph.
              hint: context.tr(
                pl: 'Zakres prac, obiekt, czas trwania zlecenia, zakwaterowanie',
                en: 'Scope, site, contract length, accommodation',
              ),
              validator: (v) => _minimumLength(v, 10),
            ),
            const SizedBox(height: 16),

            _SectionLabel(context.tr(pl: 'Kontakt', en: 'Contact')),
            const SizedBox(height: 8),
            _Field(
              label: context.tr(pl: 'E-mail', en: 'Email'),
              ctrl: _emailCtrl,
              validator: (v) => (v ?? '').trim().isEmpty ? null : Validators.email(v, language: context.language),
              keyboardType: TextInputType.emailAddress,
            ),
            const SizedBox(height: 10),
            _Field(
              label: context.tr(pl: 'Telefon', en: 'Phone'),
              ctrl: _phoneCtrl,
              limit: 32,
              keyboardType: TextInputType.phone,
            ),
            const SizedBox(height: 16),

            if (kJobsEnabled) ...[
            _SectionLabel(context.tr(pl: 'Płatność', en: 'Payment')),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: actionColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: actionColor.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.payments_outlined, color: actionColor),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr(
                            pl: '49 PLN za 30 dni publikacji',
                            en: '49 PLN for 30 days listed',
                          ),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          context.tr(
                            pl: 'Płatność otworzy się w przeglądarce. Oferta pojawi się po potwierdzeniu płatności.',
                            en: 'Payment opens in your browser. The listing appears after payment is confirmed.',
                          ),
                          style: TextStyle(
                              fontSize: 11, color: colors.onSurfaceVariant, height: 1.35),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            ],

            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _saving || !kJobsEnabled ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white,
                        ),
                      )
                    : const Icon(kJobsEnabled ? Icons.payments_outlined : Icons.lock_outline),
                label: Text(
                  _saving
                      ? context.tr(pl: 'Tworzę sesję…', en: 'Creating session…')
                      : context.tr(
                          pl: kJobsEnabled ? 'Opłać 49 PLN i opublikuj' : 'Publikowanie jest wyłączone',
                          en: kJobsEnabled ? 'Pay 49 PLN and publish' : 'Publishing is disabled',
                        ),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: actionColor,
                  foregroundColor: colors.brightness == Brightness.dark ? Colors.black : colors.onPrimary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr(pl: '* Pola wymagane', en: '* Required fields'),
              style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant, height: 1.4),
              textAlign: TextAlign.center,
            ),
          ],
          ),
        ),
      )),
      ),
    );
  }

  String? _minimumLength(String? value, int min) {
    final length = value?.trim().length ?? 0;
    if (length == 0) {
      return context.tr(pl: 'Pole wymagane', en: 'Required');
    }
    if (length < min) return context.tr(pl: 'Wymagana liczba znaków to co najmniej $min.', en: 'Enter at least $min characters.');
    return null;
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        color: colors.onSurfaceVariant,
        letterSpacing: 1.2,
      ),
    );
  }
}

class _Field extends StatelessWidget {
  final String label;
  final TextEditingController ctrl;
  final String? hint;
  final int maxLines;
  final int? limit;
  final TextInputType? keyboardType;
  final String? Function(String?)? validator;

  const _Field({
    required this.label,
    required this.ctrl,
    this.hint,
    this.maxLines = 1,
    this.limit,
    this.keyboardType,
    this.validator,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return TextFormField(
      controller: ctrl,
      maxLines: maxLines,
      maxLength: limit,
      keyboardType: keyboardType,
      validator: validator,
      style: TextStyle(color: colors.onSurface),
      decoration: InputDecoration(
        labelText: label,
        counterText: '',
        errorMaxLines: 3,
        labelStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
        hintText: hint,
        hintStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
        filled: true,
        fillColor: colors.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: actionColor, width: 1.2),
        ),
      ),
    );
  }
}
