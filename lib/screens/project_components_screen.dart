import '../database/component_library_dao.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/workshop_app_bar.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';

import '../database/component_heat_dao.dart';
import '../database/project_dao.dart';
import '../database/segment_dao.dart';
import '../i18n/app_language.dart';
import '../models/component_heat.dart';
import '../models/project.dart';
import '../services/heat_photo_storage.dart';
import '../services/heat_traceability.dart';
import '../widgets/component_icon.dart';
import '../widgets/heat_photo_source_buttons.dart';
import '../widgets/help_button.dart';

/// Heat numbers (material traceability) of a CUT project, per place: the
/// fitting a segment starts on (when it is not the previous one's end), its
/// pipe, the fitting it ends on. Every number is shown, can be corrected and
/// deleted; entries whose place no longer exists are listed apart.
class ProjectComponentsScreen extends StatelessWidget {
  final String projectId;
  const ProjectComponentsScreen({super.key, required this.projectId});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _ProjectComponentsBody(projectId: projectId, session: session),
      );
}

class _ProjectComponentsBody extends StatefulWidget {
  const _ProjectComponentsBody({required this.projectId, required this.session});
  final String projectId;
  final LocalRecordSession session;

  @override
  State<_ProjectComponentsBody> createState() => _ProjectComponentsScreenState();
}

class _ProjectComponentsScreenState extends State<_ProjectComponentsBody> {
  late final _projectDao = ProjectDao(captureOwner: widget.session.captureOwner);
  late final _segmentDao = SegmentDao(captureOwner: widget.session.captureOwner);
  late final _heatDao = ComponentHeatDao(captureOwner: widget.session.captureOwner);

  Project? _project;
  HeatTrace? _trace;
  bool _loading = true;
  bool _loadFailed = false;

  Future<void> _load() async {
    // Only the first load shows a spinner; a reload after an edit keeps the
    // list (and where the fitter scrolled to) on screen.
    final session = widget.session;
    final projectId = widget.projectId;
    try {
      final project = await _projectDao.getById(projectId);
      final segments = await _segmentDao.listForProject(projectId);
      final trace = await loadHeatTrace(projectId, segments, heats: _heatDao,
          library: ComponentLibraryDao(captureOwner: session.captureOwner));
      if (!mounted || !session.isCurrent) return;
      setState(() {
        _project = project;
        _trace = trace;
        _loading = false;
        _loadFailed = false;
      });
    } catch (error) {
      debugPrint('Project heat load: ${error.runtimeType}');
      if (!mounted || !session.isCurrent) return;
      setState(() {
        _project = null;
        _trace = null;
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _english => context.language == AppLanguage.en;

  Future<void> _addHeat(TracePoint point) async {
    final session = widget.session;
    final p = _project;
    if (p == null) return;
    final result = await showDialog<_HeatDialogResult>(
      context: context,
      builder: (_) => LocalRecordScope(
        originSession: session, restartOnAccountChange: false,
        builder: (_, __) => _HeatEntryDialog(session: session,
          piece: point.piece==null?null:point.segmentsLabel),
      ),
    );
    if (result == null || !mounted || !session.isCurrent) return;

    // The picker's path points into its own cache (or the gallery): cleared
    // with the cache and never part of a backup. Store a copy the app owns
    // in <documents>/heat_photos instead — copied only now, after "Zapisz",
    // so a cancelled dialog leaves no stray file behind.
    final pickedPath = result.imagePath;
    String? storedPath = pickedPath;
    var photoKeptAsLink = false;
    if (pickedPath != null) {
      try {
        storedPath = await persistPickedHeatPhoto(pickedPath, independentCopy: true);
      } catch (e) {
        // The heat number is the record; do not throw it away over a photo.
        debugPrint('ProjectComponents photo copy failed: $e');
        photoKeptAsLink = true;
      }
    }

    try {
      await _heatDao.add(
        projectId: p.id, segmentId: point.segment.id, side: point.side,
        expectedSegment: point.segment, piece:point.piece,
        heatNo: result.heatNo, imagePath: storedPath, note: result.note,
      );
    } catch (error) {
      if (storedPath != null && storedPath != pickedPath) await deleteUnusedHeatPhoto(storedPath);
      _showSaveError(error);
      return;
    }
    if (!mounted || !session.isCurrent) return;
    await _load();
    if (!mounted) return;
    if (photoKeptAsLink) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Zapisano numer wytopu, ale zdjęcia nie udało się skopiować do aplikacji '
              '— zapamiętano tylko odnośnik do oryginału.',
          en: 'Heat saved, but the photo could not be copied into the app '
              '— only a link to the original was kept.',
        )),
      ));
    }
  }

  Future<void> _editHeat(ComponentHeat heat) async {
    final session = widget.session;
    final result = await showDialog<_HeatDialogResult>(
      context: context,
      builder: (_) => LocalRecordScope(
        originSession: session, restartOnAccountChange: false,
        builder: (_, __) => _HeatEntryDialog(existing: heat, session: session),
      ),
    );
    if (result == null || !mounted || !session.isCurrent) return;
    try {
      if (result.delete) {
        await _heatDao.deleteById(heat.id);
        await deleteUnusedHeatPhoto(heat.imagePath);
      } else {
        await _heatDao.update(heat.id, heatNo: result.heatNo, note: result.note);
      }
    } catch (error) {
      _showSaveError(error);
      return;
    }
    if (mounted && session.isCurrent) await _load();
  }

  String _place(TracePoint point, HeatTrace trace) =>
      '${point.segmentsLabel} • ${tracePlaceLabel(point, english: _english, typeOf: trace.typeOf)}';

  Future<void> _assign(ComponentHeat heat, HeatTrace trace) async {
    final session = widget.session;
    if (!session.isCurrent) return;
    final target = await showModalBottomSheet<TracePoint>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => LocalRecordScope(
        originSession: session, restartOnAccountChange: false,
        builder: (context, _) => SafeArea(
          child: FractionallySizedBox(
            heightFactor: .85,
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: trace.points.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Row(children: [
                    Expanded(child: Text(context.tr(
                      pl: 'Wybierz element dla ${heat.heatNo}',
                      en: 'Choose a component for ${heat.heatNo}',
                    ), style: Theme.of(context).textTheme.titleMedium)),
                    CloseButton(onPressed: () => Navigator.pop(context)),
                  ]);
                }
                final point = trace.points[index - 1];
                return ListTile(
                  key: ValueKey('assign-to-${point.key}'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  leading: _leading(point,trace),
                  title: Text(_place(point,trace)),
                  onTap: () => Navigator.pop(context, point),
                );
              },
            ),
          ),
        ),
      ),
    );
    if (target == null || !mounted || !session.isCurrent) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => LocalRecordScope(
        originSession: session, restartOnAccountChange: false,
        builder: (context, _) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(16),
          title: Text(context.tr(pl: 'Przypisać wytop?', en: 'Assign heat number?')),
          content: Text('${heat.heatNo}\n\n${_place(target,trace)}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context),
              child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context,true),
              child: Text(context.tr(pl: 'Przypisz', en: 'Assign'))),
          ],
        ),
      ),
    );
    if (accepted != true || !mounted || !session.isCurrent) return;
    try {
      final count = await _heatDao.reassign(heat.id, segmentId: target.segment.id,
          side: target.side, piece:target.piece, expectedSegment: target.segment, expected: heat);
      if (count == 0 && mounted && session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
          pl: 'Dane zmieniły się. Sprawdź element i wybierz ponownie.',
          en: 'Details changed. Check the component and select it again.',
        ))));
      }
    } catch (error) {
      _showSaveError(error);
    }
    if (mounted && session.isCurrent) await _load();
  }

  void _showSaveError(Object error) {
    debugPrint('Project heat write: ${error.runtimeType}');
    if (!mounted || !widget.session.isCurrent) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
      pl: 'Nie udało się zapisać zmiany numeru wytopu.',
      en: 'Could not save the heat number change.',
    ))));
  }

  Widget _leading(TracePoint point, HeatTrace trace) {
    if (point.side == TraceSide.pipe) {
      return const Icon(Icons.straighten);
    }
    final category = point.symbol?.category;
    if (category != null) {
      return ComponentIcon(type: category == 'RED' ? 'REDUCER' : category);
    }
    final id = point.libraryId;
    final type = id == null ? null : trace.typeOf(id);
    if (type != null) return ComponentIcon(type: type);
    return const Icon(Icons.document_scanner_outlined);
  }

  @override
  Widget build(BuildContext context) {
    final p = _project;
    final trace = _trace;
    final unassigned = trace?.index.unplaced(trace.points) ?? const <ComponentHeat>[];

    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(context.tr(pl: 'Numery wytopów', en: 'Heat numbers')),
        actions: [HelpButton(help: kHelpProjectComponents)],
      ),
      body: WorkspaceBody(child: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadFailed
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(context.tr(pl: 'Nie udało się wczytać numerów wytopów.', en: 'Could not load the heat numbers.')),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      icon: const Icon(Icons.refresh),
                      onPressed: () { setState(() => _loading = true); _load(); },
                      label: Text(context.tr(pl: 'Spróbuj ponownie', en: 'Try again')),
                    ),
                  ]),
                ))
              : p == null || trace == null
              ? Center(child: Text(context.tr(pl: 'Nie znaleziono projektu', en: 'Project not found')))
              : trace.points.isEmpty && trace.index.isEmpty
                  ? Center(child: Text(context.tr(pl: 'Brak segmentów – dodaj segmenty.', en: 'No segments yet - add segments.')))
                  : ListView(
                      padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
                      children: [
                        if (trace.points.any((point)=>point.piece!=null))
                          Padding(padding:const EdgeInsets.fromLTRB(6,0,6,12),
                            child:Text(context.tr(
                              pl:'Rura podzielona na części. Wpisz wytop każdej sztuki według listy cięć.',
                              en:'Split pipe. Enter the heat for each piece shown on the cut list.'))),
                        if (unassigned.isNotEmpty)
                          Card(
                            margin: const EdgeInsets.only(bottom: 12),
                            color: Theme.of(context).colorScheme.secondaryContainer,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(context.tr(pl: 'Do sprawdzenia', en: 'Needs review'),
                                    style: Theme.of(context).textTheme.titleMedium),
                                Text(context.tr(
                                  pl: 'Sprawdź atest. Po zmianie elementu lub podziale rury wybierz właściwą część.',
                                  en: 'Check the certificate. If a component changed or a pipe was split, choose the correct piece.',
                                )),
                                for (final h in unassigned)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                                      _HeatChip(heat: h, onTap: () => _editHeat(h)),
                                      if (trace.points.isNotEmpty)
                                        OutlinedButton(
                                          key: ValueKey('assign-${h.id}'),
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
                                            minimumSize: const Size(48, 48),
                                          ),
                                          onPressed: () => _assign(h,trace),
                                          child: Text(context.tr(pl: 'Przypisz', en: 'Assign')),
                                        ),
                                    ]),
                                  ),
                              ]),
                            ),
                          ),
                        for (final point in trace.points)
                          _PlaceTile(
                            key: ValueKey('trace-${point.key}'),
                            leading: _leading(point, trace),
                            title: _place(point, trace),
                            heats: trace.index.forPoint(point),
                            onAdd: () => _addHeat(point),
                            onEdit: _editHeat,
                          ),
                      ],
                    )),
    );
  }
}

/// One place: what it is, its heat numbers (each tappable to correct or
/// delete) and a 48 dp "add" button.
class _PlaceTile extends StatelessWidget {
  const _PlaceTile({
    super.key,
    required this.leading,
    required this.title,
    required this.heats,
    required this.onAdd,
    required this.onEdit,
  });

  final Widget leading;
  final String title;
  final List<ComponentHeat> heats;
  final VoidCallback onAdd;
  final void Function(ComponentHeat) onEdit;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 12), child: leading),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 4),
                  Text(title.replaceAll(' mm', '\u00a0mm'),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  if (heats.isEmpty)
                    Text(
                      context.tr(pl: 'brak numeru wytopu', en: 'no heat number'),
                      style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final h in heats)
                          _HeatChip(heat: h, onTap: () => onEdit(h)),
                      ],
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.tr(pl: 'Dodaj numer wytopu', en: 'Add heat'),
              icon: const Icon(Icons.add),
              onPressed: onAdd,
            ),
          ],
        ),
      ),
    );
  }
}

class _HeatChip extends StatelessWidget {
  const _HeatChip({required this.heat, required this.onTap});

  final ComponentHeat heat;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: context.tr(pl: 'Popraw lub usuń', en: 'Edit or delete'),
      child: OutlinedButton(
        key: ValueKey('heat-${heat.id}'),
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          backgroundColor: colors.surface,
          foregroundColor: colors.onSurface,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(heat.imagePath == null ? Icons.local_fire_department_outlined : Icons.photo_outlined,
              size: 18, color: colors.primary),
          const SizedBox(width: 6),
          Flexible(child: Text(
            heat.heatNo.trim().isEmpty
                ? context.tr(pl:'Uzupełnij numer',en:'Enter heat number')
                : heat.note == null ? heat.heatNo : '${heat.heatNo} · ${heat.note}',
            textAlign: TextAlign.start,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          )),
        ]),
      ),
    );
  }
}

class _HeatDialogResult {
  const _HeatDialogResult({
    required this.heatNo,
    required this.note,
    this.imagePath,
    this.delete = false,
  });

  final String heatNo;
  final String? note;
  final String? imagePath;
  final bool delete;
}

/// Add ([existing] null: number, note, optional photo) or correct / delete
/// one heat entry. Pops a [_HeatDialogResult] or null (cancel).
class _HeatEntryDialog extends StatefulWidget {
  const _HeatEntryDialog({this.existing, this.piece, required this.session});
  final String? piece;
  final LocalRecordSession session;

  final ComponentHeat? existing;

  @override
  State<_HeatEntryDialog> createState() => _HeatEntryDialogState();
}

class _HeatEntryDialogState extends State<_HeatEntryDialog> {
  late final _heat = TextEditingController(text: widget.existing?.heatNo ?? '');
  late final _note = TextEditingController(text: widget.existing?.note ?? '');
  String? _imgPath;
  String? _error;

  bool get _editing => widget.existing != null;

  @override
  void dispose() {
    _heat.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() {
    final heat = ComponentHeatDao.normalizeHeatNo(_heat.text);
    if (heat.isEmpty) {
      // It used to close as if saved and write nothing, the photo lost too.
      setState(() => _error = context.tr(
          pl: 'Wpisz numer wytopu (heat).', en: 'Enter the heat number.'));
      return;
    }
    Navigator.pop(
      context,
      _HeatDialogResult(heatNo: heat, note: _note.text, imagePath: _imgPath),
    );
  }

  Future<void> _delete() async {
    final session = widget.session;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => LocalRecordScope(
        originSession: session, restartOnAccountChange: false,
        builder: (ctx, _) => AlertDialog(
        title: Text(context.tr(pl: 'Usunąć numer wytopu?', en: 'Delete heat number?')),
        content: Text(widget.existing!.heatNo),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.tr(pl: 'Usuń', en: 'Delete')),
          ),
        ],
      ),
      ),
    );
    if (ok != true || !mounted) return;
    Navigator.pop(
      context,
      _HeatDialogResult(heatNo: widget.existing!.heatNo, note: null, delete: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final existingPhoto = widget.existing?.imagePath;
    return AlertDialog(
      title: Text(_editing
          ? context.tr(pl: 'Numer wytopu', en: 'Heat number')
          : widget.piece==null ? context.tr(pl: 'Dodaj numer wytopu', en: 'Add HEAT (optional photo)')
          : context.tr(pl: 'Wytop · ${widget.piece}', en: 'Heat · ${widget.piece}')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('heat-number-field'),
              controller: _heat,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: context.tr(pl: 'Numer wytopu', en: 'Heat number'),
                errorText: _error,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              decoration: InputDecoration(labelText: context.tr(pl: 'Notatka (opcjonalnie)', en: 'Note (optional)')),
            ),
            if (_editing && existingPhoto != null) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 160,
                width: double.infinity,
                child: File(existingPhoto).existsSync()
                    ? InteractiveViewer(
                        child: Image.file(File(existingPhoto),
                            fit: BoxFit.contain, cacheWidth: 1080,
                            errorBuilder: (context, _, __) => Center(child: Text(context.tr(
                              pl: 'Nie udało się odczytać zdjęcia.', en: 'The photo could not be read.',
                            )))))
                    : Center(child: Text(context.tr(pl: 'Plik nie istnieje', en: 'File does not exist'))),
              ),
            ],
            if (!_editing) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(_imgPath == null
                    ? context.tr(pl: 'Zdjęcie etykiety / atestu (opcjonalnie)', en: 'Label / certificate photo (optional)')
                    : context.tr(pl: 'Zmień zdjęcie', en: 'Change photo')),
              ),
              const SizedBox(height: 8),
              // Aparat / Galeria na telefonie, wybór pliku na desktopie.
              HeatPhotoSourceButtons(
                onPicked: (path) => setState(() => _imgPath = path),
              ),
              if (_imgPath != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    context.tr(
                      pl: 'Wybrane: ${File(_imgPath!).path.split(Platform.pathSeparator).last}',
                      en: 'Selected: ${File(_imgPath!).path.split(Platform.pathSeparator).last}',
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        if (_editing)
          TextButton(
            onPressed: _delete,
            child: Text(context.tr(pl: 'Usuń', en: 'Delete')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
        ),
        ElevatedButton(onPressed: _save, child: Text(context.tr(pl: 'Zapisz', en: 'Save'))),
      ],
    );
  }
}
