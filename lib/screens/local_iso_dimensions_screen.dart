import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../features/pid_model/pid_project.dart' show localWords;
import '../i18n/app_language.dart';
import '../services/iso_scanner_ai.dart';
import '../services/local_iso_dimensions.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/iso_reference_photo.dart';
import '../widgets/scan_photo_comparison.dart';
import '../widgets/workshop_app_bar.dart';

/// Use the same on-device reader as P&ID. Cap the decoded bitmap before
/// handing it to the native OCR worker, including for large camera photos.
Future<List<double>> readLocalIsoLengths(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final desc = await ui.ImageDescriptor.encoded(buffer);
    try {
      final large = desc.width > 1800 || desc.height > 1800;
      final codec = await desc.instantiateCodec(
          targetWidth: large && desc.width >= desc.height ? 1800 : null,
          targetHeight: large && desc.height > desc.width ? 1800 : null);
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) return [];
          final raw = await localWords(
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
          if (raw == null) return [];
          final passes =
              (raw['orientations'] as List?)?.whereType<Map>() ?? [raw];
          return localDimensions([
            for (final pass in passes)
              for (final note
                  in (pass['notes'] as List? ?? const []).whereType<Map>())
                if (note['upright'] != false && note['text'] is String)
                  note['text'] as String,
          ]);
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      desc.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

class LocalIsoDimensionsScreen extends StatefulWidget {
  const LocalIsoDimensionsScreen(
      {super.key, required this.photo, this.reader = readLocalIsoLengths});
  final IsoReferencePhoto photo;
  final Future<List<double>> Function(Uint8List) reader;

  @override
  State<LocalIsoDimensionsScreen> createState() => _LocalIsoDimensionsState();
}

String _endName(BuildContext context, LocalIsoEnd end) => switch (end) {
      LocalIsoEnd.open => context.tr(pl: 'Koniec rury', en: 'Pipe end'),
      LocalIsoEnd.elbow90 =>
        context.tr(pl: 'Kolano 90° LR', en: '90° LR elbow'),
      LocalIsoEnd.elbow45 =>
        context.tr(pl: 'Kolano 45° LR', en: '45° LR elbow'),
      LocalIsoEnd.other =>
        context.tr(pl: 'Inny · do ustalenia', en: 'Other · check later'),
    };

class _LocalIsoDimensionsState extends State<LocalIsoDimensionsScreen> {
  final _runs = <LocalIsoRun>[];
  final _drawing = TextEditingController(),
      _sheet = TextEditingController(),
      _revision = TextEditingController();
  List<double>? _lengths;
  bool _failed = false;
  bool _showAll = false;
  final _latest = GlobalKey();
  bool _leaving = false;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final result = await widget.reader(widget.photo.bytes);
      if (mounted) setState(() => _lengths = result);
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _lengths = [];
        });
      }
    }
  }

  @override
  void dispose() {
    for (final c in [_drawing, _sheet, _revision]) {
      c.dispose();
    }
    super.dispose();
  }

  void _zoom() {
    FocusScope.of(context).unfocus();
    final title = tr('Podgląd ISO', 'ISO preview');
    Navigator.of(context).push(ownerBoundPageRoute<void>(
        builder: (_) => ScanPhotoComparison.photo(
            image: widget.photo.preview, title: title)));
  }

  Future<void> _edit({double? mm, int? index}) async {
    final value = await showOwnerBoundDialog<LocalIsoRun>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _RunDialog(
            zoom: _zoom, mm: mm, run: index == null ? null : _runs[index]));
    if (!mounted || value == null) return;
    setState(() {
      if (index == null) {
        _showAll = false;
        _runs.add(value);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final row = _latest.currentContext;
          if (mounted && row != null) {
            Scrollable.ensureVisible(row,
                alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                duration: const Duration(milliseconds: 220));
          }
        });
      } else {
        _runs[index] = value;
      }
    });
  }

  Future<void> _discard() async {
    if (_leaving) return;
    _leaving = true;
    final leave = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(tr(
                    'Porzucić niezapisane dane?', 'Discard unsaved details?')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(tr('Wróć', 'Keep editing'))),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(tr('Porzuć', 'Discard'))),
                ]));
    _leaving = false;
    if (mounted && leave == true) Navigator.pop(context);
  }

  void _save() {
    if (_runs.isEmpty) return;
    Navigator.pop(
        context,
        localIsoDraft(_runs,
            drawing: _drawing.text,
            sheet: _sheet.text,
            revision: _revision.text));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final values = _lengths;
    final dirty = _runs.isNotEmpty ||
        [_drawing, _sheet, _revision].any((c) => c.text.isNotEmpty);
    return PopScope<AiScanResult>(
        canPop: !dirty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _discard();
        },
        child: ScaffoldMessenger(
            child: Scaffold(
                appBar: workshopAppBar(context,
                    title: Text(tr('Wymiary offline', 'Offline dimensions'))),
                bottomNavigationBar: _runs.isEmpty ||
                        MediaQuery.viewInsetsOf(context).bottom > 0
                    ? null
                    : SafeArea(
                        top: false,
                        child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                            child: Center(
                                heightFactor: 1,
                                child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 620),
                                    child: SizedBox(
                                        width: double.infinity,
                                        child: FilledButton.icon(
                                            key: const Key('local-save'),
                                            onPressed: _save,
                                            icon:
                                                const Icon(Icons.save_outlined),
                                            label: Text(
                                                tr('Zapisz szkic ze zdjęciem',
                                                    'Save draft with photo'),
                                                textAlign: TextAlign.center))))))),
                body: SafeArea(
                    child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 700),
                            child: SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                  Material(
                                      color: theme
                                          .colorScheme.surfaceContainerHighest,
                                      clipBehavior: Clip.antiAlias,
                                      borderRadius: BorderRadius.circular(14),
                                      child: InkWell(
                                          onTap: _zoom,
                                          child: Stack(
                                              alignment: Alignment.bottomRight,
                                              children: [
                                                SizedBox(
                                                    height: (MediaQuery.sizeOf(
                                                                    context)
                                                                .height *
                                                            .26)
                                                        .clamp(118, 265)
                                                        .toDouble(),
                                                    width: double.infinity,
                                                    child: Image(
                                                        image: widget
                                                            .photo.preview,
                                                        fit: BoxFit.contain,
                                                        semanticLabel: tr(
                                                            'Powiększ zdjęcie ISO',
                                                            'Zoom ISO photo'))),
                                                const Padding(
                                                    padding: EdgeInsets.all(8),
                                                    child: CircleAvatar(
                                                        radius: 18,
                                                        child: Icon(
                                                            Icons.zoom_in))),
                                              ]))),
                                  const SizedBox(height: 12),
                                  Text(
                                      tr('Wybierz wymiar ISO',
                                          'Choose an ISO dimension'),
                                      style: theme.textTheme.titleLarge),
                                  const SizedBox(height: 4),
                                  Text(tr(
                                      'Zdjęcie zostaje na urządzeniu. Wybierz wymiar jednego odcinka w mm. Pomiń wymiary całkowite i rzuty.',
                                      'The photo stays on this device. Choose a single run in mm. Skip totals and projections.')),
                                  const SizedBox(height: 10),
                                  if (values == null) ...[
                                    const LinearProgressIndicator(),
                                    const SizedBox(height: 6),
                                    Text(tr('Szukam wymiarów w mm…',
                                        'Looking for dimensions in mm…'))
                                  ] else if (values.isEmpty)
                                    Text(_failed
                                        ? tr(
                                            'Odczyt niedostępny. Przepisz wymiar z rysunku.',
                                            'Reader unavailable. Enter a dimension from the drawing.')
                                        : tr(
                                            'Brak czytelnych wartości z oznaczeniem mm. Wpisz wymiar ręcznie.',
                                            'No readable values marked mm. Enter a dimension manually.'))
                                  else
                                    Wrap(spacing: 8, runSpacing: 4, children: [
                                      for (final v
                                          in _showAll ? values : values.take(6))
                                        ActionChip(
                                            avatar:
                                                const Icon(Icons.add, size: 17),
                                            label:
                                                Text('${localIsoNumber(v)} mm'),
                                            onPressed: () => _edit(mm: v)),
                                      if (values.length > 6)
                                        ActionChip(
                                            label: Text(_showAll
                                                ? tr('Zwiń', 'Show less')
                                                : tr(
                                                    'Wszystkie (${values.length})',
                                                    'All (${values.length})')),
                                            onPressed: () => setState(
                                                () => _showAll = !_showAll)),
                                    ]),
                                  Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                          key: const Key('local-manual'),
                                          onPressed: () => _edit(),
                                          icon: const Icon(Icons.edit_outlined),
                                          label: Text(tr('Wpisz wymiar',
                                              'Enter a dimension')))),
                                  if (_runs.isNotEmpty) ...[
                                    const Divider(),
                                    Text(
                                        tr('Odcinki (${_runs.length})',
                                            'Runs (${_runs.length})'),
                                        style: theme.textTheme.titleMedium),
                                    for (final (i, run) in _runs.indexed)
                                      Builder(
                                          key: i == _runs.length - 1
                                              ? _latest
                                              : null,
                                          builder: (itemContext) => ListTile(
                                              contentPadding: EdgeInsets.zero,
                                              title: Text(
                                                  '${i + 1}. ${localIsoNumber(run.mm)} mm · DN ${run.dn}'),
                                              subtitle: Text(
                                                  '${tr("Początek", "Start")} · ${_endName(context, run.start)}\n'
                                                  '${tr("Koniec", "End")} · ${_endName(context, run.end)}'),
                                              onTap: () => _edit(index: i),
                                              trailing: IconButton(
                                                  tooltip: tr('Usuń odcinek',
                                                      'Remove run'),
                                                  icon: const Icon(Icons
                                                      .remove_circle_outline),
                                                  onPressed: () {
                                                    setState(() =>
                                                        _runs.removeAt(i));
                                                    ScaffoldMessenger.of(
                                                        itemContext)
                                                      ..removeCurrentSnackBar()
                                                      ..showSnackBar(SnackBar(
                                                          content: Text(tr(
                                                              'Usunięto odcinek',
                                                              'Run removed')),
                                                          action:
                                                              SnackBarAction(
                                                                  label: tr(
                                                                      'Cofnij',
                                                                      'Undo'),
                                                                  onPressed:
                                                                      () {
                                                                    if (mounted) {
                                                                      setState(() => _runs.insert(
                                                                          i.clamp(
                                                                              0,
                                                                              _runs.length),
                                                                          run));
                                                                    }
                                                                  })));
                                                  }))),
                                    Text(tr(
                                        'Każdy odcinek jest osobny. Przed cięciem sprawdź wymiary, końce i odjęcia w przeglądzie.',
                                        'Runs are independent. Check dimensions, ends and deductions in review before cutting.')),
                                  ],
                                  ExpansionTile(
                                      tilePadding: EdgeInsets.zero,
                                      maintainState: true,
                                      title: Text(tr(
                                          'Dane rysunku', 'Drawing details')),
                                      children: [
                                        for (final (c, label) in [
                                          (
                                            _drawing,
                                            tr('Numer ISO', 'ISO number')
                                          ),
                                          (_sheet, tr('Arkusz', 'Sheet')),
                                          (_revision, tr('Rewizja', 'Revision'))
                                        ])
                                          Padding(
                                              padding: const EdgeInsets.only(
                                                  bottom: 10),
                                              child: TextField(
                                                  controller: c,
                                                  maxLength: 64,
                                                  onChanged: (_) =>
                                                      setState(() {}),
                                                  decoration: InputDecoration(
                                                      labelText: label,
                                                      counterText: ''))),
                                      ]),
                                ]))))))));
  }
}

class _RunDialog extends StatefulWidget {
  const _RunDialog({required this.zoom, this.run, this.mm});
  final VoidCallback zoom;
  final LocalIsoRun? run;
  final double? mm;
  @override
  State<_RunDialog> createState() => _RunDialogState();
}

class _RunDialogState extends State<_RunDialog> {
  final _form = GlobalKey<FormState>();
  late final _mm = TextEditingController(
      text: widget.run == null && widget.mm == null
          ? ''
          : localIsoNumber(widget.run?.mm ?? widget.mm!));
  late final _dn = TextEditingController(text: widget.run?.dn.toString() ?? '');
  late LocalIsoEnd? _start = widget.run?.start, _end = widget.run?.end;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  void dispose() {
    _mm.dispose();
    _dn.dispose();
    super.dispose();
  }

  bool _submitted = false;
  void _submit() {
    if (!_submitted) setState(() => _submitted = true);
    final invalid = _form.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      final first = invalid.first;
      FocusScope.of(context).unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (first.mounted) {
          Scrollable.ensureVisible(first.context, alignment: .6);
        }
      });
      return;
    }
    Navigator.pop(context, (
      mm: localIsoMm(_mm.text)!,
      dn: int.parse(_dn.text.trim()),
      start: _start!,
      end: _end!
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        title: Row(children: [
          Expanded(child: Text(tr('Odcinek', 'Pipe run'))),
          IconButton(
              onPressed: widget.zoom,
              tooltip: tr('Podgląd ISO', 'ISO preview'),
              icon: const Icon(Icons.zoom_in)),
        ]),
        content: SizedBox(
            width: 390,
            child: SingleChildScrollView(
                child: Form(
                    key: _form,
                    autovalidateMode: _submitted
                        ? AutovalidateMode.onUserInteraction
                        : AutovalidateMode.disabled,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(tr('Podaj wymiar z rysunku przed odjęciami.',
                          'Enter the drawing dimension before deductions.')),
                      const SizedBox(height: 16),
                      TextFormField(
                          key: const Key('local-mm'),
                          controller: _mm,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          decoration: InputDecoration(
                              labelText:
                                  tr('Wymiar ISO (mm)', 'ISO dimension (mm)'),
                              errorMaxLines: 3),
                          validator: (s) => localIsoMm(s ?? '') == null
                              ? tr('Wpisz mm, np. 1500,5',
                                  'Enter mm, e.g. 1500.5')
                              : null),
                      const SizedBox(height: 12),
                      TextFormField(
                          key: const Key('local-dn'),
                          controller: _dn,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                              labelText: 'DN', errorMaxLines: 3),
                          validator: (s) => RegExp(r'^[1-9][0-9]{0,3}$')
                                  .hasMatch(s?.trim() ?? '')
                              ? null
                              : tr('Wpisz DN z rysunku',
                                  'Enter the drawing DN')),
                      for (final first in [true, false])
                        Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: DropdownButtonFormField<LocalIsoEnd>(
                                key: Key(first ? 'local-start' : 'local-end'),
                                isExpanded: true,
                                initialValue: first ? _start : _end,
                                decoration: InputDecoration(
                                    labelText: first
                                        ? tr('Początek', 'Start')
                                        : tr('Koniec', 'End'),
                                    errorMaxLines: 3),
                                validator: (v) => v == null
                                    ? tr('Wskaż zakończenie', 'Choose an end')
                                    : null,
                                items: [
                                  for (final v in LocalIsoEnd.values)
                                    DropdownMenuItem(
                                        value: v,
                                        child: Text(_endName(context, v)))
                                ],
                                onChanged: (v) {
                                  if (first) {
                                    _start = v;
                                  } else {
                                    _end = v;
                                  }
                                })),
                    ])))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('Anuluj', 'Cancel'))),
          FilledButton(
              key: const Key('local-add'),
              onPressed: _submit,
              child: Text(widget.run != null
                  ? tr('Zapisz', 'Save')
                  : tr('Dodaj', 'Add')))
        ]);
  }
}
