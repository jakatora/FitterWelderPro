import '../widgets/workshop_app_bar.dart';
import '../widgets/fitter_measurement_diagram.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';

import '../i18n/app_language.dart';
import '../services/saddle_template.dart';
import '../services/saddle_print_layout.dart';
import '../theme/app_theme.dart' show kTextMut, kArc, kWorkshopFontFamily;
import '../widgets/number_field.dart';

// Saddle / coping template screen — inputs header + branch OD + angle,
// shows live preview of the cut profile, and exports a printable PDF
// template (offset table + scaled preview + 1:1 strip pages).
//
// Premium-tagged (PRO badge in title). Free while the global gate flag
// stays off; will be paywalled when `kPremiumGateEnforced` flips to true.

const _kBg = Color(0xFFF6F9F7);
const _kCard = Color(0xFFFFFFFF);
const _kBorder = Color(0xFFD8E3DD);
const _kAccent = kArc;
const _kTextSec = Color(0xFF41594F);
const _kTextMut = kTextMut; // token motywu (kontrast ≥ 4,5:1)
const _kAccentDim = Color(0x3326A69A);

// Pre-modulated colour constants (P1-20): hoisting these to top-level `const`
// lets every paint and decoration share one immutable Color instance instead
// of allocating a fresh one on each build / paint call.
const _kAccentCallout =
    Color(0x1426A69A); // _kAccent @ 8% — Try-this callout bg
const _kAccentCalloutBorder =
    Color(0x5926A69A); // _kAccent @ 35% — callout border
const _kAccentChipActive =
    Color(0x2E26A69A); // _kAccent @ 18% — angle chip active
const _kAccentChipBorder =
    Color(0x8026A69A); // _kAccent @ 50% — try-chip border
const _kErrorBg = Color(0x1AE57373); // red @ 10% — error box bg
const _kErrorBorder = Color(0x66E57373); // red @ 40% — error box border
const _kError = Color(0xFFA83C39);
const _kGridLine = Color(0x662C3354); // _kBorder @ 40% — preview grid
const _kGuideLine =
    Color(0x8055607A); // _kTextMut @ 50% — 0/90/180/270/360 guides
const _kBaseline = Color(0xFF203039);

// P1-39 — Typed failure cases for saddle template computation. The underlying
// service throws English-only `ArgumentError`s and previously we matched on
// the message substring inside the widget. That coupled UI copy to backend
// wording and made the error category invisible to callers (analytics, tests,
// future paywall gates). The enum gives every failure a stable identity and a
// localised (PL + EN) message via the extension getter below; the widget keeps
// no knowledge of the raw exception strings.
enum SaddleTemplateException {
  invalidGeometry, // OD ≤ 0 or non-finite numeric inputs
  branchExceedsHeader, // branchOdMm > headerOdMm
  angleOutOfRange, // angleDeg < 15 || > 90
  wallTooThick, // reserved for future wall-thickness sanity (see P1-30 saddle)
  unknown, // fallback when the service throws something we can't classify
}

extension SaddleTemplateExceptionMessage on SaddleTemplateException {
  // Returns a bilingual error string. Callers pass the literal user input so
  // the message can echo back the values the welder typed — matches the
  // pattern already established for header/branch OD diagnostics.
  String localized({
    required bool isEn,
    String? headerInput,
    String? branchInput,
    String? angleInput,
  }) {
    switch (this) {
      case SaddleTemplateException.invalidGeometry:
        return isEn
            ? 'Enter an outside diameter above 0 and up to 2000 mm'
            : 'Podaj średnicę zewnętrzną większą od zera, do 2000 mm.';
      case SaddleTemplateException.branchExceedsHeader:
        return isEn
            ? 'Branch OD (${branchInput ?? '?'}) must be ≤ header OD (${headerInput ?? '?'})'
            : 'OD rury bocznej (${branchInput ?? '?'}) musi być ≤ OD rury głównej (${headerInput ?? '?'})';
      case SaddleTemplateException.angleOutOfRange:
        return isEn
            ? 'Angle must be in [15°, 90°], got ${angleInput ?? '?'}°'
            : 'Kąt musi być w zakresie [15°, 90°], wpisano ${angleInput ?? '?'}°';
      case SaddleTemplateException.wallTooThick:
        return isEn
            ? 'Wall thickness exceeds pipe radius — check wall input'
            : 'Grubość ścianki przekracza promień rury — sprawdź wpis ścianki';
      case SaddleTemplateException.unknown:
        return isEn
            ? 'Could not compute template — check inputs'
            : 'Nie udało się policzyć szablonu — sprawdź wpisane wartości';
    }
  }
}

// Maps an arbitrary thrown object from the SaddleTemplate service to a typed
// enum case. The service still throws English `ArgumentError`, so this is the
// only place that touches the raw message text — anywhere else in the widget
// only deals with the enum.
SaddleTemplateException _classifySaddleError(Object e) {
  final raw = e is ArgumentError ? e.message.toString() : e.toString();
  if (raw.contains('Branch OD') && raw.contains('header OD')) {
    return SaddleTemplateException.branchExceedsHeader;
  }
  if (raw.contains('Angle must be')) {
    return SaddleTemplateException.angleOutOfRange;
  }
  return SaddleTemplateException.unknown;
}

class SaddleTemplateScreen extends StatefulWidget {
  const SaddleTemplateScreen({super.key, this.initialDiameters});
  final (String, String)? initialDiameters;

  @override
  State<SaddleTemplateScreen> createState() => _SaddleTemplateScreenState();
}

class _SaddleTemplateScreenState extends State<SaddleTemplateScreen> {
  final _headerCtrl = TextEditingController(text: '114.3');
  final _branchCtrl = TextEditingController(text: '60.3');
  final _projectCtrl = TextEditingController();
  final _angleCtrl = TextEditingController(text: '90');
  String _lastAngleText = '';
  double get _angleDeg => _parse(_angleCtrl);
  bool get _validAngle => _angleDeg >= 15 && _angleDeg <= 90;
  void _setAngle(double degrees) {
    _angleCtrl.text = degrees.round().toString();
  }

  SaddleTemplate? _template;
  SaddlePrintLayout? _printLayout;
  SaddlePrintTooLarge? _printError;
  String _lastHeaderText = '';
  String _lastBranchText = '';
  SaddleTemplateException? _errorKind;
  bool _exporting = false;
  // P1-39: defer the initial `_recompute` from initState to
  // didChangeDependencies. AppLanguageController locale may not be resolved
  // yet during initState on cold start (and InheritedWidget lookups are
  // disallowed there anyway); deferring lets the first error message render
  // in the right language without a swap-after-first-frame flicker.
  bool _didInitialCompute = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialDiameters case (final header, final branch)) {
      _headerCtrl.text = header;
      _branchCtrl.text = branch;
    }
    _angleCtrl.addListener(_inputChanged);
    _headerCtrl.addListener(_inputChanged);
    _branchCtrl.addListener(_inputChanged);
  }

  void _inputChanged() {
    if (!_didInitialCompute ||
        (_lastHeaderText == _headerCtrl.text &&
            _lastBranchText == _branchCtrl.text &&
            _lastAngleText == _angleCtrl.text)) {
      return;
    }
    _recompute();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInitialCompute) {
      _didInitialCompute = true;
      _recompute();
    }
  }

  @override
  void dispose() {
    _headerCtrl.dispose();
    _branchCtrl.dispose();
    _angleCtrl.dispose();
    _projectCtrl.dispose();
    super.dispose();
  }

  double _parse(TextEditingController c) => parseDecimal(c.text) ?? 0;

  void _recompute() {
    _lastAngleText = _angleCtrl.text;
    _lastHeaderText = _headerCtrl.text;
    _lastBranchText = _branchCtrl.text;
    final h = _parse(_headerCtrl);
    final b = _parse(_branchCtrl);
    // Guard zero/blank OD before the service: rb = 0 would yield
    // stripLengthMm = 0, which divides into Infinity inside the painter
    // (sx = dw / 0) and renders the marker-step hint as "co 0.0 mm" —
    // confusing nonsense for a fitter wrapping the paper template.
    if (!_validAngle ||
        h <= 0 ||
        b <= 0 ||
        h > 2000 ||
        b > 2000 ||
        !h.isFinite ||
        !b.isFinite) {
      setState(() {
        _template = null;
        _printLayout = null;
        _printError = null;
        _errorKind = _validAngle
            ? SaddleTemplateException.invalidGeometry
            : SaddleTemplateException.angleOutOfRange;
      });
      return;
    }
    try {
      final tpl = SaddleTemplate(
        headerOdMm: h,
        branchOdMm: b,
        angleDeg: _angleDeg,
      );
      SaddlePrintLayout? printLayout;
      SaddlePrintTooLarge? printError;
      try {
        printLayout = SaddlePrintLayout(tpl);
      } on SaddlePrintTooLarge catch (e) {
        printError = e;
      }
      setState(() {
        _template = tpl;
        _printLayout = printLayout;
        _printError = printError;
        _errorKind = null;
      });
    } catch (e) {
      setState(() {
        _template = null;
        _errorKind = _classifySaddleError(e);
        _printLayout = null;
        _printError = null;
      });
    }
  }

  // Resolves the active `_errorKind` to a bilingual string. Kept as an
  // instance helper because it needs the live controller text to echo back
  // user input in the message (header/branch OD, angle).
  String _resolveErrorMessage() {
    final kind = _errorKind;
    if (kind == null) return '';
    return kind.localized(
      isEn: context.language == AppLanguage.en,
      headerInput: _headerCtrl.text.trim(),
      branchInput: _branchCtrl.text.trim(),
      angleInput: _angleCtrl.text,
    );
  }

  // Welder/fitter usually inherits a "fish-mouth" tool with no explanation —
  // a tap on (i) shows the actual math so they trust the output and can
  // sanity-check edge cases (e.g. equal OD, shallow angles).
  void _showFormulaHelp() {
    final isEn = context.language == AppLanguage.en;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Row(
          children: [
            const Icon(Icons.functions, color: _kAccent, size: 20),
            const SizedBox(width: 8),
            Expanded(
                child: Text(
              isEn ? 'How is it calculated?' : 'Jak to się liczy?',
              style: const TextStyle(color: Color(0xFF203039), fontSize: 16),
            )),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isEn
                    ? 'Branch (R_b) crosses header (R_h). For a point at angle φ around the branch:'
                    : 'Rura boczna (R_b) przebija rurę główną (R_h). Dla punktu pod kątem φ wokół rury bocznej:',
                style: const TextStyle(
                    color: _kTextSec, fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _kBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: _kBorder),
                ),
                child: Text(
                  't(φ) = [√(R_h² − R_b²·sin²φ) + R_b·cosα·cosφ] / sinα\n'
                  'd(φ) = t(φ) − min(t)\n'
                  'wrap = 2π·R_b',
                  style: const TextStyle(
                    color: _kAccent,
                    fontSize: 12,
                    fontFamily: 'monospace',
                    height: 1.6,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                isEn
                    ? 'R_h and R_b are outside radii, α is the angle between the axes. min(t) is the continuous profile minimum, not the smallest table value. Depth d is measured from the longest-tip plane towards the body. Preview: 73 points including closure; PDF table: every 15°. The print contour is refined separately.'
                    : 'R_h i R_b to promienie zewnętrzne, α to kąt między osiami. min(t) to minimum całego konturu, nie najmniejsza wartość tabeli. Głębokość d mierzymy od płaszczyzny najdłuższych końców w stronę korpusu. Podgląd: 73 punkty z zamknięciem; tabela PDF: co 15°. Kontur do druku jest zagęszczany osobno.',
                style: const TextStyle(
                    color: _kTextSec, fontSize: 11, height: 1.5),
              ),
              const SizedBox(height: 8),
              Text(
                isEn
                    ? 'Centred outside-surface cylinder intersection. No wall thickness, bevel, gap or allowances. Check the joint documentation and fit before cutting.'
                    : 'Centralne przecięcie zewnętrznych powierzchni walców. Bez grubości ścianki, ukosowania, szczeliny i naddatków. Przed cięciem sprawdź dokumentację złącza i dopasowanie.',
                style: const TextStyle(
                    color: _kTextMut, fontSize: 10, height: 1.4),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'OK',
              style: TextStyle(color: _kAccent, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _exportPdf() async {
    final tpl = _template;
    if (tpl == null || _exporting || _printLayout == null) return;
    final project = _projectCtrl.text.trim();
    final language = context.language;
    setState(() => _exporting = true);
    try {
      await tpl.exportPdf(
        isEnglish: language == AppLanguage.en,
        projectName: project.isEmpty ? null : project,
        canShare: () =>
            mounted &&
            identical(_template, tpl) &&
            project == _projectCtrl.text.trim() &&
            language == context.language,
      );
    } on SaddleExportCancelled {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
        pl: 'Dane zmieniły się podczas eksportu. Wygeneruj PDF ponownie.',
        en: 'Inputs changed during export. Generate the PDF again.',
      ))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              pl: 'Nie udało się zapisać lub udostępnić PDF. Spróbuj ponownie.',
              en: 'Could not save or share the PDF. Try again.',
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: workshopAppBar(
        context,
        backgroundColor: _kCard,
        title: Text(
            context.tr(
                pl: 'Szablon siodła do druku', en: 'Printable saddle template'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: context.tr(
                pl: 'Wzór i jak liczymy', en: 'Formula & how it works'),
            icon: const Icon(Icons.help_outline, color: _kTextSec),
            onPressed: _showFormulaHelp,
          ),
        ],
      ),
      body: WorkspaceBody(
          child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // First-time coaching: brand-new user sees default 114.3 / 60.3 / 90°
          // without context. Quick presets map to common shop scenarios so
          // the welder can poke the tool and learn what changes the profile.
          if (widget.initialDiameters == null)
            _TrySomethingCallout(
              onPick: (header, branch, angle) {
                _headerCtrl.text = header.toStringAsFixed(1);
                _branchCtrl.text = branch.toStringAsFixed(1);
                _setAngle(angle);
              },
            ),
          const SizedBox(height: 10),
          _SectionCard(
            title: context.tr(pl: 'Wymiary rur', en: 'Pipe dimensions'),
            child: Column(
              children: [
                if (_validAngle)
                  FitterMeasurementDiagram(FitterMeasurement.saddle,
                      branchAngle: _angleDeg),
                _NumField(
                  label:
                      context.tr(pl: 'OD rury głównej', en: 'Header pipe OD'),
                  ctrl: _headerCtrl,
                  suffix: 'mm',
                ),
                const SizedBox(height: 10),
                _NumField(
                  label:
                      context.tr(pl: 'OD odgałęzienia', en: 'Branch pipe OD'),
                  ctrl: _branchCtrl,
                  suffix: 'mm',
                ),
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey('saddle-angle'),
                  controller: _angleCtrl,
                  keyboardType: numberKeyboard(),
                  inputFormatters: numberInputFormatters(signed: true),
                  decoration: InputDecoration(
                    labelText: context.tr(
                        pl: 'Kąt osi 15–90°', en: 'Axis angle 15–90°'),
                    suffixText: '°',
                    errorText: _validAngle
                        ? null
                        : context.tr(
                            pl: 'Wpisz kąt od 15° do 90°.',
                            en: 'Enter an angle from 15° to 90°.'),
                    errorMaxLines: 3,
                  ),
                ),
                Slider(
                  value: _angleDeg.clamp(15, 90).toDouble(),
                  min: 15,
                  max: 90,
                  divisions: 75,
                  semanticFormatterCallback: (_) => '${_angleCtrl.text}°',
                  activeColor: _kAccent,
                  inactiveColor: _kBorder,
                  onChanged: _setAngle,
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final preset in [30.0, 45.0, 60.0, 75.0, 90.0])
                      _AngleChip(
                        label: '${preset.toStringAsFixed(0)}°',
                        active: _angleDeg == preset,
                        onTap: () => _setAngle(preset),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _SectionCard(
            title: context.tr(
                pl: 'Opis (opcjonalnie)', en: 'Description (optional)'),
            child: TextField(
              controller: _projectCtrl,
              maxLength: 160,
              style: const TextStyle(color: Color(0xFF203039)),
              decoration: InputDecoration(
                hintText: context.tr(
                  pl: 'np. WP-3045',
                  en: 'e.g. WP-3045',
                ),
                hintStyle: const TextStyle(color: _kTextMut, fontSize: 13),
                helperText: context.tr(
                  pl: 'Opis trafi do PDF.',
                  en: 'Included in the PDF.',
                ),
                helperStyle: const TextStyle(color: _kTextMut, fontSize: 12),
                helperMaxLines: 5,
                filled: true,
                fillColor: _kBg,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: _kBorder),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: _kBorder),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: _kAccent, width: 1.2),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (_errorKind != null) ...[
            if (_validAngle) _ErrorBox(message: _resolveErrorMessage()),
          ] else if (_template != null) ...[
            RepaintBoundary(
                child: _PreviewCard(
                    key: ObjectKey(_template), template: _template!)),
            const SizedBox(height: 12),
            _MetricsRow(template: _template!),
            const SizedBox(height: 14),
            if (_printError != null) ...[
              _ErrorBox(
                  message: context.tr(
                      pl: 'Ten szablon wymaga ${_printError!.pages} kartek 1:1. Limit wynosi 100 kartek. Podgląd pozostaje dostępny; eksport jest zablokowany.',
                      en: 'This template needs ${_printError!.pages} actual-size sheets. The limit is 100 sheets. Preview remains available; export is blocked.')),
              const SizedBox(height: 12),
            ] else if (_printLayout != null) ...[
              Text(
                  context.tr(
                      pl: 'Druk 1:1 od strony 3. Arkusze A4 w układzie ${_printLayout!.columns} × ${_printLayout!.rows}. Zakładka 5 mm. Sprawdź obie podziałki 100 mm.',
                      en: 'Print at 100% from page 3. A4 grid ${_printLayout!.columns} × ${_printLayout!.rows}. Use a 5 mm overlap. Check both 100 mm bars.'),
                  style: const TextStyle(color: _kTextSec, fontSize: 12)),
              const SizedBox(height: 12),
            ],
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('saddle-pdf'),
                onPressed:
                    _exporting || _printLayout == null ? null : _exportPdf,
                icon: _exporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.picture_as_pdf_outlined),
                label: Text(
                  _exporting
                      ? context.tr(
                          pl: 'Generowanie PDF…', en: 'Generating PDF…')
                      : context.tr(
                          pl: 'Eksportuj szablon PDF',
                          en: 'Export PDF template'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: _kAccent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _kCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _kBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline, size: 16, color: _kAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.tr(
                      pl: 'Szablon to "fish-mouth" — rozwinięty profil cięcia owijany na rurze bocznej. '
                          'PDF zawiera tabelę co 15°, podgląd i strony 1:1. Połączenie centralne, bez naddatków na ściankę, ukosowanie i szczelinę. Sprawdź dokumentację przed cięciem.',
                      en: 'Template is a "fish-mouth" — unrolled cut profile wrapped around the branch pipe. '
                          'PDF contains a 15° table, preview and 1:1 sheets. Centred connection; wall, bevel and gap allowances are excluded. Check documentation before cutting.',
                    ),
                    style: const TextStyle(
                        fontSize: 11, color: _kTextSec, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      )),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Sub-widgets
// ═══════════════════════════════════════════════════════════════════════════

class _SectionCard extends StatelessWidget {
  final String title;
  final Widget child;
  const _SectionCard({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: _kTextMut,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _NumField extends StatelessWidget {
  final String label;
  final TextEditingController ctrl;
  final String? suffix;
  const _NumField({
    required this.label,
    required this.ctrl,
    this.suffix,
  });

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: ctrl,
      keyboardType: numberKeyboard(),
      inputFormatters: numberInputFormatters(signed: true),
      style: const TextStyle(color: Color(0xFF203039)),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: _kTextSec, fontSize: 12),
        suffixText: suffix,
        suffixStyle: const TextStyle(color: _kTextMut, fontSize: 11),
        filled: true,
        fillColor: _kBg,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: _kBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: _kBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: _kAccent, width: 1.2),
        ),
      ),
    );
  }
}

class _AngleChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _AngleChip(
      {required this.label, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // Wrap in a 48px-tall SizedBox so the tap target meets glove-on-fingertip
    // minimums; visual chip stays compact via the inner Container.
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        height: 48,
        child: Center(
          widthFactor: 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: active ? _kAccentChipActive : _kBg,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: active ? _kAccent : _kBorder,
                width: active ? 1.5 : 1,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                color: active ? _kAccent : _kTextSec,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  final String message;
  const _ErrorBox({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kErrorBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kErrorBorder),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: _kError, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 13, color: _kError),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricsRow extends StatelessWidget {
  final SaddleTemplate template;
  const _MetricsRow({required this.template});

  @override
  Widget build(BuildContext context) {
    final depth = _Metric(
        label: context.tr(pl: 'Maks. głębokość', en: 'Max depth'),
        value: _mm(context, template.maxDepthMm, 2),
        altValue: _mmAsInches(template.maxDepthMm));
    final wrap = _Metric(
        label: context.tr(pl: 'Obwód odgałęzienia', en: 'Branch circumference'),
        value: _mm(context, template.stripLengthMm, 2),
        altValue: _mmAsFeetInches(template.stripLengthMm));
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth < MediaQuery.textScalerOf(context).scale(350)) {
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [depth, const SizedBox(height: 8), wrap]);
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: depth),
        const SizedBox(width: 8),
        Expanded(child: wrap)
      ]);
    });
  }

  // Imperial hint for shops that still measure in inches. Welder sees
  // mm primarily (app base unit) and the inch reading right under it,
  // no toggle needed — glove-friendly.
  static String _mmAsInches(double mm) {
    final inches = mm / 25.4;
    return '${inches.toStringAsFixed(2)}"';
  }

  static String _mmAsFeetInches(double mm) {
    final totalInches = (mm / 25.4 * 10).round() / 10;
    if (totalInches < 12) return '${totalInches.toStringAsFixed(1)}"';
    final feet = totalInches ~/ 12;
    final rem = totalInches - feet * 12;
    return '$feet\' ${rem.toStringAsFixed(1)}"';
  }
}

class _Metric extends StatelessWidget {
  final String label;
  final String value;
  final String? altValue;
  const _Metric({required this.label, required this.value, this.altValue});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 12, color: _kTextMut)),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: _kAccent,
            ),
          ),
          if (altValue != null)
            Text(
              altValue!,
              style: const TextStyle(fontSize: 10, color: _kTextMut),
            ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Preview canvas — renders the cut profile using a CustomPainter.
// ═══════════════════════════════════════════════════════════════════════════
String _mm(BuildContext context, double value, int decimals) {
  final text = value.toStringAsFixed(decimals);
  return '${context.language == AppLanguage.en ? text : text.replaceAll('.', ',')} mm';
}

class _PreviewCard extends StatefulWidget {
  final SaddleTemplate template;
  const _PreviewCard({super.key, required this.template});
  @override
  State<_PreviewCard> createState() => _PreviewCardState();
}

class _PreviewCardState extends State<_PreviewCard> {
  int _step = 0;

  @override
  Widget build(BuildContext context) {
    final point = widget.template.pointAt(_step * 15.0);
    Widget readout(String label, double mm) =>
        Column(mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: const TextStyle(color: _kTextSec, fontSize: 12)),
          Text(_mm(context, mm, 2),
              style: const TextStyle(
                  fontSize: 16,
                  color: _kAccent,
                  fontWeight: FontWeight.w800,
                  fontFeatures: [FontFeature.tabularFigures()])),
        ]);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr(pl: 'PODGLĄD CIĘCIA', en: 'CUT PREVIEW'),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: _kTextMut,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
              builder: (_, box) => SizedBox(
                    height: (box.maxWidth / 2.5).clamp(128, 260).toDouble(),
                    width: double.infinity,
                    child: GestureDetector(
                      key: const ValueKey('saddle-profile'),
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (event) {
                        const pad = _CutProfilePainter.pad;
                        if (box.maxWidth <= 2 * pad) return;
                        final position = (event.localPosition.dx - pad) /
                            (box.maxWidth - 2 * pad);
                        setState(
                            () => _step = (position.clamp(0, 1) * 24).round());
                      },
                      child: CustomPaint(
                          painter: _CutProfilePainter(widget.template, point)),
                    ),
                  )),
          Row(children: [
            IconButton(
                key: const ValueKey('saddle-prev'),
                tooltip: context.tr(pl: 'Cofnij o 15°', en: 'Back 15°'),
                onPressed: _step == 0 ? null : () => setState(() => _step--),
                icon: const Icon(Icons.chevron_left)),
            Expanded(
                child: Text('${_step * 15}°',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: _kAccent,
                        fontWeight: FontWeight.bold,
                        fontSize: 18))),
            IconButton(
                key: const ValueKey('saddle-next'),
                tooltip: context.tr(pl: 'Dalej o 15°', en: 'Forward 15°'),
                onPressed: _step == 24 ? null : () => setState(() => _step++),
                icon: const Icon(Icons.chevron_right)),
          ]),
          Center(
              child: Wrap(
                  alignment: WrapAlignment.center,
                  runSpacing: 8,
                  spacing: 22,
                  children: [
                readout(
                    context.tr(pl: 'Łuk od 0°', en: 'Arc from 0°'), point.xMm),
                readout(
                    context.tr(pl: 'Głębokość', en: 'Cutback'), point.depthMm),
              ])),
          const SizedBox(height: 10),
          Text(
              context.tr(
                  pl: 'Dotknij wykresu lub wybierz punkt co 15°. Łuk mierz zawsze od 0°. Głębokość odmierz od najdłuższego końca w stronę korpusu.',
                  en: 'Tap the graph or step by 15°. Measure the arc from 0° and the cutback from the longest tip towards the pipe body.'),
              style: const TextStyle(fontSize: 12, color: _kTextSec)),
        ],
      ),
    );
  }
}

class _CutProfilePainter extends CustomPainter {
  final SaddleTemplate template;
  final SaddleCutPoint selected;
  static const pad = 20.0;
  _CutProfilePainter(this.template, this.selected);

  @override
  void paint(Canvas canvas, Size size) {
    // Background grid
    final bgPaint = Paint()..color = _kBg;
    canvas.drawRect(Offset.zero & size, bgPaint);

    final gridPaint = Paint()
      ..color = _kGridLine
      ..strokeWidth = 0.5;
    for (int i = 1; i < 24; i++) {
      if (i % 6 == 0) continue;
      final x = pad + (size.width - 2 * pad) * i / 24;
      canvas.drawLine(Offset(x, pad), Offset(x, size.height - pad), gridPaint);
    }
    for (int i = 1; i < 5; i++) {
      final y = pad + (size.height - 2 * pad) * i / 5;
      canvas.drawLine(Offset(pad, y), Offset(size.width - pad, y), gridPaint);
    }

    final dw = size.width - pad * 2;
    final dh = size.height - pad * 2;
    if (dw <= 0 || dh <= 0 || template.points.isEmpty) return;

    final sx = dw / template.stripLengthMm;
    if (!sx.isFinite) return;
    final maxD = math.max(template.maxDepthMm, 0.5);
    final sy = (dh * 0.85) / maxD;

    final baselineY = size.height - pad;

    // Fill
    final fillPath = Path();
    fillPath.moveTo(pad, baselineY);
    for (final p in template.points) {
      final x = pad + p.xMm * sx;
      final y = baselineY - p.depthMm * sy;
      fillPath.lineTo(x, y);
    }
    fillPath.lineTo(pad + template.stripLengthMm * sx, baselineY);
    fillPath.close();
    canvas.drawPath(fillPath, Paint()..color = _kAccentDim);

    // Stroke
    final strokePath = Path();
    bool first = true;
    for (final p in template.points) {
      final x = pad + p.xMm * sx;
      final y = baselineY - p.depthMm * sy;
      if (first) {
        strokePath.moveTo(x, y);
        first = false;
      } else {
        strokePath.lineTo(x, y);
      }
    }
    canvas.drawPath(
      strokePath,
      Paint()
        ..color = _kAccent
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );

    // Baseline
    canvas.drawLine(
      Offset(pad, baselineY),
      Offset(pad + template.stripLengthMm * sx, baselineY),
      Paint()
        ..color = _kBaseline
        ..strokeWidth = 1,
    );

    // 0°, 90°, 180°, 270°, 360° vertical guides
    for (final phi in [0, 90, 180, 270, 360]) {
      final phiRad = phi * math.pi / 180;
      final x = pad + (phiRad * template.branchOdMm / 2) * sx;
      canvas.drawLine(
        Offset(x, pad),
        Offset(x, baselineY),
        Paint()
          ..color = _kGuideLine
          ..strokeWidth = 0.5,
      );
      _drawText(canvas, '$phi°', Offset(x, 2), 11, _kTextSec);
    }
    final pos =
        Offset(pad + selected.xMm * sx, baselineY - selected.depthMm * sy);
    canvas.drawLine(
        Offset(pos.dx, pad),
        Offset(pos.dx, baselineY),
        Paint()
          ..color = _kAccent
          ..strokeWidth = 1.5);
    canvas.drawCircle(pos, 7, Paint()..color = _kCard);
    canvas.drawCircle(pos, 5, Paint()..color = _kAccent);
  }

  void _drawText(
      Canvas canvas, String text, Offset pos, double size, Color color) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
            fontFamily: kWorkshopFontFamily,
            color: color,
            fontSize: size,
            fontWeight: FontWeight.bold),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, pos - Offset(tp.width / 2, 0));
    tp.dispose();
  }

  @override
  bool shouldRepaint(_CutProfilePainter old) =>
      old.selected.phiDeg != selected.phiDeg ||
      old.template.headerOdMm != template.headerOdMm ||
      old.template.branchOdMm != template.branchOdMm ||
      old.template.angleDeg != template.angleDeg;
}

// First-time coaching strip — three tap-to-load scenarios that match common
// shop tie-ins (4"x2" 90° T, 6"x3" 45° lateral, 3"x3" equal-T 90°). Helps a
// brand-new user who has never used a saddle calculator: instead of staring
// at default numbers, they can poke a real case and watch the profile change.
class _TrySomethingCallout extends StatelessWidget {
  final void Function(double headerMm, double branchMm, double angle) onPick;
  const _TrySomethingCallout({required this.onPick});

  @override
  Widget build(BuildContext context) {
    final isEn = context.language == AppLanguage.en;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: _kAccentCallout,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kAccentCalloutBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.lightbulb_outline, size: 14, color: _kAccent),
              const SizedBox(width: 6),
              Expanded(
                  child: Text(
                isEn
                    ? 'Load example dimensions'
                    : 'Wczytaj przykładowe wymiary',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: _kAccent,
                  letterSpacing: 0.8,
                ),
              )),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _TryChip(
                label: isEn ? '4" x 2" • 90° T' : '4" x 2" • 90° T',
                onTap: () => onPick(114.3, 60.3, 90),
              ),
              _TryChip(
                label: isEn ? '6" x 3" • 45° lateral' : '6" x 3" • 45° skos',
                onTap: () => onPick(168.3, 88.9, 45),
              ),
              _TryChip(
                label: isEn ? '3" x 3" equal T' : '3" x 3" równy T',
                onTap: () => onPick(88.9, 88.9, 90),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TryChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _TryChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        decoration: BoxDecoration(
          color: _kBg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _kAccentChipBorder),
        ),
        child: Center(
          widthFactor: 1,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: _kAccent,
            ),
          ),
        ),
      ),
    );
  }
}
