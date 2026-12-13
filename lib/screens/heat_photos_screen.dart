import '../widgets/local_record_scope.dart';
import '../widgets/workshop_app_bar.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:uuid/uuid.dart';

import '../database/component_library_dao.dart';
import '../database/heat_photo_dao.dart';
import '../database/project_dao.dart';
import '../database/segment_dao.dart';
import '../i18n/app_language.dart';
import '../models/heat_photo.dart';
import '../services/heat_photo_capture.dart';
import '../services/android_photo_recovery.dart';
import '../services/heat_photo_storage.dart';
import '../widgets/heat_photo_source_buttons.dart';
import '../widgets/help_button.dart';
import '../models/library_component.dart';
import '../models/project.dart';
import '../utils/haptic.dart';

class HeatPhotosScreen extends StatelessWidget {
  final String projectId;
  const HeatPhotosScreen({super.key, required this.projectId});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _HeatPhotosBody(projectId: projectId, session: session),
      );
}

class _HeatPhotosBody extends StatefulWidget {
  const _HeatPhotosBody({required this.projectId, required this.session});
  final String projectId;
  final LocalRecordSession session;

  @override
  State<_HeatPhotosBody> createState() => _HeatPhotosScreenState();
}

class _HeatPhotosScreenState extends State<_HeatPhotosBody> {
  late final _projectDao = ProjectDao(captureOwner: widget.session.captureOwner);
  late final _libDao = ComponentLibraryDao(captureOwner: widget.session.captureOwner);
  late final _dao = HeatPhotoDao(captureOwner: widget.session.captureOwner);

  Project? _project;
  List<HeatPhoto> _items = [];
  List<LibraryComponent> _library = [];
  bool _loading = true;
  bool _loadFailed = false;
  bool _picking = false;

  Future<void> _load() async {
    if (!mounted) return;
    try {
      final p = await _projectDao.getById(widget.projectId);
      final lib = <String, LibraryComponent>{};
      if (p != null) {
        // Every size the project runs through, not just the one it started on:
        // fittings behind a reducer used to be impossible to pick.
        final sizes = <String, (double, double)>{
          '${p.diameterMm}|${p.wallThicknessMm}': (
            p.diameterMm,
            p.wallThicknessMm
          ),
          for (final s in await SegmentDao(captureOwner: widget.session.captureOwner).listForProject(p.id))
            '${s.diameterMm}|${s.wallThicknessMm}': (
              s.diameterMm,
              s.wallThicknessMm
            ),
        };
        for (final (d, w) in sizes.values) {
          for (final c in await _libDao.listFor(
            materialGroup: p.materialGroup,
            currentDiameter: d,
            wallThickness: w,
          )) {
            lib[c.id] = c;
          }
        }
      }
      final rows = await _dao.listForProject(widget.projectId);
      if (!mounted) return;
      setState(() {
        _project = p;
        _library = lib.values.toList();
        _items = rows;
        _loading = false;
        _loadFailed = false;
      });
    } catch (error) {
      debugPrint('Heat photos load: ${error.runtimeType}');
      if (!mounted) return;
      setState(() {
        _project = null;
        _items = [];
        _library = [];
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _load().then((_) => _recoverLostPhoto());
  }

  /// Android potrafi zabić aplikację, gdy aparat jest otwarty (mało pamięci).
  /// Zdjęcie wtedy nie wraca do `pickImage`, tylko czeka w `retrieveLostData`
  /// — bez tego monter zrobiłby zdjęcie etykiety i nic by się nie zapisało.
  Future<void> _recoverLostPhoto() async {
    if (!mounted || _project == null) return;
    String? lost;
    try {
      final owner = await widget.session.captureOwner();
      if (!mounted) return;
      lost = await AndroidPhotoRecovery.recoverHeatPhoto(
        owner, widget.projectId, HeatPhotoPicker.instance.retrieveLost);
    } catch (e) {
      debugPrint('HeatPhotos retrieveLost: $e');
    }
    if (lost == null || !mounted || !widget.session.isCurrent) return;
    await _addFromPath(lost);
  }

  Future<void> _add() async {
    if (_picking || _project == null) return;
    setState(() => _picking = true);
    try {
      final owner = await widget.session.captureOwner();
      if (!mounted || !owner.isCurrent) return;
      final path = await showHeatPhotoSourceSheet(context, owner: owner, projectId: widget.projectId);
      if (path == null || !mounted || !owner.isCurrent) return;
      await _addFromPath(path);
    } catch (error) {
      debugPrint('HeatPhotos add: ${error.runtimeType}');
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          context.tr(pl: 'Nie udało się dodać zdjęcia. Spróbuj ponownie.',
              en: 'Could not add the photo. Please try again.'),
        )));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _addFromPath(String path) async {
    final session = widget.session;
    final p = _project;
    if (p == null) return;

    LibraryComponent? selected;
    var note = '';
    var heat = '';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => LocalRecordScope(
        originSession: session, restartOnAccountChange: false,
        builder: (ctx, _) => AlertDialog(
        title: Text(
            context.tr(pl: 'Opisz zdjęcie', en: 'Add HEAT number (optional)')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.file(File(path), width: 52, height: 52,
                    fit: BoxFit.cover, cacheWidth: 160, excludeFromSemantics: true,
                    errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined)),
                ),
                title: Text(ctx.tr(pl: 'Powiększ zdjęcie', en: 'Enlarge photo')),
                trailing: const Icon(Icons.zoom_in),
                onTap: () => _showFull(ctx, File(path), heatNo: heat),
              ),
              const SizedBox(height: 8),
              // The screen is called "Heat numbers" but had no field for one:
              // the number could only go into the free-text note.
              TextField(
                key: const ValueKey('heat-photo-heat-no'),
                onChanged: (value) => heat = value.trim(),
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  labelText: context.tr(
                      pl: 'Numer wytopu (opcjonalnie)', en: 'Heat number'),
                ),
              ),
              const SizedBox(height: 12),
              if (_library.isEmpty)
                // Empty library would render a tappable-but-empty dropdown —
                // confusing on shop floor. Show a clear hint instead.
                InputDecorator(
                  decoration: InputDecoration(
                      labelText: context.tr(
                          pl: 'Komponent (opcjonalnie)',
                          en: 'Component (optional)')),
                  child: Text(
                    context.tr(
                        pl: 'Brak pasujących komponentów w bibliotece',
                        en: 'No matching components in library'),
                    style: const TextStyle(color: Color(0xFF41594F)),
                  ),
                )
              else
                DropdownButtonFormField<LibraryComponent>(
                  isExpanded: true,
                  itemHeight: null,
                  initialValue: selected,
                  decoration: InputDecoration(
                      labelText: context.tr(
                          pl: 'Komponent (opcjonalnie)',
                          en: 'Component (optional)')),
                  items: _library
                      .map((c) => DropdownMenuItem(
                            value: c,
                            child: Text(c.displayLabel(),
                                overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (v) => selected = v,
                ),
              const SizedBox(height: 12),
              TextField(
                onChanged: (value) => note = value.trim(),
                decoration: InputDecoration(
                    labelText: context.tr(
                        pl: 'Notatka (opcjonalnie)', en: 'Note (optional)')),
              )
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.tr(pl: 'Zapisz', en: 'Save'))),
        ],
      ),
      ),
    );

    // 'Anuluj' (or dismiss by tapping outside) returns null/false — abort
    // without writing a record.
    if (confirmed != true || !mounted || !session.isCurrent) return;

    // The picker hands back a path inside its volatile cache (camera shots
    // included); that copy is wiped on cache-clear, which would silently
    // destroy the heat/MTR traceability evidence. Copy the file into
    // <documents>/heat_photos (covered by the backup) and store THAT path.
    String persistentPath;
    try {
      persistentPath = await persistPickedHeatPhoto(path, independentCopy: true);
    } catch (e) {
      debugPrint('HeatPhotos copy failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się zapisać zdjęcia', en: 'Failed to save photo')),
        ),
      );
      await Haptic.error();
      return;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      await _dao.insert({
        'id': const Uuid().v4(),
        'project_id': p.id,
        'library_component_id': selected?.id,
        'image_path': persistentPath,
        'note': note.isEmpty ? null : note,
        'created_at': now,
        'heat_no': heat.isEmpty ? null : heat,
      });
    } catch (error) {
      debugPrint('Heat photo insert: ${error.runtimeType}');
      if (persistentPath != path) await deleteUnusedHeatPhoto(persistentPath);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się przypisać zdjęcia do projektu.',
              en: 'The photo could not be added to the project.'))));
      return;
    }

    await Haptic.saved();
    await _load();
  }

  void _showFull(BuildContext from, File file, {String? heatNo}) {
    final session = widget.session;
    Navigator.push(
        from,
        MaterialPageRoute<void>(
          builder: (_) => LocalRecordScope(
            originSession: session,
            restartOnAccountChange: false,
            builder: (_, __) => _HeatPhotoPreview(heatNo: heatNo, file: file),
          ),
        ));
  }

  Future<void> _delete(HeatPhoto item) async {
    final session = widget.session;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => LocalRecordScope(
        originSession: session, restartOnAccountChange: false,
        builder: (ctx, _) => AlertDialog(
        title: Text(context.tr(pl: 'Usunąć zdjęcie?', en: 'Delete photo?')),
        content: Text(context.tr(
          pl: 'Zdjęcie zostanie usunięte z dokumentacji tego projektu.',
          en: 'This cannot be undone — the traceability evidence will be removed.',
        )),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.tr(pl: 'Usuń', en: 'Delete'))),
        ],
      ),
      ),
    );
    if (confirmed != true || !mounted || !session.isCurrent) return;

    try {
      await _dao.deleteById(item.id);
    } catch (error) {
      debugPrint('Heat photo removal: ${error.runtimeType}');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się usunąć zdjęcia z projektu.',
              en: 'The photo could not be removed from the project.'))));
      return;
    }
    await deleteUnusedHeatPhoto(item.imagePath);

    await Haptic.saved();
    if (!mounted) return;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final p = _project;
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(pl: 'Zdjęcia wytopów', en: 'Heat photos')),
        actions: [HelpButton(help: kHelpHeatPhotos)],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: p == null || _loading || _picking ? null : _add,
        icon: const Icon(Icons.add_a_photo),
        label: Text(context.tr(pl: 'Dodaj zdjęcie', en: 'Add photo')),
      ),
      body: WorkspaceBody(
          maxWidth: 840,
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadFailed
                  ? Center(
                      child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(
                            context.tr(
                                pl: 'Nie udało się wczytać zdjęć projektu.',
                                en: 'Project photos could not be loaded.'),
                            textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () {
                            setState(() => _loading = true);
                            _load().then((_) => _recoverLostPhoto());
                          },
                          icon: const Icon(Icons.refresh),
                          label: Text(context.tr(pl: 'Ponów', en: 'Retry')),
                        ),
                      ]),
                    ))
                  : p == null
                      ? Center(
                          child: Text(context.tr(
                              pl: 'Nie znaleziono projektu',
                              en: 'Project not found')))
                      : _items.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.add_a_photo_outlined,
                                        size: 56, color: Color(0xFF41594F)),
                                    const SizedBox(height: 16),
                                    Text(
                                      context.tr(
                                          pl: 'Brak zdjęć w tym projekcie',
                                          en: 'No photos in this project'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium,
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 16),
                                    Text(
                                      context.tr(
                                          pl: 'Dodaj zdjęcie oznaczenia na rurze lub certyfikatu materiałowego i przypisz numer wytopu.',
                                          en: 'Add a photo of the pipe marking or material certificate and assign its heat number.'),
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium,
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: EdgeInsets.fromLTRB(
                                  12,
                                  12,
                                  12,
                                  88 +
                                      MediaQuery.viewPaddingOf(context).bottom),
                              itemCount: _items.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(height: 16),
                              itemBuilder: (ctx, i) {
                                final it = _items[i];
                                final file = File(it.imagePath);
                                final compId = it.libraryComponentId;
                                final comp = compId == null
                                    ? null
                                    : _library
                                        .where((c) => c.id == compId)
                                        .firstOrNull;
                                return Card(
                                  child: Padding(
                                    // Safe-area padding belongs to the list end only
                                    // (it used to add ~34 px under EVERY photo).
                                    padding: const EdgeInsets.all(12),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  if (it.heatNo != null)
                                                    Text(
                                                        context.tr(
                                                            pl:
                                                                'Wytop ${it.heatNo}',
                                                            en:
                                                                'Heat: ${it.heatNo}'),
                                                        style: const TextStyle(
                                                            fontSize: 16,
                                                            fontWeight:
                                                                FontWeight
                                                                    .w800)),
                                                  // The picked component used to be saved and never shown.
                                                  if (compId != null)
                                                    Text(
                                                      comp?.displayLabel() ??
                                                          context.tr(
                                                              pl: 'komponent usunięty z biblioteki',
                                                              en: 'component deleted from the library'),
                                                      style: const TextStyle(
                                                          fontSize: 13),
                                                    ),
                                                  if (it.note != null)
                                                    Text(it.note!,
                                                        style: const TextStyle(
                                                            fontWeight:
                                                                FontWeight
                                                                    .w600)),
                                                ],
                                              ),
                                            ),
                                            IconButton(
                                              tooltip: context.tr(
                                                  pl: 'Usuń', en: 'Delete'),
                                              icon: const Icon(
                                                  Icons.delete_outline),
                                              onPressed: () => _delete(it),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        SizedBox(
                                          height: 220,
                                          width: double.infinity,
                                          child: file.existsSync()
                                              // `cacheWidth` decodes the bitmap at
                                              // ~display resolution instead of the
                                              // raw camera 4000-px width, dropping
                                              // ~40× memory + decode cost per
                                              // scroll. `gaplessPlayback` keeps the
                                              // previous frame while the new one
                                              // decodes (no white flash).
                                              // Tap: full screen with pinch-zoom, to
                                              // read the number off the label.
                                              ? GestureDetector(
                                                  onTap: () =>
                                                      _showFull(context, file, heatNo: it.heatNo),
                                                  child: Image.file(
                                                    file,
                                                    fit: BoxFit.contain,
                                                    semanticLabel: context.tr(
                                                        pl: 'Zdjęcie oznaczenia lub certyfikatu. Dotknij, aby powiększyć.',
                                                        en: 'Marking or certificate photo. Tap to enlarge.'),
                                                    errorBuilder:
                                                        (_, __, ___) => Center(
                                                            child: Text(
                                                      context.tr(
                                                          pl: 'Nie udało się odczytać obrazu.',
                                                          en: 'The image could not be read.'),
                                                    )),
                                                    cacheWidth: 1080,
                                                    gaplessPlayback: true,
                                                  ),
                                                )
                                              : Center(
                                                  child: Text(context.tr(
                                                      pl: 'Plik nie istnieje',
                                                      en: 'File does not exist'))),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            )),
    );
  }
}

class _HeatPhotoPreview extends StatefulWidget {
  const _HeatPhotoPreview({required this.heatNo, required this.file});
  final String? heatNo;
  final File file;

  @override
  State<_HeatPhotoPreview> createState() => _HeatPhotoPreviewState();
}

class _HeatPhotoPreviewState extends State<_HeatPhotoPreview> {
  final _transform = TransformationController();

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final heat = widget.heatNo?.trim();
    final title = heat == null || heat.isEmpty
        ? context.tr(pl: 'Zdjęcie wytopu', en: 'Heat photo')
        : context.tr(pl: 'Wytop $heat', en: 'Heat $heat');
    return Scaffold(
      appBar: workshopAppBar(context, title: Text(title), actions: [
        IconButton(
          tooltip: context.tr(pl: 'Dopasuj zdjęcie', en: 'Fit photo'),
          icon: const Icon(Icons.fit_screen_outlined),
          onPressed: () => _transform.value = Matrix4.identity(),
        ),
      ]),
      backgroundColor: Colors.black,
      body: InteractiveViewer(
        transformationController: _transform,
        maxScale: 6,
        child: SizedBox.expand(
            child: Image.file(
          widget.file,
          fit: BoxFit.contain,
          semanticLabel: title,
          errorBuilder: (context, error, stack) => Center(
              child: Text(
            context.tr(
                pl: 'Nie udało się odczytać obrazu.',
                en: 'The image could not be read.'),
            style: const TextStyle(color: Colors.white),
          )),
        )),
      ),
    );
  }
}
