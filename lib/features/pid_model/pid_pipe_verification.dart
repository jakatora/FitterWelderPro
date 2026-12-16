import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInputFormatter;
import '../../widgets/number_field.dart';
import '../../i18n/app_language.dart';
import '../../widgets/workshop_app_bar.dart';
import '../../widgets/account_session_popup.dart';
import 'pid_connection_view.dart';
import 'pid_info.dart';
import 'pid_location.dart';
import 'pid_reader.dart';

bool _identifier(String value, int maxLength) =>
    value.length <= maxLength &&
    RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(value) &&
    !RegExp(r'[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069?]')
        .hasMatch(value);

/// Manual evidence belongs to a single photographed stroke. A checked line
/// is not a new connection, a flow direction or an engineering record.
PidInfo? verifyPhotoPipe(PidInfo prior, String line, String size, String code) {
  final route = line.trim(), dn = size.trim(), fluid = code.trim();
  if (!prior.canVerifyPipe ||
      !_identifier(route, 80) ||
      !RegExp(r'^[1-9]\d{0,3}$').hasMatch(dn) ||
      (fluid.isNotEmpty && !_identifier(fluid, 40))) {
    return null;
  }
  final mirroredTag = prior.tag.isNotEmpty && prior.tag == prior.route;
  return PidInfo.read({
    ...prior.toJson(),
    if (mirroredTag) 'tag': route,
    'route': route,
    'localRoute': false,
    'routeConflict': false,
    'dn': dn,
    'dnOrigin': 'manual',
    'userFluid': {'route': route, 'dn': dn, 'code': fluid},
    'source': PidSource.edited.name,
  });
}

// Strip only a complete DN label. Retain mixed or fractional input so that
// validation cannot silently accept the old value or join digits on paste.
final _pastedDn = RegExp(r'^DN[ \t\u00a0]*([1-9]\d{0,3})$', caseSensitive: false);
final _dnInput = TextInputFormatter.withFunction((previous, next) {
  if (!next.composing.isCollapsed) return next;
  final digits = _pastedDn.firstMatch(next.text.trim())?.group(1);
  if (digits == null) return next;
  return TextEditingValue(
    text: digits,
    selection: TextSelection.collapsed(offset: digits.length),
  );
});

class PidPipeVerification extends StatefulWidget {
  const PidPipeVerification(
      {super.key,
      required this.drawing,
      required this.part,
      required this.turns,
      this.legend,
      required this.save});
  final (Uint8List, int)? legend;
  final PidDrawing drawing;
  final PipeTrace part;
  final int turns;
  final Future<bool> Function(PidInfo) save;
  @override
  State<PidPipeVerification> createState() => _PipeVerificationState();
}

class _PipeVerificationState extends State<PidPipeVerification> {
  final form = GlobalKey<FormState>();
  PidInfo get info => widget.part.info;
  late final line = TextEditingController(
      text: info.routeConflict ||
              info.localRoute ||
              (info.source != PidSource.edited &&
                  RegExp(r'^L-\d+$').hasMatch(info.route))
          ? ''
          : info.route);
  late final size =
      TextEditingController(text: info.dnOrigin == 'conflict' ? '' : info.dn);
  late final code = TextEditingController(text: info.pipeFluidCode);
  bool saving = false, failed = false, conflict = false, resetCode = false;

  @override
  void dispose() {
    line.dispose();
    size.dispose();
    code.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  void identityChanged(String _) {
    if (code.text.isNotEmpty) {
      code.clear();
      setState(() => resetCode = true);
    }
  }

  Future<void> submit() async {
    if (saving || conflict || !form.currentState!.validate()) return;
    final next = verifyPhotoPipe(info, line.text, size.text, code.text);
    if (next == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      saving = true;
      failed = false;
    });
    try {
      final ok = await widget.save(next);
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => conflict = true);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.part, sheet = widget.drawing;
    final region =
        Rect.fromPoints(Offset(t.x1, t.y1), Offset(t.x2, t.y2)).inflate(3);
    // Keep room for the original labels and arrows around both endpoints,
    // including across the pipe when the sheet is turned by a quarter turn.
    final bounds = Rect.fromCircle(
            center: region.center, radius: math.max(16, region.longestSide * .8))
        .intersect(Rect.fromLTWH(
            0, 0, sheet.width.toDouble(), sheet.height.toDouble()));
    final locked = saving || conflict;
    final theme = Theme.of(context);
    final disputed = info.routeConflict || info.dnOrigin == 'conflict';
    final map = ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: PidConnectionMap(
            drawing: sheet,
            turns: widget.turns,
            current: t,
            parts: const [],
            strokes: [t],
            arrows: const [],
            frame: bounds,
            go: (_) {},
            name: (_) => ''));
    final fields = Form(
        key: form,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Tylko zaznaczony odcinek', 'Selected section only'),
              style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(disputed
              ? tr('Odczyty są sprzeczne. Przepisz dane z arkusza.',
                  'Conflicting readings. Copy the values from the sheet.')
              : tr(
                  'Porównaj z rysunkiem i legendą. Kierunek i połączenia pozostaną bez zmian.',
                  'Check the drawing and legend. Direction and connections stay unchanged.')),
          if (info.original.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${tr("Odczyt", "Reading")} · ${info.original}')),
          const SizedBox(height: 20),
          TextFormField(
              key: const Key('pipe-check-line'),
              controller: line,
              readOnly: locked,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              onChanged: identityChanged,
              decoration: InputDecoration(
                  labelText: tr('Numer linii', 'Line number'),
                  errorMaxLines: 4),
              validator: (s) => _identifier(s!.trim(), 80)
                  ? null
                  : tr('Wpisz numer z arkusza, do 80 znaków.',
                      'Use the line number on the sheet, up to 80 characters.')),
          const SizedBox(height: 16),
          TextFormField(
              key: const Key('pipe-check-dn'),
              controller: size,
              readOnly: locked,
              keyboardType: numberKeyboard(decimal: false),
              inputFormatters: [_dnInput],
              textInputAction: TextInputAction.next,
              onChanged: identityChanged,
              decoration: InputDecoration(labelText: 'DN', errorMaxLines: 4),
              validator: (s) => RegExp(r'^[1-9]\d{0,3}$').hasMatch(s!.trim())
                  ? null
                  : tr('Wpisz liczbę DN, np. 50.',
                      'Enter the DN number, e.g. 50.')),
          const SizedBox(height: 16),
          TextFormField(
              key: const Key('pipe-check-code'),
              controller: code,
              readOnly: locked,
              autocorrect: false,
              onChanged: (_) {
                if (resetCode) setState(() => resetCode = false);
              },
              decoration: InputDecoration(
                  labelText: tr('Kod medium', 'Fluid code'),
                  errorMaxLines: 4,
                  helperMaxLines: 6,
                  helperText: resetCode
                      ? tr('Po zmianie linii lub DN sprawdź kod ponownie.',
                          'Line or DN changed. Check the code again.')
                      : tr('Opcjonalnie. Jeśli nie znasz kodu, zostaw puste.',
                          'Optional. Leave blank if the code is unknown.')),
              validator: (s) => s!.trim().isEmpty || _identifier(s.trim(), 40)
                  ? null
                  : tr('Wpisz kod z legendy, do 40 znaków.',
                      'Use the code from the legend, up to 40 characters.')),
          const SizedBox(height: 16),
          if (failed || conflict)
            Text(
                conflict
                    ? tr(
                        'Arkusz się zmienił. Otwórz go ponownie. Zmiany nie zapisano.',
                        'Sheet changed. Reopen it. No change was saved.')
                    : tr('Zapis się nie udał. Spróbuj ponownie.',
                        'Could not save. Try again.'),
                key: const Key('pipe-check-error'),
                style: TextStyle(color: theme.colorScheme.error)),
          if (conflict) ...[
            const SizedBox(height: 12),
            OutlinedButton(
                key: const Key('pipe-check-dismiss'),
                onPressed: () => Navigator.pop(context),
                child: Text(tr('Zamknij', 'Close'))),
          ] else
            FilledButton.icon(
                key: const Key('pipe-check-save'),
                onPressed: saving ? null : submit,
                icon: const Icon(Icons.check),
                label: Text(tr('Potwierdź dane', 'Confirm details'))),
          if (saving) const LinearProgressIndicator(),
        ]));
    final photo = Column(children: [
      SizedBox(height: 186, child: map),
      Wrap(alignment: WrapAlignment.center, children: [
        TextButton.icon(
            key: const Key('pipe-check-sheet'),
            onPressed: locked
                ? null
                : () => showOwnerBoundDialog<void>(
                    context: context,
                    builder: (_) => PidPartLocation(
                        drawing: sheet,
                        region: region,
                        turns: widget.turns,
                        area: true,
                        title: tr('Odcinek na arkuszu', 'Section on sheet'))),
            icon: const Icon(Icons.zoom_out_map),
            label: Text(tr('Cały arkusz', 'Full sheet'))),
        if (widget.legend case final legend?)
          TextButton.icon(
              key: const Key('pipe-check-legend'),
              onPressed: locked
                  ? null
                  : () => showOwnerBoundDialog<void>(
                      context: context,
                      builder: (ctx) => Dialog.fullscreen(
                          child: Scaffold(
                              appBar: workshopAppBar(ctx,
                                  leading: const CloseButton(),
                                  title: Text(tr('Legenda', 'Legend'))),
                              body: SafeArea(
                                  child: InteractiveViewer(
                                      maxScale: 12,
                                      child: Center(
                                          child: RotatedBox(
                                              quarterTurns: legend.$2,
                                              child: Image.memory(legend.$1,
                                                  width:double.infinity,
                                                  height:double.infinity,
                                                  fit: BoxFit.contain,
                                                  errorBuilder: (_, __, ___) =>
                                                      Text(tr(
                                                          'Nie można otworzyć legendy.', 'Cannot open the legend.')))))))))),
              icon: const Icon(Icons.menu_book_outlined),
              label: Text(tr('Legenda', 'Legend'))),
      ]),
    ]);
    return PopScope(
        canPop: !saving,
        child: Dialog.fullscreen(
            child: Scaffold(
                appBar: workshopAppBar(context,
                    leading: saving ? const SizedBox() : const CloseButton(),
                    title: Text(tr('Dane rury', 'Pipe details'))),
                body: SafeArea(child: LayoutBuilder(builder: (ctx, box) {
                  final wide = box.maxWidth >= 760;
                  return Center(
                      child: ConstrainedBox(
                          constraints:
                              BoxConstraints(maxWidth: wide ? 960 : 520),
                          child: SingleChildScrollView(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 12, 16, 24),
                              child: wide
                                  ? Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                          Expanded(child: photo),
                                          const SizedBox(width: 24),
                                          Expanded(child: fields)
                                        ])
                                  : Column(children: [
                                      photo,
                                      const SizedBox(height: 8),
                                      fields
                                    ]))));
                })))));
  }
}
