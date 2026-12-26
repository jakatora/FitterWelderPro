import '../../widgets/workshop_app_bar.dart';
import 'pid_printed_arrow.dart';
import 'pid_pipe_direction_view.dart';
import 'pid_photo_path_view.dart';
import 'pid_arrow_review.dart';
import 'pid_pipe_flow_mark.dart';
import 'pid_photo_ports.dart';
import 'pid_legend_index.dart';
import 'pid_valve_confirmation.dart';
import 'pid_pipe_verification.dart';
import 'pid_guide.dart';
import 'pid_practice.dart';
import 'pid_photo_reader.dart';
import 'pid_work_log.dart';
import 'dart:ui' as ui;
import 'pid_product_reference.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/gestures.dart' show DragStartBehavior, PointerScrollEvent;
import 'package:file_picker/file_picker.dart';
import '../../widgets/drawing_photo.dart';
import 'package:flutter/foundation.dart' show kIsWeb, compute, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import '../../i18n/app_language.dart';
import 'pid_reader.dart';
import 'pid_dexpi.dart';
import 'pid_dexpi_render.dart';
import 'pid_register_view.dart';
import 'pid_continuation_summary.dart';
import 'pid_continuation_view.dart';
import 'pid_engineering_data.dart';
import 'pid_matched_photos.dart';
import 'pid_part_preview.dart';
import 'pid_nozzle_map.dart';
import 'pid_pdf.dart';
import 'pid_routes.dart';
import 'pid_pump_flow.dart';
import 'pid_flow_view.dart';
import 'pid_connection_view.dart';
import 'pid_mesh.dart';
import 'pid_evrb_preview.dart';
import 'pid_info.dart';
import 'pid_catalog.dart';
import 'pid_project.dart';
import 'pid_ocr_progress.dart';
import 'pid_sheet_backup.dart';
import 'pid_backup_dialog.dart';
import 'pid_saved_drawings.dart';
import 'pid_schedule.dart';
import 'pid_schedule_panel.dart';
import 'pid_editor.dart';
import 'pid_valve_source_view.dart';
import 'pid_inventory.dart';
import 'pid_similar_view.dart';
import 'pid_focus_view.dart';
import 'pid_similar_symbols.dart';
import 'pid_location.dart';
import 'pid_source_regions.dart';
import 'pid_detail_photo.dart';
import 'pid_drawing_notes.dart';
import 'pid_photo_text.dart';
import 'pid_translation.dart';
import '../../database/local_record_owner.dart';
import '../../widgets/local_record_scope.dart';
import '../../services/write_selected_file.dart';
import 'pid_viewport.dart';

enum _EditMode { inspect, add, part, remove }

class PidModelPage extends StatelessWidget {
  const PidModelPage({super.key, this.imagePath});
  @visibleForTesting
  static Future<Map?> Function(Uint8List, PidDrawing)? debugReadLabels;
  final String? imagePath;

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _PidWorkspace(session: session, imagePath: imagePath),
      );
}

class _PidWorkspace extends StatefulWidget {
  const _PidWorkspace({required this.session, this.imagePath});
  final LocalRecordSession session;
  final String? imagePath;

  @override
  State<_PidWorkspace> createState() => _PidWorkspaceState();
}

class _PidWorkspaceState extends State<_PidWorkspace> {
  PidDrawing? drawing;
  PidProject? project;
  String? registerSourceId;
  LocalRecordOwner? projectOwner;
  PipeTrace? selected;
  List<PidScheduleRow> scheduleRows = [];
  Map<String, List<PidScheduleRow>> scheduleIndex = {};
  int scheduleRequest = 0;
  Future<void> loadSchedules(PidProject p) async {
    final request = ++scheduleRequest, owner = projectOwner;
    if (owner == null) return;
    try {
      final rows = await PidStore.schedules(p.id, owner);
      if (mounted && request == scheduleRequest && project?.id == p.id && owner.isCurrent) {
        setState(() {
          scheduleRows = rows;
          scheduleIndex = indexPidSchedule(rows);
        });
      }
    } catch (_) {
      if (mounted && request == scheduleRequest && project?.id == p.id) {
        setState(() => error = 'store');
      }
    }
  }

  PidIndustry get industry => project?.industry ?? PidIndustry.general;
  bool savingIndustry = false;
  bool loadingProject = false, editingDrawing = false;
  String? routeFilter;
  PidRoutes routes = PidRoutes([]);
  bool closeUp = false, showCaptions = true, fitVector = true;
  List<Map<String, Object?>> recent = [];
  Future<void> writes = Future.value();
  @override
  void initState() {
    super.initState();
    refreshRecent();
    if (widget.imagePath case final path?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) openFile(path);
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final path = await DrawingPhoto.resume(context, widget.session, DrawingTarget.pid,
            maxBytes: maxDrawingBytes,
            available: () => !busy && !loadingProject && _openCount == 0);
        if (mounted && widget.session.isCurrent && path != null && !busy && _openCount == 0) {
          await openFile(path);
        }
      });
    }
  }

  WidgetBuilder _inSession(WidgetBuilder builder) {
    final session = widget.session;
    return (_) => LocalRecordScope(
      originSession: session,
      restartOnAccountChange: false,
      builder: (context, _) => builder(context),
    );
  }

  Future<T?> _showProjectDialog<T>({
    required BuildContext context,
    required WidgetBuilder builder,
  }) => showDialog<T>(context: context, builder: _inSession(builder));

  Future<void> refreshRecent() async {
    final session = widget.session;
    try {
      final items = await PidStore.recent(await session.captureOwner());
      if (mounted && session.isCurrent) setState(() => recent = items);
    } catch (_) {
      if (mounted && session.isCurrent) setState(() => error = 'store');
    }
  }

  String? get _personalTitle => recent
      .where((row) => row['id'] == project?.id)
      .firstOrNull?['personalTitle'] as String?;

  Future<void> _editTitle() async {
    final active = project;
    final owner = projectOwner;
    if (busy || active == null || owner == null || !owner.isCurrent) return;
    final before = _personalTitle;
    final value = await _showProjectDialog<String>(
        context: context,
        builder: (_) => PidTitleDialog(file: active.name, current: before));
    if (value == null || !mounted || !owner.isCurrent || project?.id != active.id) return;
    try {
      final saved = await PidStore.setPersonalTitle(active.id, owner,
          expected: before, value: value);
      if (!mounted || !owner.isCurrent) return;
      await refreshRecent();
      if (!saved && mounted && owner.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr(
            'Rysunek zmienił się. Sprawdź zapisane rysunki.',
            'The drawing changed. Check saved drawings.'))));
      }
    } catch (_) {
      if (mounted && owner.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr(
            'Nie udało się zapisać nazwy. Spróbuj ponownie.',
            'Could not save the title. Try again.'))));
      }
    }
  }

  int _openCount = 0;
  bool _turning = false;

  Future<void> _turnLeft() async {
    final owner = projectOwner, sheet = project;
    if (_turning || busy || sheet == null || owner == null || !owner.isCurrent) return;
    final opened = _openCount;
    setState(() => _turning = true);
    try {
      final next = await PidStore.turnViewLeft(sheet.id, owner);
      if (!mounted || !owner.isCurrent || opened != _openCount) return;
      setState(() {
        turns = next;
        yaw = 0;
        pitch = PipeModelPainter.sheetPitch;
        zoom = 1;
        drawingTransform.value = Matrix4.identity();
      });
    } catch (_) {
      if (mounted && owner.isCurrent && opened == _openCount) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr(
            'Nie udało się zapisać obrotu. Spróbuj ponownie.',
            'Could not save rotation. Try again.'))));
      }
    } finally {
      if (mounted) setState(() => _turning = false);
    }
  }

  bool _readingLabels = false;
  String? _labelHint;

  Future<void> _readLabels() async {
    final p = project, owner = projectOwner, opened = _openCount;
    if (p == null || !p.canReadLabels || owner == null || !owner.isCurrent ||
        busy || _readingLabels || savingIndustry) {
      return;
    }
    bool active() => mounted && widget.session.isCurrent && owner.isCurrent &&
        opened == _openCount && project?.drawing == p.drawing;
    setState(() {
      _readingLabels = true;
      _labelHint = null;
    });
    try {
      final read = PidModelPage.debugReadLabels ?? readPidWords;
      final result = await read(p.drawing.displayImage, p.drawing);
      if (!active()) return;
      final labels = labelsOnSavedSheet(p.drawing, result);
      if (labels.isEmpty) {
        _labelHint = tr('Nie odczytano napisów. Powiększ zdjęcie lub spróbuj ponownie.',
            'No labels read. Zoom in to inspect the photo or try again.');
        return;
      }
      final saved = await PidStore.addPhotoLabels(p, labels, owner);
      if (!active()) return;
      if (!saved) {
        _labelHint = tr('Arkusz się zmienił. Otwórz go ponownie.', 'The sheet changed. Reopen it.');
        return;
      }
      final current = project!;
      project = PidProject(current.id, current.name, current.drawing, labels, 'ocr',
          current.industry, current.coverage, current.retainedAnchors, turns);
      _labelHint = tr('Napisy są już dostępne w wyszukiwarce. Porównaj wyniki ze zdjęciem.',
          'You can now search the labels. Check results against the photo.');
    } catch (_) {
      if (active()) {
        _labelHint = tr('Nie udało się dodać napisów. Spróbuj ponownie.',
            'Could not add labels. Try again.');
      }
    } finally {
      if (mounted && opened == _openCount) setState(() => _readingLabels = false);
    }
  }

  void display(PidProject p) {
    _readingLabels = false;
    _labelHint = null;
    _openCount++;
    loadingProject = true;
    setState(() {
      project = p;
      registerSourceId=null;
      scheduleRows = [];
      scheduleIndex = {};
      drawing = p.drawing;
      name = p.name;
      history.clear();
      drawingTransform.value = Matrix4.identity();
      traces = p.drawing.traces;
      selected = null;
      for (final t in traces) {
        if (t.info.kind == PidKind.pipe && t.info.tag.isNotEmpty) {
          selected = t;
          break;
        }
      }
      routeFilter = null;
      closeUp = false;
      selected ??= traces.isEmpty ? null : traces.first;
      final fullSheet =
          p.id.endsWith('-sheet-v1') || p.id.contains('-dexpi-') || p.origin == 'dexpi';
      fitVector = true;
      if (fullSheet || mesh.vectorBounds != null) selected = null;
      model = p.origin == 'dexpi' && traces.isNotEmpty;
      overlay = true;
      showCaptions = true;
      editingDrawing = false;
      mode = _EditMode.inspect;
      turns = p.viewTurns;
      start = null;
      yaw = 0;
      pitch = PipeModelPainter.sheetPitch;
      zoom = 1;
    });
    loadingProject = false;
    loadSchedules(p);
    final owner=projectOwner;
    if (p.origin=='dexpi' && owner!=null) {
      PidStore.hasXmlFile(p.id,owner).then((available) {
        if (mounted && project==p && owner.isCurrent && available) setState(() => registerSourceId=p.id);
      }).catchError((Object _) {});
    }
    completeTranslations(p);
  }

  Future<void> completeTranslations(PidProject p) async {
    final owner = projectOwner, pl = context.language == AppLanguage.pl;
    if (owner == null) return;
    final translated =
        await translateCaptions(p.notes.where((n) => n.caption(pl) == null).map((n) => n.text), pl);
    if (translated.isEmpty || !owner.isCurrent) return;
    for (final n in p.notes) {
      if (translated.containsKey(n.text)) {
        n.translations[pl ? 'pl' : 'en'] = translated[n.text]!;
      }
    }
    try {
      await PidStore.saveNotes(p, owner);
    } catch (_) {}
    if (mounted && project == p) setState(() {});
  }

  void _locateRetained(PidProject p) {
    if (!widget.session.isCurrent || project != p) return;
    final sheet = Rect.fromLTWH(0, 0, p.drawing.width.toDouble(), p.drawing.height.toDouble());
    final keys = p.retainedAnchors.toSet();
    final marks = <({Rect area, String direction})>[];
    for (final section in traces) {
      final mark = section.info.flowMark;
      if (mark == null ||
          (mark.source != PidFlowSource.user && mark.source != PidFlowSource.unreadable) ||
          !keys.contains(PidStore.retainedKey(section))) {
        continue;
      }
      final box = mark.reviewBox(Offset(section.x1, section.y1), Offset(section.x2, section.y2));
      if (box.isFinite && !box.isEmpty && box.overlaps(sheet)) {
        final axis = mark.direction(Offset(section.x1, section.y1),
            Offset(section.x2, section.y2), context.language == AppLanguage.pl, turns: turns);
        final direction = mark.source == PidFlowSource.unreadable
            ? tr('Kierunek nieustalony', 'Direction unknown')
            : tr('Zapisany kierunek · $axis', 'Saved direction · $axis');
        marks.add((area: box.intersect(sheet), direction: direction));
      }
    }
    if (marks.isEmpty) {
      notify(tr('Nie znaleziono oznaczenia na tym arkuszu.',
          'Could not locate the mark on this sheet.'));
      return;
    }
    var i = 0;
    _showProjectDialog<void>(context: context, builder: (_) =>
        StatefulBuilder(builder: (_, update) => PidPartLocation(
          key: ValueKey(i),
          drawing: p.drawing,
          turns: turns,
          region: marks[i].area.inflate(5),
          title: tr('Zapisany arkusz', 'Saved sheet'),
          zoomOnOpen: true,
          minVisibleSpan: 72,
          area: true,
          footer: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(marks[i].direction, textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleSmall),
                if (marks.length > 1)
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    IconButton(
                      tooltip: tr('Poprzednia strzałka', 'Previous arrow'),
                      onPressed: i == 0 ? null : () => update(() => i--),
                      icon: const Icon(Icons.chevron_left)),
                    Flexible(child: Text('${i+1} / ${marks.length}')),
                    IconButton(
                      tooltip: tr('Następna strzałka', 'Next arrow'),
                      onPressed: i+1 == marks.length ? null : () => update(() => i++),
                      icon: const Icon(Icons.chevron_right)),
                  ]),
              ]),
            ),
          ),
        )));
  }

  Widget _retainedDirections(PidProject p) {
    final theme = Theme.of(context);
    final count = p.retainedArrows;
    final standalone = p.origin == 'dexpi';
    return Container(
      key: const Key('pid-xml-retained'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.colorScheme.tertiaryContainer,
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.warning_amber_rounded,
            color: theme.colorScheme.onTertiaryContainer),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.rich(TextSpan(children: [
          TextSpan(
            text: standalone
                ? tr('Poprzednia wersja arkusza', 'Previous sheet version')
                : tr('Zachowano oznaczenia na zdjęciu', 'Photo markings retained'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          TextSpan(text: p.id == '$reviewedSheetHash-sheet-v1'
              ? tr('\nNowy odczyt inaczej wyznacza rury. Sprawdź strzałki na zdjęciu ($count).',
                  '\nThe pipe layout changed in the new reading. Check the arrows on the photo ($count).')
              : tr('\nNiepewne dopasowanie strzałek w DEXPI · $count. Sprawdź przebieg rur w oryginale.',
                  '\nUncertain arrow matches in DEXPI · $count. Check the original pipe routing.')),
        ]), style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onTertiaryContainer)),
          const SizedBox(height: 4),
          TextButton.icon(
            key: const Key('pid-xml-show-retained'),
            style: TextButton.styleFrom(foregroundColor: theme.colorScheme.onTertiaryContainer),
            onPressed: busy ? null : () => _locateRetained(p),
            icon: const Icon(Icons.zoom_in),
            label: Text(tr('Pokaż na arkuszu', 'Show on sheet')),
          ),
        ])),
      ]),
    );
  }

  Future<void> reopen(String id) async {
    final session = widget.session;
    setState(() { busy = true; error = ''; });
    try {
      await writes;
      final owner = await session.captureOwner();
      if (id.startsWith('register-')) {
        await viewXmlFile(id,owner);
        return;
      }
      var p = await PidStore.get(id, owner);
      if (p?.origin=='dexpi' && id.startsWith('xml-') && await PidStore.xmlRevision(id,owner)<pidXmlRevision){
        final file=await PidStore.xmlFile(id,owner);
        if(file!=null) p=await openPidXml(file.$2,file.$1,owner);
      }
      owner.requireCurrent();
      projectOwner = owner;
      if (p != null && mounted) display(p);
    } catch (_) {
      if (mounted) setState(() => error = 'store');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> refreshScheduleModel() async {
    final p = project, owner = projectOwner;
    if (p == null || owner == null) return;
    await writes;
    final updated = await PidStore.get(p.id, owner);
    if (!mounted || project?.id != p.id || !owner.isCurrent || updated == null) return;
    final current = mesh.vectorBounds == null ? null : selected;
    loadingProject = true;
    setState(() {
      project = updated;
      drawing = updated.drawing;
      traces = updated.drawing.traces;
      history.clear();
      selected = current == null
          ? null
          : traces
              .where((t) =>
                  t.info.tag == current.info.tag &&
                  (current.info.tag.isNotEmpty ||
                      (t.x1 == current.x1 &&
                          t.y1 == current.y1 &&
                          t.x2 == current.x2 &&
                          t.y2 == current.y2)))
              .firstOrNull;
      if (traces.isEmpty) model = false;
    });
    loadingProject = false;
    await loadSchedules(updated);
  }

  String name = '', error = '';
  bool busy = false, model = false, overlay = true;
  PidReadStage? progress;
  int _passes = 0;
  void readStage(PidReadStage next) {
    if (!mounted || !widget.session.isCurrent) return;
    setState(() {
      progress = next;
      _passes = 0;
    });
  }

  void _readPass(int count) {
    if (!mounted || !widget.session.isCurrent ||
        !busy || progress != PidReadStage.labels) {
      return;
    }
    setState(() => _passes = count);
  }

  _EditMode mode = _EditMode.inspect;
  final drawingTransform = TransformationController();
  final history = <({int index, PipeTrace trace, bool added})>[];
  int turns = 0;
  double yaw = 0, pitch = PipeModelPainter.sheetPitch, zoom = 1;
  Offset? start;
  @override
  void dispose() {
    drawingTransform.dispose();
    super.dispose();
  }

  List<PipeTrace> _traces = [];
  late PipeMesh mesh;
  List<PipeTrace> get traces => _traces;
  set traces(List<PipeTrace> value) {
    _traces = value;
    routes = PidRoutes(value);
    if (routeFilter != null && routes.partsOf(routeFilter!).isEmpty) routeFilter = null;
    mesh = PipeMesh(value, industry: industry);
    if (selected != null && !value.contains(selected)) {
      selected = null;
    }
    if (!loadingProject && project != null) {
      final id = project!.id;
      final owner = projectOwner!;
      writes = PidStore.edit(id, value, owner).catchError((Object e) {
        if (mounted) setState(() => error = 'store');
      });
    }
  }

  Future<void> writeExport(Uint8List bytes, String ext, String title, {required bool Function() canDeliver}) async {
    if (!canDeliver()) return;
    final desktop = !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
    final stem = name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    final path = await FilePicker.platform.saveFile(
      dialogTitle: title, fileName: '${stem}_3D.$ext', type: FileType.custom,
      allowedExtensions: [ext], bytes: desktop ? null : bytes,
    );
    if (desktop && path != null) await writeSelectedFile(path, bytes, canDeliver: canDeliver);
  }

  Future<void> saveModel() async {
    final id = project?.id;
    bool current() => mounted && widget.session.isCurrent && project?.id == id;
    try {
      await writeExport(Uint8List.fromList(utf8.encode(mesh.toObj())), 'obj', tr('Zapisz model OBJ', 'Save OBJ model'), canDeliver: current);
    } catch (_) {
      if (current()) notify(tr('Nie udało się zapisać pliku OBJ.', 'Could not save the OBJ file.'));
    }
  }

  Future<void> saveModelPicture(GlobalKey frame) async {
    final id = project?.id;
    bool current() => mounted && widget.session.isCurrent && project?.id == id;
    ui.Image? image;
    try {
      final boundary=frame.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary==null || boundary.size.isEmpty)return;
      // The engine rounds both raster bounds up. Stay just below the integer
      // boundary so floating point layout keeps the 4:3 export at 1600 × 1200.
      image=await boundary.toImage(pixelRatio:(1600-1e-5)/boundary.size.width);
      final data=await image.toByteData(format:ui.ImageByteFormat.png);
      if(data==null)throw const FormatException('png');
      if (!current()) return;
      await writeExport(data.buffer.asUint8List(data.offsetInBytes,data.lengthInBytes),
          'png',tr('Zapisz widok PNG', 'Save view as PNG'), canDeliver: current);
    } catch (_) {
      if(current()) notify(tr('Nie udało się zapisać widoku PNG.', 'Could not save the PNG view.'));
    } finally {
      image?.dispose();
    }
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  void notify(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  bool _backupPending = false;
  Future<void> _sheetBackup({required bool restore}) async {
    final active = project, drawingParts = traces;
    if (_backupPending || busy || (!restore && active == null)) return;
    final session = widget.session;
    setState(() => _backupPending = true);
    bool current() => mounted && session.isCurrent && identical(active, project) &&
        identical(drawingParts, traces);
    try {
      await writes;
      final owner = await session.captureOwner();
      if (!current()) return;
      final sheet = restore
          ? await pickPidSheet(owner, tr('Wybierz kopię P&ID', 'Choose P&ID backup'))
          : await PidSheetBackup.capture(active!.id, owner);
      if (!mounted || sheet == null || !current() || !owner.isCurrent) return;
      if (!restore && !sheet.matches(drawingParts)) {
        notify(tr('Zapisane elementy różnią się od widoku. Sprawdź zapis przed wykonaniem kopii.',
            'Saved items differ from the current view. Check saved changes before backing up.'));
        return;
      }
      final approved = await _showProjectDialog<bool>(
          context: context, builder: (_) => PidBackupDialog(sheet: sheet, restore: restore));
      if (approved != true || !current() || !owner.isCurrent) return;
      if (restore) {
        await sheet.restore();
        if (!current()) return;
        await refreshRecent();
        if (!current()) return;
        await reopen(sheet.id);
        if (mounted && owner.isCurrent && project?.id == sheet.id) {
          notify(tr('Przywrócono arkusz.', 'Sheet restored.'));
        }
      } else if (await savePidSheet(sheet, tr('Zapisz kopię P&ID', 'Save P&ID backup'), current) && current()) {
        notify(tr('Zapisano kopię arkusza.', 'Sheet backup saved.'));
      }
    } catch (e) {
      if (!current()) return;
      notify(switch (e) {
        PidSheetExists() => tr('Arkusz już istnieje. Zachowano lokalną wersję.',
            'Sheet already exists. The local version was kept.'),
        PidSheetOwnerMismatch() => tr('Kopia należy do innego profilu. Zmień profil i spróbuj ponownie.',
            'This copy belongs to a different profile. Switch profiles and retry.'),
        PidSheetTooLarge() => tr('Za duża kopia P&ID. Limit to 64 MB i 512 plików.',
            'P&ID backup too large. Limit of 64 MB and 512 files.'),
        _ => restore ? tr('Nie udało się przywrócić arkusza. Wybierz oryginalny ZIP z czytnika P&ID.',
            'Could not restore the sheet. Choose the original ZIP from the P&ID reader.')
          : tr('Nie zapisano kopii. Sprawdź wolne miejsce i spróbuj ponownie.',
            'Backup failed. Check free space and retry.'),
      });
    } finally {
      if (mounted) setState(() => _backupPending = false);
    }
  }

  Future<void> attachPipeData() async {
    final current = project, owner = projectOwner, before = traces;
    if (busy || current == null || owner == null) return;
    setState(() => busy = true);
    try {
      final file = (await FilePicker.platform.pickFiles(
        dialogTitle: tr('Wybierz plik DEXPI tego rysunku', 'Select this drawing’s DEXPI file'),
        type: FileType.custom,
        allowedExtensions: ['xml'],
        withReadStream: true,
      ))
          ?.files
          .single;
      if (file == null) return;
      final bytes = await readPickedPid(file);
      final comparison = await compute(compareDexpiSheet,
          (bytes, file.name, current.drawing.width, current.drawing.height, current.notes));
      final data = comparison.attributes, layout = comparison.layout;
      final pipes = matchDexpiPipes(before, data.pipes, file.name, notes: current.notes);
      final equipment = matchDexpiEquipment(before, data.equipment);
      final changes = {...pipes, ...equipment};
      if (!mounted || project != current || !owner.isCurrent) return;
      setState(() => busy = false);
      final recovered = changes.keys.where((i) => before[i].info.routeConflict).length;
      final apply = await _showProjectDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(tr('Porównanie z projektem', 'Compare with engineering data')),
                content: SizedBox(
                    width: 420,
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(file.name, style: Theme.of(ctx).textTheme.titleSmall),
                          const SizedBox(height: 12),
                          if (layout != null)
                            Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Text(tr(
                                    'Pozycje potwierdzone przez ${layout.anchors} opisów arkusza. Możesz otworzyć osobny model z trasami i armaturą z XML.',
                                    'Positions verified against ${layout.anchors} sheet labels. You can open a separate model containing the XML routes and fittings.'))),
                          if (layout != null && layout.unplaced > 0)
                            Text(tr('Bez ustalonej pozycji · ${layout.unplaced}',
                                'Unplaced entries · ${layout.unplaced}')),
                          Text(changes.isEmpty
                              ? tr(
                                  'Brak nowych zgodnych odczytów. Sprawdź, czy plik pochodzi z tego arkusza i czy widać oznaczenia urządzeń lub pełne opisy rur.',
                                  'No new matching labels. Check that the file belongs to this sheet and that its equipment tags or full line labels are legible.')
                              : tr(
                                  'Zgodne odcinki rur · ${pipes.length}. Zgodne urządzenia · ${equipment.length}.',
                                  'Matching pipe sections · ${pipes.length}. Matching equipment · ${equipment.length}.')),
                          if (recovered > 0)
                            Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(tr(
                                    'W $recovered miejscach dwa odczyty zdjęcia różniły się. Plik zawiera jeden z nich.',
                                    'At $recovered locations, two image readings differed. The file contains one of them.'))),
                          for (final info in equipment.values)
                            Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                    '${info.label(context.language == AppLanguage.pl)} · ${tr("króćce", "nozzles")} ${info.equipmentReference!.ports.length}')),
                          for (final info in pipes.values)
                            Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: Text('${info.pipeReference!.label} · DN ${info.dn}')),
                        ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx), child: Text(tr('Zamknij', 'Close'))),
                  if (layout != null && layout.parts.isNotEmpty)
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, 'model'),
                        child: Text(tr('Otwórz model z XML', 'Open model from XML'))),
                  if (changes.isNotEmpty)
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, 'data'),
                        child: Text(tr('Zapisz dane', 'Save data'))),
                ],
              ));
      if (apply == null || !mounted || current != project || !owner.isCurrent) return;
      if (apply == 'model' && layout != null) {
        setState(() => busy = true);
        final id = '${current.id.split('-dexpi-').first}-dexpi-${sha256.convert(bytes)}';
        final modelName = current.id.contains('-dexpi-') ? current.name : '${current.name} · DEXPI';
        final d = current.drawing;
        final variant = PidProject(
            id,
            modelName,
            PidDrawing(d.width, d.height, d.preview, layout.parts, d.detail),
            current.notes,
            current.origin,
            current.industry,
            (unplaced: layout.unplaced, artworkSkipped: 0));
        await writes;
        if (!identical(before, traces) || !owner.isCurrent || !mounted || current != project) {
          return;
        }
        await PidStore.put(variant, owner, ifAbsent: true, xmlRevision: pidXmlRevision);
        await PidStore.refreshXml(variant, pidXmlRevision, owner, registeredPhoto: true);
        final saved = await PidStore.get(id, owner);
        if (saved != null && owner.isCurrent && mounted && current == project) {
          display(saved);
          await refreshRecent();
        }
        return;
      }
      setState(() => busy = true);
      final after = [
        for (final (i, part) in before.indexed)
          if (changes[i] case final info?) part.withInfo(info) else part
      ];
      await writes;
      if (!identical(before, traces) ||
          !await PidStore.applyReference(current.id, before, after, owner,
              drawing: current.drawing)) {
        notify(tr('Rysunek zmienił się podczas porównania. Otwórz go ponownie.',
            'The drawing changed during comparison. Reopen it.'));
        return;
      }
      if (!mounted || current != project || !owner.isCurrent) return;
      final selection = before.indexOf(selected ?? before[changes.keys.first]);
      loadingProject = true;
      setState(() {
        traces = after;
        selected = after[selection < 0 ? changes.keys.first : selection];
        history.clear();
      });
      loadingProject = false;
      notify(tr('Zapisano dane z projektu DEXPI.', 'Saved data from the DEXPI project.'));
    } catch (e) {
      if (mounted) {
        notify(e is FormatException && e.message == 'size'
            ? tr('Wybierz plik XML do 16\u00a0MB.', 'Choose an XML file up to 16\u00a0MB.')
            : tr('Nie udało się porównać pliku. Wybierz rysunek DEXPI w formacie Proteus XML.',
                'Could not compare the file. Choose a DEXPI drawing in Proteus XML format.'));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _pickPhoto(DrawingSource source) async {
    if (busy || !widget.session.isCurrent) return;
    final opened = _openCount;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final path = await DrawingPhoto.pick(widget.session, DrawingTarget.pid, source);
      if (path != null && mounted && widget.session.isCurrent && opened == _openCount) {
        await openFile(path);
      }
    } catch (_) {
      if (mounted && widget.session.isCurrent && opened == _openCount) {
        setState(() => error = source == DrawingSource.camera ? 'camera' : 'gallery');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> openFile(String path) async {
    final source = File(path);
    try {
      final length = await source.length();
      if (!mounted) return;
      await open(PlatformFile(
          name: source.uri.pathSegments.last, size: length, readStream: source.openRead()));
    } on FileSystemException {
      if (mounted) setState(() => error = 'read');
    }
  }

  Future<void> viewXmlFile(String id, LocalRecordOwner owner) async {
    final file=await PidStore.xmlFile(id,owner);
    if (file==null) return;
    final register=await compute(readDexpiRegister,(file.$2,file.$1));
    if (!mounted || !owner.isCurrent) return;
    await showRegister(file.$1,register,located:project?.id==id,id:id,owner:owner);
  }

  Future<void> followContinuation(PidDrawingReference source,String id,LocalRecordOwner owner) async {
    if(!owner.isCurrent || !mounted) return;
    await Navigator.push<void>(context,MaterialPageRoute(builder:_inSession((_)=>
        PidContinuationView(source:source,sourceKey:id,owner:owner))));
  }

  Future<void> showRegister(String name,DexpiRegister register,{required bool located,required String id,required LocalRecordOwner owner}) async {
    if (busy) setState(() {busy=false;progress=null;});
    final placed=<String,List<PipeTrace>>{};
    if (located) {
      for (final t in traces) {
        final ref=t.info.drawingReference;
        if (ref!=null) (placed[ref.id]??=[]).add(t);
      }
    }
    final chosen=await Navigator.of(context).push<String>(MaterialPageRoute(builder:_inSession((ctx)=>
        PidRegisterView(name:name,register:register,pl:ctx.language==AppLanguage.pl,
            hasDrawing:located,placed:placed.keys.toSet(),onFindContinuation:(ref)=>followContinuation(ref,id,owner)))));
    if (!mounted || chosen==null) return;
    final lines=placed[chosen];
    if (lines!=null && lines.isNotEmpty) await inspectPart(lines.first);
  }

  Future<void> open([PlatformFile? input]) async {
    if (busy && input == null) return;
    final session = widget.session;
    setState(() {
      busy = true;
      progress = null;
      error = '';
    });
    PlatformFile? file = input;
    try {
      file ??= (await FilePicker.platform.pickFiles(
                  type: FileType.custom,
                  allowedExtensions: ['jpg', 'jpeg', 'png', 'xml', if (canReadPidPdf) 'pdf'],
                  withData: false,
                  withReadStream: true))
              ?.files
              .single;
      if (file == null || !mounted || !session.isCurrent) return;
      await writes;
      final owner = await session.captureOwner();
      final PidProject next;
      if (file.name.toLowerCase().endsWith('.xml')) {
        readStage(PidReadStage.geometry);
        final bytes=await readPickedPid(file);
        try {
          next = await openPidXml(bytes, file.name, owner);
          await PidStore.keepXmlFile(next.id,file.name,bytes,owner);
        } on FormatException catch (e) {
          if (e.message == 'size') rethrow;
          if (e.message!='dexpiGeometry') throw const FormatException('dexpiGeometry');
          final DexpiRegister register;
          try { register=await compute(readDexpiRegister,(bytes,file.name)); }
          on FormatException { throw const FormatException('dexpiGeometry'); }
          final id='register-${sha256.convert(bytes)}';
          await PidStore.keepXmlFile(id,file.name,bytes,owner);
          if (!mounted || !owner.isCurrent) return;
          await refreshRecent();
          if (!mounted || !owner.isCurrent) return;
          await showRegister(file.name,register,located:false,id:id,owner:owner);
          return;
        }
      } else if (file.name.toLowerCase().endsWith('.pdf') && canReadPidPdf) {
        final stream = file.readStream ??
            (file.bytes != null
                ? Stream.value(file.bytes!)
                : file.path != null
                    ? File(file.path!).openRead()
                    : null);
        if (stream == null) throw const FormatException('pdf');
        final document = await PidPdfFile.open(stream);
        try {
          final first = await document.render(0, 720);
          if (!mounted) return;
          final page = first.count == 1
              ? 0
              : await _showProjectDialog<int>(
                  context: context,
                  builder: (_) => PidPdfChooser(document: document, first: first));
          if (page == null || !mounted) return;
          owner.requireCurrent();
          final key = '${document.digest}-pdf-${page + 1}';
          final saved = await PidStore.get(key, owner);
          final readVector = !await PidStore.hasPdfGeometry(key, owner);
          if (saved != null && !{'ocr', 'image'}.contains(saved.origin) && !readVector) {
            next = saved;
          } else {
            final rendered = await document.render(page, 3200);
            final labels = await document.labels(page, rendered.image);
            owner.requireCurrent();
            final scanned = saved != null && !{'ocr', 'image'}.contains(saved.origin)
                ? saved
                : await scanPid(rendered.image,
                    '${file.name} · ${tr("strona", "page")} ${page + 1}/${first.count}',
                    pdfPageKey: key, pdfLabels: labels, onStage: readStage, onPass: _readPass);
            if (readVector && labels.isNotEmpty) {
              final anchors = await document.vectors(page, labels);
              if (anchors != null) {
                await PidStore.attachPdfGeometry(scanned, rendered.image, anchors, owner);
              }
            }
            next = await PidStore.get(key, owner) ?? scanned;
          }
        } finally {
          await document.close();
        }
      } else {
        final bytes = await readPickedPid(file);
        // scanPid captures the active owner. A switch while streaming the
        // photograph must not import it into the new owner's history.
        if (!mounted) return;
        owner.requireCurrent();
        next = await scanPid(bytes, file.name, onStage: readStage, onPass: _readPass);
      }
      if (!mounted) return;
      owner.requireCurrent();
      projectOwner = owner;
      display(next);
      await refreshRecent();
    } catch (e) {
      if (mounted && session.isCurrent) {
        final reason = e is FormatException ? e.message : null;
        setState(() => error = switch (reason) {
          'size' => file?.name.toLowerCase().endsWith('.xml') == true ? 'xmlSize' : 'size',
          'dexpiGeometry' => 'dexpiGeometry',
          'format' => 'image',
          'pdf' => 'pdf',
          _ => file == null ? 'picker' : 'read',
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
  }

  int nearestTrace(Offset point, double tolerance, {bool evidenceFirst = true}) {
    if (evidenceFirst) {
      var bestArea = double.infinity;
      var hit = -1;
      for (var i = 0; i < traces.length; i++) {
        final box = traces[i].info.evidence;
        if (box == null || !box.contains(point)) continue;
        final area = box.width * box.height;
        if (area < bestArea) {
          bestArea = area;
          hit = i;
        }
      }
      if (hit >= 0) return hit;
    }
    var nearest = -1;
    var best = tolerance;
    for (var i = 0; i < traces.length; i++) {
      final line = traces[i];
      final a = Offset(line.x1, line.y1);
      final delta = Offset(line.x2, line.y2) - a;

      final rel = point - a;
      final fraction = delta.distanceSquared == 0
          ? 0.0
          : ((rel.dx * delta.dx + rel.dy * delta.dy) / delta.distanceSquared).clamp(0.0, 1.0);
      final area = Rect.fromPoints(a, a + delta);
      final distance = line.info.kind == PidKind.equipment
          ? (area.contains(point) ? tolerance - .01 : double.infinity)
          : (point - (a + delta * fraction)).distance;
      if (distance < best ||
          (nearest >= 0 &&
              (distance - best).abs() < 1 &&
              line.info.kind != PidKind.pipe &&
              traces[nearest].info.kind == PidKind.pipe)) {
        nearest = i;
        best = distance;
      }
    }
    return nearest;
  }

  void mark(Offset touch, Size size) {
    final d = drawing!;
    final rect = drawingRect(size, d);
    if (!rect.contains(touch)) return;
    final point = (touch - rect.topLeft) / (rect.width / d.width);
    if (mode == _EditMode.part) {
      addPart(point);
      return;
    }
    if (mode != _EditMode.add) {
      // Map the touch tolerance from screen pixels into drawing coordinates.
      final tolerance = 14 * d.width / (rect.width * drawingTransform.value.getMaxScaleOnAxis());
      final nearest = nearestTrace(point, tolerance, evidenceFirst: mode == _EditMode.inspect);
      if (mode == _EditMode.inspect) {
        if (nearest >= 0) {
          inspectPart(traces[nearest]);
        } else {
          final found = traces.where((t) => t.info.evidence?.contains(point) ?? false).firstOrNull;
          if (found != null) {
            inspectPart(found);
          } else if ((Offset.zero & Size(d.width.toDouble(), d.height.toDouble()))
              .contains(point)) {
            inspectUnmodeled(point);
          }
        }
        return;
      }
      if (nearest < 0) return;
      setState(() {
        history.add((index: nearest, trace: traces[nearest], added: false));
        traces = [...traces]..removeAt(nearest);
      });
      return;
    }
    if (start == null) {
      setState(() => start = point);
      return;
    }
    if ((point - start!).distance < 3) return;
    final added = PipeTrace(start!.dx, start!.dy, point.dx, point.dy, TraceInk.manual,
        const PidInfo(source: PidSource.edited));
    setState(() {
      history.add((index: traces.length, trace: added, added: true));
      traces = [...traces, added];
      start = null;
    });
  }

  Future<void> inspectUnmodeled(Offset at) async {
    final area = Rect.fromCenter(center: at, width: 86, height: 65);
    final add = await _showProjectDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(tr('Fragment schematu', 'Drawing detail')),
                scrollable: true,
                content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      sourceCrop(area, height: 180),
                      Text(tr('W tym miejscu nie wskazano części 3D.',
                          'No 3D part was selected at this location.')),
                      TextButton.icon(
                          key: const ValueKey('read-unmapped-detail'),
                          onPressed: () => readSheetDetail(ctx, area),
                          icon: const Icon(Icons.document_scanner_outlined),
                          label: Text(tr('Odczytaj oznaczenia', 'Read labels')))
                    ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx), child: Text(tr('Zamknij', 'Close'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(tr('Oznacz element', 'Mark a part')))
                ]));
    if (mounted && add == true) await addPart(at, initial: PidKind.drawingMark);
  }

  Future<void> addPart(Offset at, {PidKind initial = PidKind.valve}) async {
    final crop = Rect.fromCenter(center: at, width: 40, height: 40);
    final data = await _showProjectDialog<PidInfo>(
        context: context, builder: (_) => PidEditor(PidInfo(kind: initial, evidence: crop)));
    if (!mounted || data == null) return;
    final part = PipeTrace(at.dx - 10, at.dy - (data.kind == PidKind.equipment ? 10 : 0),
        at.dx + 10, at.dy + (data.kind == PidKind.equipment ? 10 : 0), TraceInk.manual, data);
    setState(() {
      history.add((index: traces.length, trace: part, added: true));
      traces = [...traces, part];
      selected = part;
      mode = _EditMode.inspect;
    });
  }

  void undo() {
    setState(() {
      if (start != null) {
        start = null;
        return;
      }
      final change = history.removeLast();
      final next = [...traces];
      if (change.added) {
        next.removeAt(change.index);
      } else {
        next.insert(change.index, change.trace);
      }
      traces = next;
    });
  }

  void chooseMode(_EditMode next) {
    setState(() {
      mode = mode == next ? _EditMode.inspect : next;
      if (mode != _EditMode.inspect) overlay = true;
      start = null;
    });
  }

  Widget modelViewport() {
    if (traces.isEmpty) {
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                  tr('Dorysuj odcinek na rysunku, aby zobaczyć go w 3D.',
                      'Trace a segment on the drawing to see it in 3D.'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white))));
    }
    final d = drawing!;
    final registered = yaw == 0 && pitch == PipeModelPainter.sheetPitch && routeFilter == null &&
        !closeUp && !(fitVector && mesh.vectorBounds != null);
    final painter = PipeModelPainter(
        routeFilter == null ? mesh : routeMesh(routeFilter!), yaw + turns * PipeModelPainter.sheetPitch, pitch, zoom,
        drawingFrame: registered ? Rect.fromLTWH(0, 0, d.width.toDouble(), d.height.toDouble()) : null,
        selected: selected,
        closeUp: closeUp,
        fitVector: fitVector,
        polish: context.language == AppLanguage.pl);
    return Semantics(
        label: tr('Model 3D tras', '3D route model'),
        child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onTapUp: (e) {
              final part = painter.pick(e.localPosition);
              if (part != null) inspectPart(part);
            },
            onPanUpdate: (e) => setState(() {
                  yaw += e.delta.dx * .011;
                  pitch = (pitch + e.delta.dy * .009).clamp(.10, 1.55);
                }),
            child: CustomPaint(painter: painter, child: const SizedBox.expand())));
  }

  Widget drawingViewport(PidDrawing d) {
    final polish = context.language == AppLanguage.pl;
    final captions = <Rect, String>{
      for (final note in project!.notes)
        if (note.caption(polish) case final String caption when caption != note.text)
          note.box: caption,
    };
    return InteractiveViewer(
        transformationController: drawingTransform,
        maxScale: 8,
        child: RotatedBox(
            quarterTurns: turns,
            child: LayoutBuilder(builder: (context, box) {
              final size = box.biggest;
              return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (e) => mark(e.localPosition, size),
                  child: Stack(fit: StackFit.expand, children: [
                    Image.memory(d.displayImage, fit: BoxFit.contain, gaplessPlayback: true),
                    if (overlay) CustomPaint(painter: TraceOverlay(d, traces, start, selected)),
                    if (showCaptions && captions.isNotEmpty)
                      IgnorePointer(child: CustomPaint(painter: DrawingCaptions(d, captions))),
                  ]));
            })));
  }

  String get editHint => switch (mode) {
        _EditMode.add => start == null
            ? tr('Wskaż początek odcinka.', 'Tap the start of a segment.')
            : tr('Wskaż koniec odcinka.', 'Tap the end of the segment.'),
        _EditMode.part => tr('Dotknij symbolu brakującej części na rysunku.',
            'Tap the missing part on the drawing.'),
        _EditMode.remove =>
          tr('Dotknij odcinka, który chcesz usunąć.', 'Tap the segment you want to remove.'),
        _EditMode.inspect =>
          tr('Powiększ dwoma palcami lub kółkiem myszy.', 'Pinch or use the mouse wheel to zoom.'),
      };

  Widget drawingActions() {
    return Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilterChip(
              label: Text(tr('Odcinki', 'Traces')),
              selected: overlay,
              onSelected: (v) => setState(() {
                    overlay = v;
                    if (!v) {
                      mode = _EditMode.inspect;
                      start = null;
                    }
                  })),
          if (project!.notes.any((n) {
            final caption = n.caption(context.language == AppLanguage.pl);
            return caption != null && caption != n.text;
          }))
            FilterChip(
                label: Text(tr('Tłumaczenia', 'Translations')),
                selected: showCaptions,
                onSelected: (v) => setState(() => showCaptions = v)),
          ActionChip(
              avatar: Icon(editingDrawing ? Icons.expand_less : Icons.tune, size: 18),
              label: Text(tr('Korekta', 'Corrections')),
              onPressed: () => setState(() {
                    editingDrawing = !editingDrawing;
                    if (!editingDrawing) {
                      mode = _EditMode.inspect;
                      start = null;
                    }
                  })),
          if (editingDrawing) ...[
            FilterChip(
                label: Text(tr('Dodaj część', 'Add part')),
                selected: mode == _EditMode.part,
                onSelected: (_) => chooseMode(_EditMode.part)),
            FilterChip(
                label: Text(tr('Dorysuj', 'Add')),
                selected: mode == _EditMode.add,
                onSelected: (_) => chooseMode(_EditMode.add)),
            FilterChip(
                label: Text(tr('Usuń', 'Remove')),
                selected: mode == _EditMode.remove,
                onSelected: traces.isEmpty && mode != _EditMode.remove
                    ? null
                    : (_) => chooseMode(_EditMode.remove)),
            IconButton(
                tooltip: tr('Cofnij', 'Undo'),
                onPressed: history.isNotEmpty || start != null ? undo : null,
                icon: const Icon(Icons.undo)),
          ],
          IconButton(
              tooltip: tr('Obróć rysunek', 'Rotate drawing'),
              onPressed: busy || _turning ? null : _turnLeft,
              icon: const Icon(Icons.rotate_90_degrees_ccw_outlined)),
          ValueListenableBuilder<Matrix4>(
              valueListenable: drawingTransform,
              builder: (context, value, child) => IconButton(
                  tooltip: tr('Dopasuj rysunek', 'Fit drawing'),
                  onPressed:
                      value.isIdentity() ? null : () => drawingTransform.value = Matrix4.identity(),
                  icon: const Icon(Icons.fit_screen))),
        ]);
  }

  PipeMesh routeMesh(String route) =>
      PipeMesh(routes.partsOf(route), referenceRadius: mesh.radius, boreScale:mesh.bores,industry: industry);

  Future<void> fullModel({String? initialRoute}) async {
    final exportFrame=GlobalKey();
    final pl = context.language == AppLanguage.pl;
    String? routeName = initialRoute ?? routeFilter;
    var visibleMesh = routeName == null ? mesh : routeMesh(routeName);
    var sourceMesh = mesh;
    PipeTrace? located;
    var rotation = yaw, tilt = pitch, magnification = 1.0;
    final d = drawing!;
    var comparing = false, loading = false, sheetOnly = false;
    double initialZoom = 1;
    var pan = Offset.zero;
    ui.Image? paper;
    try {
      final route = DialogRoute<void>(
          context: context,
          builder: (ctx) => StatefulBuilder(builder: (ctx, refresh) {
                if (!identical(sourceMesh, mesh)) {
                  sourceMesh = mesh;
                  if (routeName != null && routes.partsOf(routeName!).isEmpty) routeName = null;
                  visibleMesh = routeName == null ? mesh : routeMesh(routeName!);
                  if (located != null && !traces.contains(located)) located = selected;
                }
                void focus(String? name) => refresh(() {
                      routeName = name;
                      located = null;
                      visibleMesh = name == null ? mesh : routeMesh(name);
                      comparing = false;
                      sheetOnly = false;
                      rotation = yaw;
                      tilt = pitch;
                      pan = Offset.zero;
                      magnification = 1;
                    });
                Future<void> locate() async {
                  final part = await pickPart();
                  if (part == null || !ctx.mounted || !traces.contains(part)) return;
                  final shortSide = MediaQuery.sizeOf(ctx).shortestSide;
                  setState(() => selected = part);
                  refresh(() {
                    located = part;
                    pan = Offset.zero;
                    magnification = (2300 / shortSide).clamp(2.0, 6.0);
                  });
                }

                Future<void> inspect(PipeTrace part) async {
                  await inspectPart(part, onRoute: focus);
                  if (ctx.mounted) refresh(() {});
                }

                final registered = rotation == 0 && tilt == PipeModelPainter.sheetPitch &&
                    located == null && routeName == null && (comparing || !(fitVector && visibleMesh.vectorBounds != null));
                final painter = PipeModelPainter(visibleMesh, rotation + turns * PipeModelPainter.sheetPitch, tilt, magnification,
                    drawingFrame: registered ? Rect.fromLTWH(0, 0, d.width.toDouble(), d.height.toDouble()) : null,
                    selected: comparing ? null : located,
                    centerOnSelection: !comparing && located != null,
                    polish: pl,
                    pan: pan,
                    fitVector: fitVector &&
                        !comparing &&
                        (located == null || located!.info.vectorKey.isNotEmpty),
                    showLabels: !comparing,
                    sheetOnly: sheetOnly && comparing,
                    sheet: comparing ? paper : null,
                    sheetSize: Size(d.width.toDouble(), d.height.toDouble()));
                return Dialog.fullscreen(
                    child: Scaffold(
                        appBar: workshopAppBar(context,
                            leading: CloseButton(onPressed: () => Navigator.pop(ctx)),
                            title: Text(
                                comparing
                                    ? (pl ? 'Schemat P&ID' : 'P&ID drawing')
                                    : routeName != null
                                        ? routes.title(routeName!, pl)
                                        : MediaQuery.sizeOf(ctx).width < 500
                                            ? tr('Model 3D', '3D model')
                                            : tr('Model całego arkusza', 'Full drawing model'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            actions: [
                              IconButton(tooltip:tr('Zapisz widok PNG','Save view as PNG'),icon:const Icon(Icons.image_outlined),
                                  onPressed:()=>saveModelPicture(exportFrame)),
                              IconButton(
                                  tooltip: pl ? 'Porównaj z P&ID' : 'Compare with P&ID',
                                  isSelected: comparing,
                                  icon: const Icon(Icons.layers_outlined),
                                  selectedIcon: const Icon(Icons.layers),
                                  onPressed: loading
                                      ? null
                                      : () async {
                                          if (paper == null) {
                                            refresh(() => loading = true);
                                            try {
                                              final codec =
                                                  await ui.instantiateImageCodec(d.displayImage);
                                              late final ui.FrameInfo frame;
                                              try {
                                                frame = await codec.getNextFrame();
                                              } finally {
                                                codec.dispose();
                                              }
                                              if (!ctx.mounted) {
                                                frame.image.dispose();
                                                return;
                                              }
                                              paper = frame.image;
                                            } catch (_) {
                                              if (ctx.mounted) {
                                                refresh(() => loading = false);
                                                ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                                                    content: Text(tr(
                                                        'Nie udało się otworzyć podkładu.',
                                                        'Could not open drawing layer.'))));
                                              }
                                              return;
                                            }
                                          }
                                          if (ctx.mounted) {
                                            refresh(() {
                                              loading = false;
                                              comparing = !comparing;
                                              located = null;
                                              sheetOnly = false;
                                              pan = Offset.zero;
                                              rotation = comparing ? 0 : yaw;
                                              tilt = comparing ? PipeModelPainter.sheetPitch : pitch;
                                              magnification = 1;
                                            });
                                          }
                                        }),
                              IconButton(
                                  tooltip: pl ? 'Pomniejsz' : 'Zoom out',
                                  icon: const Icon(Icons.zoom_out),
                                  onPressed: () => refresh(
                                      () => magnification = (magnification / 1.3).clamp(.5, 12.0))),
                              IconButton(
                                  tooltip: pl ? 'Powiększ' : 'Zoom in',
                                  icon: const Icon(Icons.zoom_in),
                                  onPressed: () => refresh(
                                      () => magnification = (magnification * 1.3).clamp(.5, 12.0))),
                              IconButton(
                                  tooltip: pl ? 'Dopasuj' : 'Fit view',
                                  icon: const Icon(Icons.fit_screen),
                                  onPressed: () => refresh(() {
                                        rotation = comparing ? 0 : yaw;
                                        located = null;
                                        tilt = comparing ? PipeModelPainter.sheetPitch : pitch;
                                        pan = Offset.zero;
                                        magnification = 1;
                                      })),
                            ]),
                        bottomNavigationBar: comparing
                            ? SafeArea(
                                child: Padding(
                                    padding:
                                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                    child: Align(
                                        heightFactor: 1,
                                        child: SegmentedButton<bool>(
                                            segments: [
                                              ButtonSegment(
                                                  value: false,
                                                  label:
                                                      Text(pl ? 'Z modelem 3D' : 'With 3D model')),
                                              ButtonSegment(
                                                  value: true,
                                                  label: Text(pl ? 'Sam schemat' : 'Drawing only'))
                                            ],
                                            selected: {
                                              sheetOnly
                                            },
                                            onSelectionChanged: (v) =>
                                                refresh(() => sheetOnly = v.single)))))
                            : routeName != null
                                ? SafeArea(
                                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                                    if (visibleMesh.parts.any((p) => p.info.kind != PidKind.pipe))
                                      SingleChildScrollView(
                                          scrollDirection: Axis.horizontal,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 4),
                                          child: Row(spacing: 8, children: [
                                            for (final p in visibleMesh.parts
                                                .where((p) => p.info.kind != PidKind.pipe))
                                              ActionChip(
                                                  label: Text(p.info.label(pl)),
                                                  onPressed: () => inspect(p))
                                          ])),
                                    TextButton.icon(
                                        onPressed: () => focus(null),
                                        icon: const Icon(Icons.layers_outlined),
                                        label: Text(tr('Pokaż cały arkusz', 'Show full drawing')))
                                  ]))
                                : SafeArea(
                                    child: Padding(
                                    padding:
                                        const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                                    child:
                                        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                                      if (located case final part?)
                                        Flexible(
                                            child: TextButton.icon(
                                          key: const ValueKey('pid-located-card'),
                                          onPressed: () => inspect(part),
                                          icon: const Icon(Icons.info_outline),
                                          label: Text(part.info.label(pl),
                                              maxLines: 2, overflow: TextOverflow.ellipsis),
                                        )),
                                      if (located == null)
                                        OutlinedButton.icon(
                                            onPressed: locate,
                                            icon: const Icon(Icons.search),
                                            label: Text(tr('Znajdź element', 'Find an item')))
                                      else
                                        IconButton(
                                            onPressed: locate,
                                            icon: const Icon(Icons.search),
                                            tooltip: tr('Znajdź element', 'Find an item')),
                                    ]),
                                  )),
                        body: ColoredBox(
                            color: const Color(0xff111b26),
                            child: Center(
                                child: AspectRatio(
                                    aspectRatio: 4 / 3,
                                    child: ClipRect(child: LayoutBuilder(builder: (context, box) {
                                      final center = box.biggest.center(Offset.zero);
                                      void scaleAt(double next, Offset focus, Offset translation) {
                                        final factor = next / magnification;
                                        pan = (focus - center) -
                                            (focus - translation - center - pan) * factor;
                                        magnification = next;
                                      }

                                      return Listener(
                                          onPointerSignal: (e) {
                                            if (e is PointerScrollEvent && e.scrollDelta.dy != 0) {
                                              refresh(() {
                                                scaleAt(
                                                    (magnification *
                                                            (e.scrollDelta.dy < 0
                                                                ? 1.18
                                                                : 1 / 1.18))
                                                        .clamp(.5, 12.0),
                                                    e.localPosition,
                                                    Offset.zero);
                                              });
                                            }
                                          },
                                          child: GestureDetector(
                                              onScaleStart: (_) => initialZoom = magnification,
                                              onScaleUpdate: (e) => refresh(() {
                                                    if (comparing || e.pointerCount > 1) {
                                                      scaleAt(
                                                          (initialZoom * e.scale).clamp(.5, 12.0),
                                                          e.localFocalPoint,
                                                          e.focalPointDelta);
                                                    } else {
                                                      rotation += e.focalPointDelta.dx * .008;
                                                      tilt = (tilt + e.focalPointDelta.dy * .007)
                                                          .clamp(.10, 1.55);
                                                    }
                                                  }),
                                              onTapUp: (e) async {
                                                final picked = painter.pick(e.localPosition);
                                                if (picked != null) {
                                                  await inspectPart(picked, onRoute: focus);
                                                } else if (painter.drawingAt(e.localPosition)
                                                    case final Offset at) {
                                                  final next = nearestTrace(at, 2);
                                                  if (next >= 0) {
                                                    await inspectPart(traces[next], onRoute: focus);
                                                  } else {
                                                    await inspectUnmodeled(at);
                                                  }
                                                }
                                                if (ctx.mounted) refresh(() {});
                                              },
                                              child: RepaintBoundary(key:exportFrame,child:ColoredBox(color:const Color(0xff111b26),
                                                child:CustomPaint(painter:painter,child:const SizedBox.expand())))));
                                    })))))));
              }));
      await Navigator.of(context, rootNavigator: true).push(route);
      await route.completed;
    } finally {
      paper?.dispose();
    }
  }

  Future<void> changeIndustry(PidIndustry? next) async {
    final current = project, owner = projectOwner;
    if (next == null || next == industry || current == null || owner == null || savingIndustry) {
      return;
    }
    setState(() => savingIndustry = true);
    try {
      await PidStore.saveIndustry(current.id, next, owner);
      if (!mounted || project?.drawing != current.drawing || !owner.isCurrent) return;
      setState(() {
        final latest = project!;
        project = PidProject(latest.id, latest.name, latest.drawing, latest.notes,
            latest.origin, next, latest.coverage, latest.retainedAnchors, turns);
        mesh = PipeMesh(traces, industry: next);
      });
    } catch (_) {
      if (mounted) setState(() => error = 'store');
    } finally {
      if (mounted) setState(() => savingIndustry = false);
    }
  }

  Widget modelActions() {
    return Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
      IconButton(
          tooltip: tr('Pełny ekran', 'Full screen'),
          onPressed: fullModel,
          icon: const Icon(Icons.fullscreen)),
      if (mesh.vectorBounds != null && routeFilter == null)
        FilterChip(
            label: Text(tr('Kadr instalacji', 'Fit pipework')),
            selected: fitVector,
            onSelected: (v) => setState(() {
                  fitVector = v;
                  zoom = 1;
                  closeUp = false;
                })),
      if (selected != null)
        FilterChip(
            label: Text(tr('Zbliż element', 'Detail view')),
            selected: closeUp,
            onSelected: (v) => setState(() => closeUp = v)),
      if (routeFilter != null || selected?.info.route.isNotEmpty == true)
        FilterChip(
            label: Text(tr('Tylko ta trasa', 'Only this route')),
            selected: routeFilter != null,
            onSelected: (v) => setState(() {
                  routeFilter = v ? selected?.info.route : null;
                  closeUp = false;
                })),
      TextButton.icon(
          onPressed: traces.isEmpty ? null : saveModel,
          icon: const Icon(Icons.save_alt),
          label: Text(tr('Zapisz OBJ', 'Save OBJ'))),
      IconButton(
          tooltip: tr('Powiększ', 'Zoom in'),
          onPressed: zoom < 2.5 ? () => setState(() => zoom += .25) : null,
          icon: const Icon(Icons.zoom_in)),
      IconButton(
          tooltip: tr('Pomniejsz', 'Zoom out'),
          onPressed: zoom > .5 ? () => setState(() => zoom -= .25) : null,
          icon: const Icon(Icons.zoom_out)),
      IconButton(
          tooltip: tr('Widok początkowy', 'Reset view'),
          onPressed: () => setState(() {
                yaw = 0;
                pitch = PipeModelPainter.sheetPitch;
                zoom = 1;
              }),
          icon: const Icon(Icons.restart_alt)),
    ]);
  }

  Widget panel(PidDrawing d, {required bool isModel, required bool titled}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (titled)
        Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(isModel ? tr('Model 3D', '3D model') : tr('Rysunek', 'Drawing'),
                style: Theme.of(context).textTheme.titleMedium)),
      ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ColoredBox(
              color: const Color(0xff111b26),
              child: AspectRatio(
                  aspectRatio: 4 / 3, child: isModel ? modelViewport() : drawingViewport(d)))),
      const SizedBox(height: 8),
      isModel ? modelActions() : drawingActions(),
      Semantics(
          liveRegion: !isModel,
          child: Text(
              isModel
                  ? tr('Kliknij część, aby zobaczyć, czym jest. Przeciągnij, aby obrócić.',
                      'Select a part to identify it. Drag to rotate.')
                  : editHint,
              style: Theme.of(context).textTheme.bodyMedium)),
    ]);
  }

  String connections(PidInfo info) {
    if (info.drawingReference != null && info.kind == PidKind.instrumentLine) {
      final ends = [info.from, info.to].where((v) => v.isNotEmpty).join(' → ');
      if (ends.isNotEmpty) return tr('Połączenie sygnałowe · $ends', 'Signal connection · $ends');
    }
    if (info.drawingReference != null && info.kind == PidKind.pipe) {
      final ends = [info.from, info.to].where((v) => v.isNotEmpty).join(' → ');
      if (ends.isNotEmpty) {
        return tr(
            'Zakończenia segmentu w projekcie · $ends', 'Segment endpoints in the project · $ends');
      }
    }
    if (info.drawingReference case final r?
        when r.routes.isNotEmpty && info.kind != PidKind.nozzle) {
      return tr(
          'Linie w projekcie · ${r.routes.join(", ")}', 'Project lines · ${r.routes.join(", ")}');
    }
    if (info.kind == PidKind.instrumentLine) {
      return tr('Punkt aparatury · ${info.from}', 'Instrument point · ${info.from}');
    }
    if (info.kind == PidKind.instrument && info.to.isNotEmpty) {
      return tr('Punkt pomiarowy na trasie ${info.to}.', 'Measurement point on line ${info.to}.');
    }
    String endpoint(String value) {
      final fields = value.split(' / ');
      if (fields.length == 2 && RegExp(r'^N[0-9]+$').hasMatch(fields.last)) {
        return tr('urządzenie ${fields.first}, króciec ${fields.last}',
            'equipment ${fields.first}, nozzle ${fields.last}');
      }
      return routes.title(value, context.language == AppLanguage.pl);
    }

    if (info.kind == PidKind.nozzle &&
        info.from.isEmpty &&
        info.to.isNotEmpty &&
        !info.to.contains(' / ')) {
      return tr('Króciec urządzenia ${info.to}.', 'Nozzle on equipment ${info.to}.');
    }
    if (info.equipmentReference case final ref? when ref.ports.isNotEmpty) {
      final linked = ref.ports.where((p) => p.lines.isNotEmpty).length;
      if (ref.fromPhoto) {
        return tr(
            'Na zdjęciu odczytano ${ref.ports.length} króćców. Dla $linked można prześledzić odcinek rury.',
            'The photo identifies ${ref.ports.length} nozzles. A pipe section can be traced for $linked.');
      }
      return tr('Króćce w projekcie: ${ref.ports.length}. Z przypisaną linią: $linked.',
          'Project nozzles: ${ref.ports.length}. With an assigned line: $linked.');
    }
    if ((info.kind == PidKind.equipment || industrialFamilies.containsKey(info.kind)) &&
        info.tag.isNotEmpty) {
      final ports = traces
          .where((p) =>
              p.info.kind == PidKind.nozzle &&
              (p.info.to == info.tag ||
                  p.info.from == info.tag ||
                  [p.info.from, p.info.to].contains('${info.tag} / ${p.info.tag}')))
          .map((p) => p.info.tag)
          .where((v) => v.isNotEmpty)
          .toSet();
      if (ports.isNotEmpty) {
        return tr(
            'Rozpoznane króćce: ${ports.join(', ')}.', 'Identified nozzles: ${ports.join(', ')}.');
      }
    }
    final ends = [info.from, info.to].where((v) => v.isNotEmpty).map(endpoint).toList();
    if (industrialFamilies.containsKey(info.kind) && ends.isNotEmpty) {
      return tr('Na tym obiegu widać również ${ends.join(' i ')}.',
          'Also visible on this circuit: ${ends.join(' and ')}.');
    }
    if (ends.isEmpty && info.route.isNotEmpty && routes.partsOf(info.route).isNotEmpty) {
      final line = routes.title(info.route, context.language == AppLanguage.pl);
      return tr('Na rysunku ten element należy do trasy $line.',
          'This part is on line $line in the drawing.');
    }
    return switch (ends) {
      [final a, final b] => tr('Łączy dwa punkty: $a i $b.', 'Connects two points: $a and $b.'),
      [final a] => tr('Widoczne połączenie: $a. Drugie zakończenie do ustalenia.',
          'Visible connection: $a. The other end is unknown.'),
      _ => tr('Połączenia do ustalenia.', 'Connections are unknown.'),
    };
  }

  bool photoValve(PipeTrace part) =>
      drawing!=null && project?.origin!='dexpi' && part.info.kind==PidKind.valve &&
      part.info.source!=PidSource.engineering && part.length>=4;

  Widget valveSource(PipeTrace part,{VoidCallback? onRead}) =>
      PidValveSourceView(part:part,onRead:onRead,preview:(box,turns,height)=>
        sourceCrop(box,height:height,width:380,turns:turns,margin:0,
            paddingTop:0,alignment:Alignment.center));

  Future<void> confirmValve(PipeTrace part, LegendValveChoice choice, Rect crop) async {
    if (part.info.kind != PidKind.valve || choice.type == ValveType.unknown) return;
    await confirmPhotoPart(part, (save) => PidValveConfirmation(
        info: part.info, choice: choice,
        symbol: sourceCrop(crop, height: 98, paddingTop: 0, alignment: Alignment.center),
        save: save));
  }

  Future<PidPipeFlowMark?> _choosePipeDirection(BuildContext ctx, PipeTrace part, {bool compareEnds = false}) async {
    final image = drawing, sheet = project, owner = projectOwner, before = traces;
    if (image == null || sheet == null || owner == null || !owner.isCurrent ||
        sheet.origin == 'dexpi' || part.info.kind != PidKind.pipe ||
        part.length <= 0 || !before.contains(part)) {
      return null;
    }
    (Uint8List, int, Rect?)? photo;
    try {
      photo = await PidStore.photo(sheet.id, part, owner);
    } catch (_) {
      // The original sheet remains available without the optional close-up.
    }
    if (!mounted || !ctx.mounted || !widget.session.isCurrent || !owner.isCurrent ||
        !identical(image, drawing) || !identical(before, traces) || sheet != project) {
      return null;
    }
    return _showProjectDialog<PidPipeFlowMark>(
        context: ctx,
        builder: (_) => PidPipeDirectionView(
            pipe: part, drawing: image, detail: photo, turns: turns, compareEnds: compareEnds,
            crop: (r, w, h) => sourceCrop(r, width: w, height: h,
                margin: 0, paddingTop: 0, alignment: Alignment.center),
            suggest: () => readLocalPipeArrow(image, part, before)));
  }

  Future<PipeTrace?> _savePipeDirection(PipeTrace part, PidPipeFlowMark value,
      List<PipeTrace> before, PidDrawing image) async {
    final index = before.indexOf(part);
    if (!mounted || index < 0 || !widget.session.isCurrent) return null;
    final updated = PidInfo.read({...part.info.toJson(), 'flowMark': value.json()});
    bool saved;
    try {
      saved = await _commitPhotoChange(part, updated, before, image: image);
    } catch (_) {
      saved = false;
    }
    if (!mounted || !widget.session.isCurrent) return null;
    if (!saved) {
      notify(tr('Nie zapisano kierunku. Otwórz ponownie aktualny arkusz.',
          'Direction not saved. Reopen the current sheet.'));
      return null;
    }
    return traces[index];
  }

  Future<void> _reviewDirection(PipeTrace part) async {
    final before = traces, image = drawing;
    if (busy || image == null) return;
    final value = await _choosePipeDirection(context, part);
    if (value != null) await _savePipeDirection(part, value, before, image);
  }

  Future<PipeTrace?> verifyPipe(PipeTrace part) async {
    final photo = drawing, sheet = project, owner = projectOwner;
    if (photo == null || sheet == null || owner == null ||
        !part.info.canVerifyPipe || part.length <= 0 || sheet.origin == 'dexpi') {
      return null;
    }
    (Uint8List, int)? legend;
    try {
      final stored = await PidStore.photo(sheet.id, null, owner);
      if (stored != null) legend = (stored.$1, stored.$2);
    } catch (_) {
      // The drawing can still be checked when a separate legend is unavailable.
    }
    if (!mounted || !owner.isCurrent || project?.id != sheet.id ||
        !identical(photo, drawing)) {
      return null;
    }
    return confirmPhotoPart(part, (save) => PidPipeVerification(
        part: part, drawing: photo, turns: turns, legend: legend, save: save),
        legend: legend);
  }

  Future<bool> _commitPhotoChange(PipeTrace part, PidInfo updated,
      List<PipeTrace> before, {required PidDrawing image, (Uint8List, int)? legend,
      bool checkLegend = false}) async {
    final sheet = project, owner = projectOwner;
    final index = before.indexOf(part);
    if (sheet == null || owner == null || index < 0) return false;
    bool current() => mounted && widget.session.isCurrent && owner.isCurrent &&
        project?.id == sheet.id && identical(traces, before) &&
        identical(image, drawing);
    final next = part.withInfo(updated);
    final after = [...before]..[index] = next;
    await writes;
    if (!current() ||
        !await PidStore.applyReference(sheet.id, before, after, owner,
            legend: legend, checkLegend: checkLegend, drawing: image) || !current()) {
      return false;
    }
    loadingProject = true;
    try {
      setState(() {
        traces = after;
        selected = next;
        history.clear();
      });
    } finally {
      loadingProject = false;
    }
    return true;
  }

  Future<PipeTrace?> confirmPhotoPart(PipeTrace part,
      Widget Function(Future<bool> Function(PidInfo) save) buildForm,
      {(Uint8List, int)? legend}) async {
    final sheet = project, owner = projectOwner, before = traces, image = drawing;
    final index = before.indexOf(part);
    if (sheet == null || image == null || owner == null || !owner.isCurrent || index < 0) return null;
    PipeTrace? committed;
    Future<bool> save(PidInfo updated) async {
      if (!mounted || !owner.isCurrent || project?.id != sheet.id) return false;
      final saved = await _commitPhotoChange(part, updated, before, image: image,
          legend: legend, checkLegend: part.info.kind == PidKind.pipe);
      if (saved) committed = traces[index];
      return saved;
    }
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: _inSession((_) => buildForm(save)),
    );
    return mounted && owner.isCurrent && identical(image, drawing) &&
            project?.id == sheet.id && index < traces.length &&
            identical(traces[index], committed)
        ? committed : null;
  }

  Future<void> editPart(PipeTrace part) async {
    final draft = part.info;
    final data = await _showProjectDialog<PidInfo>(context: context, builder: (_) => PidEditor(draft,sourcePreview:photoValve(part)?valveSource(part):null,
        readMarkings:photoValve(part)?()=>readValveMarkings(drawing!,part):null));
    if (!mounted || data == null) return;
    final i = traces.indexOf(part);
    if (i < 0) return;
    final next = part.withInfo(data);
    setState(() {
      traces = [...traces]..[i] = next;
      selected = next;
      history.clear();
    });
  }

  Future<void> readMoreParts() async {
    final sheet=drawing,p=project,owner=projectOwner;
    if(sheet==null || p==null || owner==null || busy)return;
    final area=await _showProjectDialog<Rect>(context:context,builder:(_)=>PidPhotoText(
        data:sheet.displayImage,turns:0,selectRegionOnly:true,
        allowFullSheet:{'image','ocr','pdfText'}.contains(p.origin),
        selectionTitle:tr('Odczytaj części we fragmencie','Read parts in an area'),
        selectionHint:tr('Zaznacz fragment instalacji. Obejmij całe symbole razem z kawałkiem rury.',
            'Select a section of the installation. Include complete symbols and a little adjoining pipe.')));
    if(area==null || !mounted || project?.id!=p.id || !owner.isCurrent)return;
    final before=traces;
    final found=await _showProjectDialog<List<PipeTrace>>(context:context,builder:(_)=>PidFocusView(
        drawing:sheet,region:area,parts:before,notes:p.notes,
        thumbnail:(box,w,h)=>sourceCrop(box,width:w,height:h,paddingTop:0,alignment:Alignment.center)));
    if(found==null || found.isEmpty || !mounted || project?.id!=p.id || !owner.isCurrent)return;
    final added = found;
    final next = [...before,...added];
    await writes;
    if(!mounted || project?.id!=p.id || !owner.isCurrent)return;
    try {
      if (!identical(before, traces) || !identical(sheet, drawing) ||
          !await PidStore.applyReference(p.id, before, next, owner, drawing: sheet)) {
        if (mounted && project?.id == p.id) {
          notify(tr('Arkusz zmienił się podczas odczytu. Otwórz odczyt ponownie.',
              'The sheet changed during review. Run the reading again.'));
        }
        return;
      }
    } catch (_) {
      if(mounted && project?.id==p.id)notify(tr('Nie udało się zapisać wybranych elementów.', 'Could not save the selected items.'));
      return;
    }
    if(!mounted || project?.id!=p.id || !owner.isCurrent)return;
    loadingProject=true;
    setState((){
      final start=before.length;
      traces=next;
      for (final (i,t) in added.indexed) {
        history.add((index:start+i,trace:t,added:true));
      }
      selected=added.first;overlay=true;model=true;routeFilter=null;
    });
    loadingProject=false;
    if(added.length==1){await inspectPart(added.single);return;}
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(
        tr('Dodano części do sprawdzenia: ${added.length}.','Added parts to verify: ${added.length}.'))));
  }

  Future<void> readSheetDetail(BuildContext ctx, Rect crop) async {
    final sheet = drawing!, p = project!;
    Rect normalized(Rect r) => Rect.fromLTRB(r.left / sheet.width, r.top / sheet.height,
            r.right / sheet.width, r.bottom / sheet.height)
        .intersect(const Rect.fromLTWH(0, 0, 1, 1));
    final area = normalized(crop.inflate(4));
    final saved = !{'ocr', 'dexpi', 'pdfText'}.contains(p.origin)
        ? null
        : PidPhotoLabels(0, [
            for (final n in p.notes)
              PidNote(n.text, normalized(n.box), null, n.readingTurns, n.pdfText)
          ]);
    await _showProjectDialog<void>(
        context: ctx,
        builder: (_) => PidPhotoText(
            data: sheet.displayImage,
            turns: 0,
            initialSelection: area.isEmpty ? null : area,
            exactLabels: p.origin == 'dexpi',
            savedLabels: saved));
  }

  // The dialog owns its snapshot. A confirmed edit rebuilds the path from
  // the original starting pipe, even when the changed arrow was far away.
  Future<void> _reviewSheetArrows() async {
    final image = drawing;
    final rotation = turns;
    var parts = traces;
    if (image == null || !widget.session.isCurrent || project?.origin == 'dexpi') return;
    await _showProjectDialog<void>(
        context: context, builder: (_) => StatefulBuilder(builder: (dialog, redraw) {
      final snapshot = parts;
      return PidSheetArrows(
        drawing: image, parts: snapshot, turns: rotation,
        onChoose: (section, region) {
          var delta = Offset(section.x2 - section.x1, section.y2 - section.y1);
          for (var n = 0; n < rotation % 4; n++) {
            delta = Offset(-delta.dy, delta.dx);
          }
          _showProjectDialog<void>(context: dialog, builder: (_) => PidPartLocation(
            drawing: image, turns: rotation, region: region.inflate(5),
            title: PidSheetArrows.caption(section.info,
                tr('Kierunek na zdjęciu', 'Direction on photo')),
            zoomOnOpen: true, area: true, minVisibleSpan: 72,
            footer: PidArrowReview(
              original: section.info.flowMark!, delta: delta,
              atEdge: section.info.flowMark!.touchesEdge(
                  Offset(section.x1, section.y1), Offset(section.x2, section.y2),
                  image.width, image.height),
              save: (mark) async {
                if (!dialog.mounted || !identical(snapshot, traces) ||
                    !identical(image, drawing) || !widget.session.isCurrent ||
                    project?.origin == 'dexpi') {
                  return false;
                }
                final updated = PidInfo.read({...section.info.toJson(), 'flowMark': mark.json()});
                if (!await _commitPhotoChange(section, updated, snapshot, image: image)) return false;
                if (dialog.mounted) redraw(() => parts = traces);
                return true;
              },
            ),
          ));
        },
      );
    }));
  }

  Future<PipeTrace?> _photoPath(BuildContext ctx, PipeTrace start,
      {bool allowModel = true}) async {
    final image = drawing;
    var parts = traces;
    final index = parts.indexOf(start);
    if (image == null || index < 0 || !widget.session.isCurrent) return null;
    final cursor = PidArrowCursor();
    final source = project;
    final owner = projectOwner;
    final destination = await _showProjectDialog<PipeTrace>(
        context: ctx, builder: (_) => StatefulBuilder(builder: (dialog, redraw) {
      final snapshot = parts;
      Future<bool> save(PipeTrace section, PidPipeFlowMark mark, {bool walking = false}) async {
        if (!dialog.mounted || !identical(snapshot, traces) ||
            !identical(image, drawing) || !widget.session.isCurrent ||
            project?.origin == 'dexpi' || section.info.kind != PidKind.pipe ||
            section.length <= 0 || (!walking && section.info.flowMark == null)) {
          return false;
        }
        final updated = PidInfo.read({...section.info.toJson(), 'flowMark': mark.json()});
        if (!await _commitPhotoChange(section, updated, snapshot, image: image)) return false;
        if (dialog.mounted) {
          if (walking) cursor.walk = traces[snapshot.indexOf(section)];
          redraw(() => parts = traces);
        }
        return true;
      }
      Future<bool?> review(PipeTrace section) async {
        if (!dialog.mounted || !identical(snapshot, traces) ||
            !identical(image, drawing) || !widget.session.isCurrent ||
            !snapshot.contains(section)) {
          return false;
        }
        final mark = await _choosePipeDirection(dialog, section, compareEnds: true);
        if (mark == null) return null;
        return save(section, mark, walking: true);
      }
      return PidPhotoPathView(
        sourceSheet: source != null && owner != null && source.origin != 'dexpi'
            ? (id: source.id, owner: owner) : null,
        reviewDirection: project?.origin == 'dexpi' ? null : review,
        key: ObjectKey(snapshot), drawing: image, initial: snapshot[index], parts: snapshot, cursor: cursor,
        turns: turns, industry: industry, radius: mesh.radius, bores: mesh.bores,
        allowModel: allowModel, saveArrow: project?.origin == 'dexpi' ? null : save);
    }));
    if (!mounted || !widget.session.isCurrent || destination == null ||
        !identical(image, drawing) || !identical(parts, traces) ||
        !parts.contains(destination)) {
      return null;
    }
    return destination;
  }

  Future<void> tracePhotoPipe(PipeTrace part) async {
    final sheet = drawing;
    final parts = traces;
    if (sheet == null || !widget.session.isCurrent || !parts.contains(part) ||
        part.info.kind != PidKind.pipe || part.length <= 0 ||
        project?.origin == 'dexpi') {
      return;
    }
    final next = await _photoPath(context, part, allowModel: false);
    if (next == null) return;
    await inspectPart(next);
  }

  Future<void> inspectPart(PipeTrace part, {void Function(String)? onRoute, bool insideFlow = false}) async {
    setState(() {
      selected = part;
      if (!routes.forPart(part).contains(routeFilter)) routeFilter = null;
    });
    final info = part.info;
    final pl = context.language == AppLanguage.pl;
    final family = referenceFamily(info.kind, industry, opposedPorts: info.equipmentReference?.opposedPortsOnSymbol == true);
    final meaning = switch ((info.kind, info.displayedValve)) {
      (PidKind.valve, ValveType.check) when info.isSwingCheck => tr(
          'Klapa wewnątrz korpusu odchyla się przy przepływie w jednym kierunku i zamyka przy przepływie wstecznym. Na modelu widać pokrywę nad klapą i boczną oś zawiasu.',
          'An internal disc swings open for forward flow and closes against reverse flow. The model shows the cover above the disc and the hinge at the side.'),
      (PidKind.pipe, _) => tr('Tym odcinkiem instalacji przepływa ciecz lub gaz.',
          'Liquid or gas flows through this section of the installation.'),
      (PidKind.nozzle, _) => tr('Króciec to miejsce, w którym rura łączy się z urządzeniem.',
          'A nozzle is the connection between a pipe and a piece of equipment.'),
      (PidKind.valve, ValveType.angle) => tr(
          'Oba przyłącza tego zaworu są ustawione pod kątem prostym. W tym miejscu przewód zmienia kierunek.',
          'The two ports of this valve meet at a right angle. The line changes direction here.'),
      (PidKind.valve, ValveType.plug) => tr(
          'Wewnątrz korpusu obraca się korek z otworem przelotowym. Gdy otwór pokrywa się z osią rury, medium może przepływać.',
          'A plug with a through-port rotates in the body. Flow can pass when its port aligns with the pipe.'),
      (PidKind.valve, ValveType.globe) => tr(
          'Grzybek przesuwa się względem gniazda i zmienia prześwit zaworu.',
          'A plug moves against its seat to vary the valve opening.'),
      (PidKind.valve, ValveType.diaphragm) => tr(
          'Elastyczna membrana dociska się do progu w korpusie i zamyka przepływ. Oddziela medium od części napędu.',
          'A flexible diaphragm closes against a weir in the valve body. It separates the fluid from the operating mechanism.'),
      (PidKind.valve, ValveType.butterfly) => tr(
          'W korpusie obraca się tarcza, która otwiera lub zamyka przepływ.',
          'A disc turns within the body to open or close the flow path.'),
      (PidKind.valve, ValveType.safety) => tr(
          'Sprężyna dociska grzybek do gniazda. Po otwarciu zaworu medium odpływa oddzielnym przyłączem.',
          'A spring holds the plug against its seat. When the valve opens, fluid exits through a separate port.'),
      (PidKind.tee, _) =>
        tr('Trójnik łączy trzy odcinki rurociągu.', 'A tee joins three pipe runs.'),
      (PidKind.reducer, _) => tr('Redukcja łączy dwa przewody o różnych średnicach.',
          'A reducer joins two different pipe sizes.'),
      (PidKind.flange, _) => tr(
          'Kołnierz łączy elementy rurociągu. Przez środkowy otwór przepływa medium. Rozstaw śrub zależy od wykonania.',
          'A flange joins piping components. Fluid passes through its central bore. The bolt pattern depends on the specification.'),
      (PidKind.restrictionOrifice, _) => tr(
          'Płyta z otworem ogranicza przepływ. Średnicę otworu określa dokumentacja kryzy.',
          'An orifice plate restricts flow. Its bore diameter is specified in the orifice documentation.'),
      (PidKind.plug, _) => tr(
          'Korek zamyka otwór przyłącza. Rodzaj przyłącza należy odczytać z dokumentacji.',
          'A plug closes a connection. Refer to its specification for the connection type.'),
      (PidKind.blindFlange, _) => tr('Pełna tarcza kołnierza zamyka koniec przyłącza.',
          'A solid flange closes the end of the connection.'),
      (PidKind.manhole, _) => tr('Właz umożliwia dostęp do wnętrza zbiornika podczas przeglądu.',
          'The manhole provides access to the vessel interior for inspection.'),
      (PidKind.flowArrow, _) => tr('Strzałka wskazuje kierunek przepływu podany na schemacie.',
          'The arrow shows the flow direction given on the sheet.'),
      (PidKind.offPage, _) => tr('W tym miejscu linia przechodzi na inny arkusz dokumentacji.',
          'The line continues on another drawing sheet at this point.'),
      (PidKind.valve, ValveType.check) => tr(
          'Ten zawór przepuszcza medium w jednym kierunku i ogranicza przepływ powrotny.',
          'This valve allows flow in one direction and restricts reverse flow.'),
      (PidKind.valve, ValveType.ball) => tr(
          'W środku zaworu obraca się kula z otworem. Jej położenie otwiera lub zamyka przepływ.',
          'Inside this valve, a ball with an opening turns to open or close the flow path.'),
      (PidKind.valve, ValveType.gate) => tr(
          'Wewnątrz zasuwy przesuwa się przegroda, która otwiera albo zamyka przepływ.',
          'A gate moves inside this valve to open or close the flow path.'),
      (PidKind.valve, _) => tr(
          'Zawór wpływa na przepływ w przewodzie. Dokładny typ wymaga sprawdzenia na schemacie.',
          'A valve controls flow through a line. Check the drawing to identify its exact type.'),
      (PidKind.pump, _) when info.equipmentReference?.opposedPortsOnSymbol == true => tr(
          'Dwa przyłącza leżą po przeciwnych stronach symbolu. W modelu biegną zgodnie z rysunkiem. Korpus i silnik pokazują przykładową pompę. Wykonanie i wymiary sprawdź w zestawieniu urządzeń.',
          'The drawing shows two connections on opposite sides of the symbol. Their axis follows the drawing. The casing and motor are illustrative. Check the equipment schedule for the installed type and dimensions.'),
      (PidKind.evrb, _) => tr(
          'Cały blok jest jednym komponentem. Dotknij jego części, aby sprawdzić jej funkcję. Przerywane kreski przy bloku w widoku trasy wskazują zasięg oznaczenia na arkuszu.',
          'The complete block is one component. Tap a member to see its function. Dashed guides beside the block in the route view show its extent on the drawing.'),
      (PidKind.equipment, _) => tr(
          'Ten element oznacza urządzenie instalacji. Rury łączą się z nim przez króćce.',
          'This part represents a piece of equipment. Pipes connect to it through nozzles.'),
      (PidKind.drawingMark, _) when info.controlMark && info.original == 'Raumtemperatur' => tr(
          'Ten punkt opisuje temperaturę pomieszczenia. Na zbliżeniu arkusza widać jego oznaczenie TIC.',
          'This point refers to room temperature. The close-up shows its TIC designation.'),
      (PidKind.drawingMark, _) when info.controlMark => tr(
          'Symbol aparatury pomiarowej lub sterowania. Pokazuje miejsce opisane na schemacie. Funkcję i powiązanie z urządzeniem sprawdź w opisie symbolu.',
          'Measurement or control point. It marks the position of the drawing symbol. Check its label to identify the function and connected equipment.'),
      (PidKind.drawingMark, _) => tr(
          'Tutaj na arkuszu jest oznaczenie. Typ urządzenia i przebieg jego połączeń wymagają sprawdzenia w legendzie. Możesz przypisać część przyciskiem „Popraw dane”.',
          'This mark is visible on the drawing. Check the legend for its equipment type and connections. Use Edit details to identify the part.'),
      (PidKind.instrumentLine, _) => tr(
          'Ta linia dochodzi do symbolu aparatury. W modelu kreski ułatwiają prześledzenie połączenia. Rodzaj sygnału wymaga sprawdzenia w legendzie arkusza.',
          'This line reaches an instrument symbol. The dashed trace follows its path. Check the drawing legend for the signal type.'),
      (PidKind.instrument, _) => tr(
          'Ten symbol wskazuje przyrząd pomiarowy lub kontrolny instalacji.',
          'This symbol identifies a measurement or control instrument in the installation.'),
      _ => tr(family!.purposePl, family.purposeEn),
    };
    final diagramPart =
        PipeTrace(0, 0, 64, info.kind == PidKind.equipment ? 42 : 0, part.ink, info);
    final isAngleValve = info.kind == PidKind.valve && info.displayedValve == ValveType.angle;
    final detailShape = info.kind == PidKind.valve ||
        {
          PidKind.nozzle,
          PidKind.tee,
          PidKind.reducer,
          PidKind.blindFlange,
          PidKind.flange,
          PidKind.restrictionOrifice,
          PidKind.plug,
          PidKind.manhole
        }.contains(info.kind);
    final faceOn = {
          PidKind.blindFlange,
          PidKind.flange,
          PidKind.restrictionOrifice,
          PidKind.manhole
        }.contains(info.kind) ||
        info.displayedValve == ValveType.butterfly;
    final flow = insideFlow ? null : PidPumpFlow.forComponent(part, traces);
    final stepIndex = flow?.steps.indexWhere((s) => identical(s.part, part)) ?? -1;
    Future<void> showFlow(BuildContext ctx, int index) async {
      final originalMesh = mesh;
      if (flow == null || !traces.contains(part)) return;
      await _showProjectDialog<void>(
          context: ctx,
          builder: (flowContext) => PidFlowView(
                flow: flow,
                initialStep: index,
                drawing: drawing!,
                radius: mesh.radius,
                quarterTurns: turns,
                boreScale: mesh.bores,
                industry: industry,
                inspect: (picked) async {
                  await inspectPart(picked, insideFlow: true);
                  if (flowContext.mounted && mesh != originalMesh) Navigator.pop(flowContext);
                },
              ));
      if (ctx.mounted && mesh != originalMesh) Navigator.pop(ctx);
    }
    final sourcePorts = photographedPorts(part);
    final locatedPorts = PipeMesh.withLocatedNozzles(part, traces);
    final body = info.kind == PidKind.tank ? info.equipmentReference?.cylindricalBody : null;
    final showDrawingPorts = locatedPorts != null && body == null;
    final diagramMesh = (showDrawingPorts ? locatedPorts : null) ??
        PipeMesh([diagramPart], referenceRadius: 5, uprightAngleValve: true, industry: industry);
    final crop = info.evidence ??
        Rect.fromPoints(Offset(part.x1, part.y1), Offset(part.x2, part.y2)).inflate(8);
    final sourceLabel =
        project?.notes.where((n) => n.text == info.original && n.box.overlaps(crop)).firstOrNull;
    final caption = sourceLabel?.caption(pl) ?? translatePid(info.original, pl);
    // Correcting a tag or DN changes the source to edited. That alone
    // cannot identify a valve body or justify a type-specific preview.
    final unidentifiedValve = info.kind == PidKind.valve &&
        info.displayedValve == ValveType.unknown &&
        (photoValve(part) ||
            (info.source == PidSource.candidate && info.evidence != null));
    Widget originalPreview(BoxConstraints bounds) => sourceCrop(crop,
        height: bounds.maxHeight,
        width: bounds.maxWidth,
        turns: sourceLabel?.readingTurns ?? turns,
        paddingTop: 0,
        alignment: Alignment.center);
    Widget symbolOnSheet(BuildContext ctx) => Column(
      key: const ValueKey('pid-original-symbol'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
          if(photoValve(part))
            valveSource(part,onRead:()=>readSheetDetail(ctx,crop))
          else ...[
          Row(children: [
            Expanded(
                child: Text(tr('Symbol na rysunku', 'Symbol on the drawing'),
                    style: Theme.of(ctx).textTheme.titleSmall)),
            IconButton(
                tooltip:
                    tr('Odczytaj fragment arkusza', 'Read this area of the drawing'),
                icon: const Icon(Icons.document_scanner_outlined),
                onPressed: () => readSheetDetail(ctx, crop))
          ]),
          sourceCrop(crop,
              turns: sourceLabel?.readingTurns ?? turns,
              height: unidentifiedValve ? 126 : 75,
              width: unidentifiedValve ? 350 : 260,
              alignment: unidentifiedValve ? Alignment.center : Alignment.centerLeft),
          ],
          TextButton.icon(
              key: const ValueKey('locate-symbol'),
              onPressed: () => _showProjectDialog<void>(
                  context: ctx,
                  builder: (_) => PidPartLocation(
                      drawing: drawing!, turns: turns, region: crop, title: info.label(pl))),
              icon: const Icon(Icons.my_location, size: 18),
              label: Text(tr('Pokaż miejsce na arkuszu', 'Locate on drawing'))),
      ],
    );
    PidMatchChoice? similarChoice;
    final canCompare = project?.origin != 'dexpi' && info.source != PidSource.engineering &&
        info.evidence != null && {PidKind.valve,PidKind.pump,PidKind.instrument,PidKind.reducer}.contains(info.kind) &&
        crop.shortestSide >= 4 && crop.longestSide <= 120;
    Widget similarButton(BuildContext ctx) => TextButton.icon(
      onPressed:() async {
        final choice=await _showProjectDialog<PidMatchChoice>(context:ctx,builder:(_)=>PidSimilarView(
          drawing:drawing!, seed:part, region:crop, parts:traces,
          thumbnail:(rect,w,h)=>sourceCrop(rect,width:w,height:h,paddingTop:0,alignment:Alignment.center)));
        if(choice==null || !ctx.mounted) return;
        similarChoice=choice;
        Navigator.pop(ctx);
      },
      icon:const Icon(Icons.manage_search,size:20),
      label:Text(tr('Znajdź podobne symbole','Find similar symbols')),
    );
    LegendValveChoice? legendChoice;
    String? requestedRoute;
    PipeTrace? requestedComponent;
    PidPipeFlowMark? chosenFlow;
    final directionSnapshot = traces, directionImage = drawing;
    final adjust = await _showProjectDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              scrollable: true,
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              title: Text(unidentifiedValve && info.source == PidSource.candidate
                  ? tr('Czy to zawór?', 'Is this a valve?')
                  : info.label(pl),
                  style: MediaQuery.sizeOf(ctx).width < 450
                      ? Theme.of(ctx).textTheme.titleLarge?.copyWith(fontSize: 20)
                      : null),
              content: SizedBox(
                  width: 400,
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (info.kind == PidKind.evrb && info.source == PidSource.candidate)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(tr(
                                  'Przypuszczalne rozpoznanie zespołu EVRB. Oznaczenie na zdjęciu wymaga potwierdzenia.',
                                  'Possible EVRB assembly. Confirm the designation on the drawing.'))),
                        if (info.drawingReference case final ref? when ref.continuation != null)
                          PidContinuationSummary(ref.continuation!,onFind:
                              projectOwner==null || registerSourceId==null ? null :
                                  ()=>followContinuation(ref,registerSourceId!,projectOwner!)),
                        if (info.source == PidSource.engineering &&
                            (info.drawingReference?.links.isNotEmpty ?? false)) ...[
                          FilledButton.tonalIcon(
                              icon: const Icon(Icons.account_tree_outlined),
                              label: Text(tr('Prześledź połączenia','Trace connections')),
                              onPressed: () async {
                                final next = await _showProjectDialog<PipeTrace>(context: ctx,
                                    builder: (_) => PidConnectionView(drawing: drawing!, parts: traces,
                                        initial: part, turns: turns, industry: industry, radius: mesh.radius, bores: mesh.bores));
                                if (next == null || identical(next,part) || !ctx.mounted || !traces.contains(next)) return;
                                requestedComponent = next;
                                Navigator.pop(ctx);
                              }),
                          const SizedBox(height: 8),
                        ],
                        if (flow != null && info.kind != PidKind.pump && stepIndex > 0 && stepIndex + 1 < flow.steps.length) ...[
                          Text(tr('Gałąź pompy ${flow.pump.info.tag}', 'Pump branch ${flow.pump.info.tag}'),
                              style: Theme.of(ctx).textTheme.titleSmall),
                          for (final (before, adjacent) in [
                            (true, flow.steps[stepIndex - 1]), (false, flow.steps[stepIndex + 1])
                          ])
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Row(crossAxisAlignment: CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic, children: [
                                SizedBox(width: pl ? 52 : 90, child: Text(before ? tr('Przed', 'Upstream') : tr('Za', 'Downstream'))),
                                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(adjacent.title(pl), style: Theme.of(ctx).textTheme.titleSmall),
                                  Text(adjacent.side != PidFlowSide.pump ? flow.description(adjacent, pl)
                                      : before ? tr('Tłoczenie DN ${flow.discharge.first.part.info.dn}', 'Discharge DN ${flow.discharge.first.part.info.dn}')
                                      : tr('Ssanie DN ${flow.suction.last.part.info.dn}', 'Suction DN ${flow.suction.last.part.info.dn}'),
                                      style: Theme.of(ctx).textTheme.bodySmall),
                                ])),
                              ]),
                            ),
                          const SizedBox(height: 8),
                          FilledButton.tonalIcon(
                              icon: const Icon(Icons.route_outlined),
                              label: Text(tr('Pokaż na trasie', 'Show on flow path')),
                              onPressed: () => showFlow(ctx, stepIndex)),
                          const SizedBox(height: 12),
                        ],
                        if (unidentifiedValve) ...[
                          symbolOnSheet(ctx),
                          if (canCompare) similarButton(ctx),
                          Text(tr(
                              'Porównaj symbol z legendą. Wybierz pasujący wiersz i potwierdź typ zaworu.',
                              'Compare the symbol with the legend. Choose the matching row and confirm the valve type.')),
                          if (projectOwner case final owner?)
                            PidDetailPhoto.legend(projectId: project!.id, owner: owner, originalPreview: originalPreview,
                              onIdentify:(choice){legendChoice=choice;Navigator.pop(ctx,true);}),
                        ] else if (info.kind == PidKind.evrb)
                          EvrbPreview(part: diagramPart, polish: pl, onLocate: (slot, label) {
                            final pos = Offset.lerp(Offset(part.x1, part.y1), Offset(part.x2, part.y2), slot.fraction)!;
                            final region = Rect.fromCircle(center: pos, radius: (part.length * .09).clamp(3.0, double.infinity));
                            _showProjectDialog<void>(context: ctx, builder: (_) => PidPartLocation(
                              drawing: drawing!, turns: turns, region: region, title: label, zoomOnOpen:true));
                          })
                        else if (info.kind != PidKind.drawingMark)
                          PidPartPreview(
                              mesh: diagramMesh,
                              title: info.label(pl),
                              yaw: showDrawingPorts
                                  ? -.12
                                  : isAngleValve
                                      ? .80
                                      : faceOn
                                          ? 1.14
                                          : info.kind == PidKind.reciprocatingPump
                                              ? .68
                                              : -.48,
                              pitch: showDrawingPorts
                                  ? 1.08
                                  : isAngleValve
                                      ? .31
                                      : faceOn
                                          ? 0.20
                                          : family != null || detailShape
                                              ? .52
                                              : .85,
                              scale: detailShape || family != null ? 1.24 : 1,
                              height: detailShape || family != null
                                  ? MediaQuery.sizeOf(ctx).height.clamp(500, 900) * .29
                                  : 155),
                        if (info.kind == PidKind.valve && !unidentifiedValve &&
                            info.sva == null && info.butterflyCatalog == null)
                          Padding(padding: const EdgeInsets.only(top: 6),
                            child: Text(tr('Podgląd typu zaworu. Długość zabudowy wymaga potwierdzenia.',
                                'Valve type preview. Confirm the face-to-face dimension.'),
                                style: Theme.of(ctx).textTheme.bodySmall)),
                        const SizedBox(height: 12),
                        if (body != null) ...[
                          Text(tr('Korpus zbiornika', 'Vessel body'),
                              style: Theme.of(ctx).textTheme.titleSmall),
                          Text(tr('Proporcje walca według projektu. Kształt dennic poglądowy.',
                              'The barrel follows the project dimensions. The heads are illustrative.'),
                              style: Theme.of(ctx).textTheme.bodySmall),
                          const SizedBox(height: 12),
                        ],
                        if (scheduleIndex[PidScheduleRow.key(
                                info.kind == PidKind.pipe && info.tag.isEmpty
                                    ? info.route
                                    : info.tag)]
                            case final rows?)
                          PidScheduleDetails(
                              rows: rows,
                              industry: industry,
                              preview: info.kind == PidKind.drawingMark),
                        if (info.vectorKey.isNotEmpty)
                          Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                  info.source == PidSource.edited
                                      ? tr(
                                          'Położenie pochodzi z PDF. Dane elementu poprawiono ręcznie.',
                                          'Position from the PDF. Part details were edited manually.')
                                      : info.kind != PidKind.pipe
                                          ? tr(
                                              'Położenie i oś przyłączy pochodzą z symbolu w PDF. Typ części pochodzi z wykazu.',
                                              'The PDF symbol gives the position and port axis. The type comes from the parts list.')
                                          : info.route.isEmpty
                                              ? tr(
                                                  'Przebieg odczytano z ciągłej linii na schemacie PDF.',
                                                  'The segment follows a continuous line on the PDF.')
                                              : tr(
                                                  'Trasę ${info.route} ustalono, śledząc linię na PDF do zaworu opisanego w wykazie.',
                                                  'Line ${info.route} was identified by following the PDF line to a valve in the list.'),
                                  style: Theme.of(ctx).textTheme.bodySmall)),
                        if (isAngleValve && info.drive == ValveDrive.unknown && info.sva == null)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                  tr('Wariant poglądowy z kołpakiem ochronnym na trzpieniu. Dokładne wykonanie sprawdź w wykazie armatury.',
                                      'Reference model with a protective spindle cap. Check the valve schedule for the exact construction.'),
                                  style: Theme.of(ctx).textTheme.bodyMedium)),
                        if (info.drawingReference case final drawingRef?) ...[
                          if (drawingRef.symbolAxis)
                            Text(tr('Oś króćca odtworzono z kreski szyjki i czoła kołnierza na symbolu projektu.',
                                'The nozzle axis follows the neck line and flange face drawn in the project symbol.')),

                          if (detailShape)
                            Text(tr(
                                'Kształt poglądowy tej rodziny. Dokładne wykonanie określa karta konkretnej części.',
                                'Representative shape for this family. Consult the identified part’s data sheet for the exact construction.')),
                          if (info.equipmentReference?.id != drawingRef.id || info.equipmentReference?.file != drawingRef.file)
                            Text('${drawingRef.file} · ${drawingRef.id}',
                              style: Theme.of(ctx).textTheme.bodySmall),
                          if (drawingRef.sizeCodes.any((s) => s.isNotEmpty))
                            Text(drawingRef.sizeCodes.toSet().length == 1
                                ? tr('Zapis średnicy w XML · ${drawingRef.sizeCodes.first}',
                                    'Size code in XML · ${drawingRef.sizeCodes.first}')
                                : [
                                    for (final (i, code) in drawingRef.sizeCodes.indexed)
                                      if (code.isNotEmpty)
                                        '${tr("Przyłącze", "Port")} ${i + 1} · ${tr("kod XML", "XML code")} $code'
                                  ].join('\n')),
                          if (drawingRef.portSizes.toSet().length > 1)
                            Text([
                              for (final (i, dn) in drawingRef.portSizes.indexed)
                                if (dn.isNotEmpty) '${tr("Przyłącze", "Port")} ${i + 1} · DN $dn'
                            ].join('\n')),
                        ],
                        if (info.displayedValve == ValveType.plug)
                          TextButton.icon(
                            onPressed:()=>openPidProductReference(ctx, 'https://www.flowserve.com/products/products-catalog/valves/plug-valves/non-lubricated-plug-valves/non-lubricated-plug-valves-g4/', pl),
                            icon:const Icon(Icons.open_in_new,size:16),
                            label:Text(tr('Przykład konstrukcji · Durco G4','Example construction · Durco G4'))),
                        if (info.valveType == ValveType.diaphragm) ...[
                          if (info.drive == ValveDrive.unknown)
                            Text(tr('Sposób sterowania nie jest podany na rysunku.',
                                'The drawing does not specify the operator.')),
                          if (industry == PidIndustry.pharmaceutical)
                            TextButton.icon(
                                onPressed: () => openPidProductReference(ctx, 'https://assets.alfalaval.com/documents/p3350a773/alfa-laval-unique-dv-st-ultrapure-product-leaflet-en-gb.pdf', pl),
                                icon: const Icon(Icons.open_in_new, size: 16),
                                label: Text(tr('Przykład higieniczny · Alfa Laval DV-ST',
                                    'Hygienic example · Alfa Laval DV-ST'))),
                        ],
                        if (info.kind == PidKind.vessel)
                          ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              title: Text(info.article == reflexS25Code
                                  ? tr('Wymiary katalogowe · Reflex S 25',
                                      'Catalog dimensions · Reflex S 25')
                                  : tr('Przykład wykonania · Reflex S 25',
                                      'Reference family · Reflex S 25')),
                              subtitle: Text(tr('Profil według STEP producenta · 8704200',
                                  'Profile from manufacturer STEP · 8704200')),
                              children: [
                                Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(tr(
                                        'Korpus Ø 280 mm · wysokość całkowita 518 mm. Objętość nominalna 25 l, przyłącze G ¾.',
                                        'Shell Ø 280 mm · overall height 518 mm. Nominal volume 25 L, connection G ¾.'))),
                                if (info.article != reflexS25Code)
                                  Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(tr(
                                          'Wymiary dotyczą tego przykładu. Wykonanie na instalacji można potwierdzić na tabliczce lub w zestawieniu urządzeń.',
                                          'These dimensions apply to this example. Check the equipment schedule or nameplate for the installed version.'))),
                                Wrap(spacing: 8, children: [
                                  TextButton.icon(
                                      onPressed: () => openPidProductReference(ctx, industrialFamilies[PidKind.vessel]!.url, pl),
                                      icon: const Icon(Icons.open_in_new, size: 16),
                                      label: Text(tr('Karta producenta', 'Product data'))),
                                  TextButton.icon(
                                      onPressed: () => openPidProductReference(ctx, reflexS25Step, pl),
                                      icon: const Icon(Icons.download_outlined, size: 16),
                                      label: Text(tr('Pobierz STEP', 'Download STEP')))
                                ])
                              ]),
                        if (info.article.isNotEmpty)
                          Text(tr('Nr katalogowy · ${info.article}',
                              'Manufacturer part no. · ${info.article}')),
                        if (info.butterflyCatalog case final sku?)
                          butterflyDimensions(sku)
                        else if (VfyLg.find(info.article) != null)
                          Text(tr(
                              'Numer Danfoss wskazuje przepustnicę VFY-LG. Sprawdź zgodność typu, napędu i DN z arkuszem.',
                              'The Danfoss number identifies a VFY-LG butterfly valve. Check the type, operator and DN against the drawing.')),
                        if (Sva15.find(info.article) != null && info.sva == null)
                          Text(tr(
                              'Dane na rysunku różnią się od danych tego numeru katalogowego. Sprawdź typ, napęd i DN.',
                              'The drawing and catalog entry disagree. Check type, actuation and nominal size.')),
                        if (info.sva case final Sva15 sku)
                          catalogDimensions(sku, example: false)
                        else if (isAngleValve &&
                            industry == PidIndustry.refrigeration &&
                            info.dn == '15' &&
                            info.article.isEmpty &&
                            [ValveDrive.unknown, ValveDrive.wheel].contains(info.drive))
                          catalogDimensions(
                              info.drive == ValveDrive.wheel ? Sva15.dinWheel : Sva15.ansiCap,
                              example: true),
                        if (locatedPorts != null)
                          TextButton.icon(
                              icon: const Icon(Icons.hub_outlined),
                              label: Text(tr('Pokaż króćce na modelu', 'Show nozzles on model')),
                              onPressed: () async {
                                final line = await _showProjectDialog<String>(
                                    context: ctx,
                                    builder: (_) =>
                                        PidNozzleMap(mesh: locatedPorts, routes: routes));
                                if (line != null && ctx.mounted) {
                                  requestedRoute = line;
                                  Navigator.pop(ctx);
                                }
                              }),
                        if (flow != null && info.kind == PidKind.pump)
                          FilledButton.tonalIcon(
                            icon: const Icon(Icons.route_outlined),
                            label: Text(tr('Prześledź przepływ', 'Trace flow')),
                            onPressed: () => showFlow(ctx, 0)),
                        if (info.evidence!=null && sourcePorts.isNotEmpty)
                          OutlinedButton.icon(icon:const Icon(Icons.hub_outlined),
                            label:Text(tr('Pokaż przyłącza na schemacie (${sourcePorts.length})',
                                'Show connections on drawing (${sourcePorts.length})')),
                            onPressed:()async{
                              final line=await _showProjectDialog<PipeTrace>(context:ctx,builder:(_)=>PidPhotoPorts(
                                drawing:drawing!,part:part,parts:traces,crop:(r,w,h)=>sourceCrop(r,width:w,height:h,
                                  paddingTop:0,margin:0,alignment:Alignment.center)));
                              if(line==null || !ctx.mounted)return;
                              final before = traces;
                              final target = await _photoPath(ctx, line);
                              if (ctx.mounted && (target != null || !identical(before, traces))) {
                                requestedComponent = target;
                                Navigator.pop(ctx);
                              }
                            })
                        else if (info.equipmentReference case final reference?)
                          equipmentData(reference, pl, (line) {
                            requestedRoute = line;
                            Navigator.pop(ctx);
                          }),
                        if (family != null && family.url.isNotEmpty && info.kind != PidKind.vessel)
                          TextButton.icon(
                            onPressed: () => openPidProductReference(ctx, family.url, pl),
                            icon: const Icon(Icons.open_in_new, size: 16),
                            label: Text(tr('Przykład wykonania · ${family.maker}',
                                'Reference family · ${family.maker}')),
                          ),
                        if (!unidentifiedValve) Text([meaning, info.instrumentMeaning(pl)].nonNulls.join(' '),
                            style: Theme.of(ctx).textTheme.bodyLarge),
                        const SizedBox(height: 8),
                        if (info.kind != PidKind.drawingMark && info.equipmentReference == null && sourcePorts.isEmpty)
                          Text(connections(info)),
                        if(info.kind==PidKind.pipe && project?.origin!='dexpi' && part.length>0)
                          FilledButton.tonalIcon(key:const ValueKey('follow-photo-pipe'),icon:const Icon(Icons.route_outlined),
                            label:Text(tr('Dokąd prowadzi rura?','Where does this pipe go?')),onPressed:() async{
                              final before = traces;
                              final target = await _photoPath(ctx, part);
                              if (ctx.mounted && (target != null || !identical(before, traces))) {
                                requestedComponent = target;
                                Navigator.pop(ctx);
                              }
                            }),
                        for (final route in routes.forPart(part))
                          TextButton.icon(
                            onPressed: () {
                              requestedRoute = route;
                              Navigator.pop(ctx);
                            },
                            icon: const Icon(Icons.route_outlined),
                            label: Text(tr('Pokaż trasę · ${routes.title(route, true)}',
                                'Show route · ${routes.title(route, false)}')),
                          ),
                        if(info.kind==PidKind.pipe && project?.origin!='dexpi' && part.length>0)
                          OutlinedButton.icon(icon:const Icon(Icons.trending_flat),
                              key:const ValueKey('pipe-local-direction'),
                              label:Text(info.flowMark?.visible==true ?
                                tr('Przepływ na schemacie · ${info.flowMark!.direction(Offset(part.x1,part.y1),Offset(part.x2,part.y2),true,turns:turns)}',
                                   'Flow on drawing · ${info.flowMark!.direction(Offset(part.x1,part.y1),Offset(part.x2,part.y2),false,turns:turns)}'):
                                tr('Sprawdź kierunek przepływu','Check flow direction')),
                              onPressed:() async{
                                final value = await _choosePipeDirection(ctx, part);
                                if(value!=null && ctx.mounted){chosenFlow=value;Navigator.pop(ctx);}
                              }),
                        if (info.kind == PidKind.pipe)
                          pipeParameters(info)
                        else if (info.dn.isNotEmpty)
                          Text(tr('Średnica nominalna: DN ${info.dn}.',
                              'Nominal size: DN ${info.dn}.')),
                        if (info.routeConflict)
                          Text(tr(
                              'Dwa odczyty oznaczenia tej rury różnią się. Sprawdź napis na arkuszu.',
                              'Two readings of the line label disagree. Check the printed label.')),
                        if (info.kind == PidKind.pump && info.original.trim().toUpperCase() == 'FU')
                          Text(tr('FU · Napęd z regulacją prędkości obrotowej (falownik).',
                              'FU · Variable-speed drive (frequency inverter).'))
                        else if (info.original.isNotEmpty)
                          Text([caption, info.original].nonNulls.toSet().join(' · ')),
                        const SizedBox(height: 12),
                        if (info.legendCaption.isNotEmpty)
                          Text('${tr("Legenda", "Legend")} · ${info.legendCaption}',
                              style: Theme.of(ctx).textTheme.titleSmall),
                        if (!unidentifiedValve) symbolOnSheet(ctx),
                        if (!unidentifiedValve && photoValve(part) && projectOwner != null)
                          PidDetailPhoto.legend(
                              projectId: project!.id, owner: projectOwner!,
                              originalPreview: originalPreview,
                              onIdentify: (choice) {
                                legendChoice = choice;
                                Navigator.pop(ctx, true);
                              }),
                        if (canCompare && !unidentifiedValve) similarButton(ctx),
                        if (projectOwner case final owner?)
                          PidDetailPhoto(
                              projectId: project!.id,
                              line: part,
                              owner: owner,
                              originalPreview: originalPreview),
                        if (info.source == PidSource.candidate && !unidentifiedValve)
                          Text(
                              info.legendCaption.isEmpty
                                  ? tr('Typ i połączenie do potwierdzenia', 'Verify the type and connection')
                                  : tr('Sprawdź DN, oznaczenie i połączenia.', 'Check the DN, tag and connections.'),
                              style: Theme.of(ctx).textTheme.bodySmall),
                      ])),
              actions: [
                TextButton.icon(
                    onPressed: () => Navigator.pop(ctx, true),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: Text(tr('Popraw dane', 'Edit details'))),
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(tr('Wróć do schematu', 'Back to diagram')))
              ],
            ));
    if (!mounted) return;
    if(chosenFlow case final value?){
      if (directionImage == null) return;
      final saved = await _savePipeDirection(part, value, directionSnapshot, directionImage);
      if (saved == null || !mounted) return;
      await inspectPart(saved, onRoute: onRoute, insideFlow: insideFlow);
      return;
    }
    if (similarChoice case final choice?) {
      if (!traces.contains(part)) return;
      if (choice.existing case final found?) {
        if (traces.contains(found)) await inspectPart(found,onRoute:onRoute,insideFlow:insideFlow);
      } else if (choice.verified case final edited?) {
        final added=similarPidCandidate(part,crop,choice.match).withInfo(edited);
        setState((){
          traces=[...traces,added];
          selected=added;
          history.add((index:traces.length-1, trace:added, added:true));
        });
        await inspectPart(added,onRoute:onRoute,insideFlow:insideFlow);
      }
    } else if (requestedComponent case final next?) {
      await inspectPart(next, onRoute: onRoute, insideFlow: insideFlow);
    } else if (requestedRoute case final name?) {
      if (onRoute != null) {
        onRoute(name);
      } else {
        await fullModel(initialRoute: name);
      }
    } else if (adjust == true) {
      if (legendChoice case final choice?) {
        await confirmValve(part, choice, crop);
      } else {
        await editPart(part);
      }
    }
  }

  Widget butterflyDimensions(VfyLg sku) {
    final pl = context.language == AppLanguage.pl;
    String mm(double n) => n == n.roundToDouble()
        ? '${n.round()} mm' : '${tr(n.toString().replaceAll('.', ','), n.toString())} mm';
    final dimensions = [
      (tr('D · Długość zabudowy', 'D · Face-to-face length'), sku.faceToFaceMm),
      (tr('A · Od osi do dołu korpusu', 'A · Centreline to body bottom'), sku.belowAxisMm),
      (tr('B · Od osi do góry pokrętła', 'B · Centreline to top of wheel'), sku.aboveAxisMm),
      (tr('C · Odsunięcie pokrętła', 'C · Handwheel offset'), VfyLg.wheelOffsetMm),
      (tr('ØE · Średnica pokrętła', 'ØE · Handwheel diameter'), VfyLg.wheelDiameterMm),
    ];
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(tr('Wymiary katalogowe', 'Catalog dimensions')),
      subtitle: Text('Danfoss VFY-LG · DN ${sku.dn} · ${sku.code}'),
      children: [
        Align(alignment:Alignment.centerLeft, child:Text(tr(
            'Korpus z gwintowanymi uchami i napęd z przekładnią ślimakową.',
            'Tapped lug body and worm gear operator.'))),
        for (final row in dimensions) PidCatalogDimension(row.$1, mm(row.$2)),
        Wrap(children:[
          TextButton(onPressed:()=>openPidProductReference(context, sku.pageUrl, pl),child:Text(tr('Karta produktu','Product data'))),
          TextButton(onPressed:()=>openPidProductReference(context, VfyLg.drawingUrl, pl),child:Text(tr('Rysunek wymiarowy','Dimensional drawing'))),
        ]),
      ],
    );
  }

  Widget catalogDimensions(Sva15 sku, {required bool example}) {
    final pl = context.language == AppLanguage.pl;
    String mm(num value) {
      final n = value == value.toInt() ? value.toInt().toString() : value.toString();
      return "${tr(n.replaceAll('.', ','), n)} mm";
    }

    final rows = [
      (tr('Wysokość na rysunku produktu', 'Height on item drawing'), mm(sku.drawnHeightMm)),
      (
        tr('Wysokość maks. według tabeli serii', 'Maximum in series table'),
        mm(sku.maximumHeightMm)
      ),
      (tr('Od osi do końca przyłącza', 'Centre to connection end'), mm(Sva15.axisToEndMm)),
      (tr('Szerokość pokrywy', 'Bonnet width'), mm(Sva15.bonnetWidthMm)),
      (
        sku.wheel
            ? tr('Średnica pokrętła', 'Handwheel diameter')
            : tr('Średnica kołpaka', 'Cap diameter'),
        mm(sku.operatorDiameterMm)
      ),
      (tr('Koniec do spawania', 'Weld end'), '${mm(Sva15.weldOdMm)} × ${mm(sku.wallMm)}'),
    ];
    return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        title: Text(example
            ? tr('Wymiary przykładowego zaworu', 'Example valve dimensions')
            : tr('Wymiary katalogowe', 'Catalog dimensions')),
        subtitle: Text('Danfoss SVA-S 15 · ${sku.code}'),
        children: [
          for (final row in rows) PidCatalogDimension(row.$1, row.$2),
          Align(alignment: Alignment.centerLeft, child: Text(sku.standard)),
          Wrap(children: [
            TextButton(
                onPressed: () => openPidProductReference(context, sku.pageUrl, pl),
                child: Text(tr('Karta produktu', 'Product data'))),
            TextButton(
                onPressed: () => openPidProductReference(context, sku.drawingUrl, pl),
                child: Text(tr('Rysunek wymiarowy', 'Dimension drawing'))),
            TextButton(
                onPressed: () => openPidProductReference(context, sku.viewerUrl, pl),
                child: Text(tr('Otwórz CAD 3D Danfoss', 'Open Danfoss 3D CAD'))),
            TextButton(
                onPressed: () => openPidProductReference(context, Sva15.familyDrawingUrl, pl),
                child: Text(tr('Tabela serii SVA', 'SVA series table')))
          ])
        ]);
  }

  Widget equipmentData(PidEquipmentReference reference, bool pl, ValueChanged<String> showRoute) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              reference.fromPhoto
                  ? tr('Oznaczenia na zdjęciu', 'Labels in the photo')
                  : tr('Dane urządzenia z DEXPI', 'Equipment data from DEXPI'),
              style: Theme.of(context).textTheme.titleSmall),
          for (final d in reference.dimensions)
            Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Row(children: [
                  Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(pl ? d.measure.pl : d.measure.en),
                    if (d.sourceId != reference.id)
                      Text(d.sourceId, style: Theme.of(context).textTheme.bodySmall)
                  ])),
                  Text(d.display(pl))
                ])),
          if (reference.mm(PidMeasure.plateWidth) != null &&
              reference.mm(PidMeasure.plateHeight) != null)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                    tr('Proporcje płyt pochodzą z projektu. Liczba płyt i rozmieszczenie przyłączy są poglądowe.',
                        'Plate proportions come from the project. Plate count and port positions are illustrative.'),
                    style: Theme.of(context).textTheme.bodySmall)),
          if (reference.ports.isNotEmpty)
            ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 6),
                subtitle: reference.fromPhoto &&
                        reference.ports.any((p) => p.id == 'inlet' && p.dn.isNotEmpty) &&
                        reference.ports.any((p) => p.id == 'outlet' && p.dn.isNotEmpty)
                    ? Text([
                        for (final port in reference.ports)
                          if (port.id == 'inlet') tr('Ssanie DN ${port.dn}', 'Suction DN ${port.dn}')
                          else if (port.id == 'outlet')
                            tr('Tłoczenie DN ${port.dn}', 'Discharge DN ${port.dn}')
                      ].join(' · '))
                    : null,
                title: Text(reference.fromPhoto
                    ? tr('Odczytane króćce (${reference.ports.length})',
                        'Identified nozzles (${reference.ports.length})')
                    : tr('Króćce i linie (${reference.ports.length})',
                        'Nozzles and lines (${reference.ports.length})')),
                children: [
                  for (final port in reference.ports)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text([
                        if (reference.fromPhoto && port.id == 'inlet')
                          tr('Króciec ssawny', 'Suction nozzle')
                        else if (reference.fromPhoto && port.id == 'outlet')
                          tr('Króciec tłoczny', 'Discharge nozzle')
                        else
                          port.location(pl),
                        if (port.dn.isNotEmpty) 'DN ${port.dn}'
                      ].join(' · ')),
                      subtitle: port.lines.isEmpty
                          ? Text(reference.fromPhoto
                              ? tr('Dalsze połączenie do sprawdzenia', 'Connection to verify')
                              : tr('Brak oznaczenia linii', 'Line tag unavailable'))
                          : Wrap(spacing: 6, children: [
                              for (final line in port.lines)
                                if (routes.partsOf(line).isNotEmpty)
                                  TextButton.icon(
                                      onPressed: () => showRoute(line),
                                      icon: const Icon(Icons.route_outlined, size: 16),
                                      label: Text(line))
                                else
                                  Text(line)
                            ]),
                    )
                ]),
          Text('${reference.file} · ${reference.id}', style: Theme.of(context).textTheme.bodySmall),
        ]),
      );

  Widget pipeParameters(PidInfo info) {
    final pl = context.language == AppLanguage.pl;
    final conflict = tr('Sprzeczne odczyty', 'Conflicting readings');
    String number(double v) {
      final n =
          v.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
      return tr(n.replaceAll('.', ','), n);
    }

    String metric(double? v, bool disputed, String origin) {
      if (disputed) return conflict;
      if (v == null) return tr('Brak danych', 'Unknown');
      final provenance = switch (origin) {
        'label' => tr('odczyt opisu', 'label reading'),
        'pdfText' => tr('z warstwy tekstowej PDF', 'from the PDF text layer'),
        'schedule' => tr('z wykazu części', 'from the parts list'),
        'lineSchedule' => tr('z wykazu rurociągów · jedna średnica na tej trasie',
            'from the line list · single size on this route'),
        'manual' => tr('wpis użytkownika', 'user entry'),
        _ => tr('źródło niezapisane', 'source unrecorded'),
      };
      return '${number(v)} mm · $provenance';
    }

    final source = switch (info.dnOrigin) {
      'dexpi' => tr('z projektu DEXPI', 'from the DEXPI project'),
      'route' => tr('z tej samej trasy', 'from the same line'),
      'nozzle' => tr('z opisu króćca', 'from nozzle label'),
      'manual' => tr('wpis użytkownika', 'user entry'),
      'label' => tr('odczyt opisu', 'label reading'),
      'pdfText' => tr('z warstwy tekstowej PDF', 'from the PDF text layer'),
      'schedule' => tr('z wykazu części', 'from the parts list'),
      'lineSchedule' => tr('z wykazu rurociągów · jedna średnica na tej trasie',
          'from the line list · single size on this route'),
      _ =>
        info.source == PidSource.reviewed ? tr('sprawdzone na rysunku', 'reviewed on drawing') : '',
    };
    final rows = [
      (
        tr('Średnica nominalna', 'Nominal size'),
        info.dn.isEmpty
            ? (info.dnOrigin == 'conflict' ? conflict : tr('Brak danych', 'Unknown'))
            : ['DN ${info.dn}', if (source.isNotEmpty) source].join(' · ')
      ),
      (
        tr('Średnica zewnętrzna', 'Outside diameter'),
        metric(info.outerDiameterMm, info.odConflict, info.odOrigin)
      ),
      (
        tr('Grubość ścianki', 'Wall thickness'),
        metric(info.wallMm, info.wallConflict, info.wallOrigin)
      ),
      if (info.pipeFluidCode.isNotEmpty && info.pipeReference == null)
        (tr('Kod medium', 'Fluid code'), '${info.pipeFluidCode} (${info.fluidSource(pl)})'),
      if (info.pipeReference case final ref?) ...[
        if (ref.pipingClass.isNotEmpty) (tr('Klasa rurociągu', 'Piping class'), ref.pipingClass),
        if (info.pipeFluidCode.isNotEmpty) (tr('Kod medium', 'Fluid code'), info.pipeFluidCode),
        (tr('Źródło danych', 'Engineering source'), [ref.file, ref.id].join('\n')),
      ],
    ];
    return Column(children: [
      for (final row in rows)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Text(row.$1)),
              const SizedBox(width: 8),
              Expanded(child: Text(row.$2))
            ])),
      if (info.insideDiameterMm case final double inside)
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 6),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                ExcludeSemantics(
                    child: SizedBox.square(
                        dimension: 72,
                        child: DecoratedBox(
                            decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Theme.of(context).colorScheme.primary),
                            child: FractionallySizedBox(
                                widthFactor: inside / info.outerDiameterMm!,
                                heightFactor: inside / info.outerDiameterMm!,
                                child: DecoratedBox(
                                    decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .surfaceContainerHighest)))))),
                const SizedBox(width: 14),
                Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('Obliczona średnica wewnętrzna', 'Calculated inside diameter')),
                  Text('${number(inside)} mm', style: Theme.of(context).textTheme.titleLarge),
                  Text('${number(info.outerDiameterMm!)} − 2 × ${number(info.wallMm!)} mm',
                      style: Theme.of(context).textTheme.bodySmall),
                ])),
              ]),
            ),
          ),
        ),
    ]);
  }

  Future<PipeTrace?> pickPart({bool reviewFirst = false}) {
    final pl = context.language == AppLanguage.pl;
    return _showProjectDialog<PipeTrace>(
        context: context,
        builder: (_) => PidInventory(
            parts: traces,
            polish: pl,
            reviewFirst: reviewFirst,
            turns: turns,
            sourceThumbnail: (part) => sourceCrop(
                part.info.evidence ??
                    Rect.fromPoints(Offset(part.x1, part.y1), Offset(part.x2, part.y2)).inflate(4),
                turns: turns,
                height: 46,
                width: 56,
                paddingTop: 0)));
  }

  Future<void> choosePart({bool reviewFirst = false}) async {
    final chosen = await pickPart(reviewFirst: reviewFirst);
    if (mounted && chosen != null && traces.contains(chosen)) await inspectPart(chosen);
  }

  Widget details() {
    final t = selected, pl = context.language == AppLanguage.pl;
    final reviewCount = traces.where((t) => t.info.needsReview).length;
    if (traces.isEmpty) return const SizedBox.shrink();

    return Card(
        child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (reviewCount > 0)
                TextButton.icon(
                    key: const ValueKey('pid-open-review'),
                    onPressed: () => choosePart(reviewFirst: true),
                    icon: const Icon(Icons.location_searching, size: 18),
                    label: Text(tr('Do sprawdzenia ($reviewCount)', 'To review ($reviewCount)'))),
              if (t != null) ...[
                Row(children: [
                  Expanded(child: Text(t.info.label(pl), style: Theme.of(context).textTheme.titleMedium)),
                  IconButton(tooltip: tr('Edytuj element', 'Edit part'),
                      icon: const Icon(Icons.edit_outlined), onPressed: () => editPart(t)),
                ]),
                if (t.info.kind != PidKind.drawingMark) Text(connections(t.info)),
                if (t.info.kind == PidKind.valve)
                  Text(tr(
                      'Napęd: ${[
                        'do ustalenia',
                        'dźwignia',
                        'pokrętło',
                        'siłownik'
                      ][t.info.drive.index]}',
                      'Actuation: ${[
                        'unknown',
                        'lever',
                        'handwheel',
                        'actuator'
                      ][t.info.drive.index]}')),
                if (t.info.original.isNotEmpty)
                  Text([
                    project!.notes
                            .where((n) => n.text == t.info.original)
                            .firstOrNull
                            ?.caption(pl) ??
                        translatePid(t.info.original, pl),
                    t.info.original
                  ].nonNulls.toSet().join(' · ')),
                Text(
                    switch (t.info.source) {
                      PidSource.candidate => tr('Odczyt do potwierdzenia', 'Reading to verify'),
                      PidSource.engineering => tr('Z projektu DEXPI', 'From the DEXPI project'),
                      PidSource.reviewed => tr('Sprawdzone na zdjęciu', 'Reviewed against photo'),
                      PidSource.edited => tr('Poprawione ręcznie', 'Manually edited')
                    },
                    style: Theme.of(context).textTheme.bodySmall),
                if (t.info.evidence case final rect?) sourceCrop(rect),
              ],
            ])));
  }

  Widget sourceCrop(Rect rect,
      {double height = 75,
      int turns = 0,
      double width = 260,
      double paddingTop = 8,
      double margin = 8,
      Alignment alignment = Alignment.centerLeft}) {
    final d = drawing!;
    final area =
        rect.inflate(margin).intersect(Rect.fromLTWH(0, 0, d.width.toDouble(), d.height.toDouble()));
    if (area.isEmpty) return const SizedBox.shrink();
    return Padding(
        padding: EdgeInsets.only(top: paddingTop),
        child: SizedBox(
            height: height,
            width: width,
            child: FittedBox(
                alignment: alignment,
                fit: BoxFit.contain,
                child: RotatedBox(
                    quarterTurns: turns,
                    child: ClipRect(
                        child: SizedBox(
                            width: area.width,
                            height: area.height,
                            child: Stack(clipBehavior: Clip.hardEdge, children: [
                              Positioned(
                                  left: -area.left,
                                  top: -area.top,
                                  width: d.width.toDouble(),
                                  height: d.height.toDouble(),
                                  child: Image.memory(d.displayImage, fit: BoxFit.fill))
                            ])))))));
  }

  Future<void> openScheduleTag(String tag) async {
    final p = project!, rows = scheduleIndex[tag] ?? [];
    if (rows.isEmpty) return;
    final labels = p.notes.where((n) => PidScheduleRow.key(n.text) == tag).toList();
    final line = rows.any((r) => r.isPipeLine);
    final parts = traces
        .where((t) =>
            PidScheduleRow.key(t.info.tag) == tag ||
            (line && t.info.kind == PidKind.pipe && PidScheduleRow.key(t.info.route) == tag))
        .toList();
    if (!line && labels.length == 1) {
      await openDrawingNote(labels.single);
      return;
    }
    if (!line && labels.isEmpty && parts.length == 1) {
      await inspectPart(parts.single);
      return;
    }
    await _showProjectDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(tag),
                content: SizedBox(
                    width: 380,
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          PidScheduleDetails(rows: rows, industry: industry),
                          if (labels.isEmpty && parts.isEmpty)
                            Text(tr('Położenie tego oznaczenia wymaga wskazania na arkuszu.',
                                'The position of this tag still needs to be located on the sheet.')),
                          for (final (i, n) in labels.indexed)
                            TextButton.icon(
                                icon: const Icon(Icons.my_location),
                                label: Text(tr('Wystąpienie na arkuszu ${i + 1}',
                                    'Occurrence on sheet ${i + 1}')),
                                onPressed: () => _showProjectDialog<void>(
                                    context: ctx,
                                    builder: (_) => PidPartLocation(
                                        drawing: p.drawing, turns: turns, region: n.box, title: tag))),
                          if (line && parts.isNotEmpty)
                            FilledButton.tonalIcon(
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  fullModel(initialRoute: parts.first.info.route);
                                },
                                icon: const Icon(Icons.route),
                                label: Text(tr('Pokaż trasę w 3D', 'Show line in 3D'))),
                          if (!line && labels.isEmpty)
                            for (final (i, t) in parts.indexed)
                              TextButton(
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    inspectPart(t);
                                  },
                                  child: Text(
                                      tr('Część na rysunku ${i + 1}', 'Part on drawing ${i + 1}')))
                        ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx), child: Text(tr('Zamknij', 'Close')))
                ]));
  }

  Future<void> openDrawingNote(PidNote n) async {
    final p = project!, pl = context.language == AppLanguage.pl;
    final caption = n.caption(pl), title = caption ?? n.text;
    final rows = scheduleIndex[PidScheduleRow.key(n.text)] ?? [];
    FocusManager.instance.primaryFocus?.unfocus();
    await _showProjectDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(title),
                content: SizedBox(
                    width: rows.isEmpty ? 260 : 380,
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (caption != null && caption != n.text) Text(n.text),
                          if (n.pdfText) Text(tr('Warstwa tekstowa PDF', 'PDF text layer')),
                          sourceCrop(n.box.inflate(1.8), turns: n.readingTurns),
                          if (rows.isNotEmpty) PidScheduleDetails(rows: rows, industry: industry)
                        ])),
                actions: [
                  TextButton.icon(
                      onPressed: () => _showProjectDialog<void>(
                          context: ctx,
                          builder: (_) =>
                              PidPartLocation(drawing: p.drawing, turns: turns, region: n.box, title: title)),
                      icon: const Icon(Icons.my_location, size: 18),
                      label: Text(tr('Pokaż na arkuszu', 'Locate on sheet'))),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx), child: Text(tr('Zamknij', 'Close')))
                ]));
  }

  Widget notesPanel() => PidDrawingNotes(
      key: ValueKey(('notes', project!.id)), notes: project!.notes, onOpen: openDrawingNote);

  String _errorMessage() => switch (error) {
    'picker' => tr('Nie udało się otworzyć okna wyboru pliku. Dotknij przycisku ponownie.',
        'Could not open the file picker. Tap the button to try again.'),
    'gallery' => tr('Nie udało się otworzyć galerii. Wybierz zdjęcie z plików lub spróbuj ponownie.',
        'Could not open the gallery. Choose a photo from files or try again.'),
    'camera' => tr('Nie udało się otworzyć aparatu. Możesz wczytać zdjęcie z pliku.',
        'Could not open the camera. You can open a photo from a file.'),
    'store' => tr('Nie udało się zapisać lub otworzyć projektu.', 'Could not save or open the project.'),
    'dexpiGeometry' => tr('Nie udało się odczytać układu arkusza. Wybierz plik DEXPI w formacie Proteus XML z geometrią 2D.',
        'Could not read this sheet layout. Choose a DEXPI Proteus XML file with 2D geometry.'),
    'xmlSize' => tr('Wybierz plik DEXPI XML do 16\u00a0MB.', 'Choose a DEXPI XML file up to 16\u00a0MB.'),
    'size' => tr('Wybierz obraz do 16 MB i 20 megapikseli.', 'Choose an image up to 16 MB and 20 megapixels.'),
    'pdf' => tr('Nie udało się otworzyć strony PDF. Sprawdź, czy dokument się otwiera i czy wymaga hasła.',
        'Could not open this PDF page. Check whether the document opens and whether it requires a password.'),
    'image' => tr('Nie udało się odczytać obrazu. Wybierz plik JPG lub PNG.', 'Could not read this image. Choose a JPG or PNG file.'),
    _ => tr('Nie udało się odczytać pliku. Sprawdź, czy jest dostępny na urządzeniu, i otwórz go ponownie.',
        'Could not read the file. Check that it is available on this device and open it again.'),
  };

  @override
  Widget build(BuildContext context) {
    final d = drawing, theme = Theme.of(context);
    final pipes = traces.where((t) => t.info.kind == PidKind.pipe).length;
    final marks = traces.where((t) => t.info.kind == PidKind.drawingMark).length;
    final others = traces.length - pipes - marks;
    final pendingArrows = d == null || project == null || projectOwner == null ||
            project?.origin == 'dexpi'
        ? 0
        : traces.where((p) => PidSheetArrows.region(p, d) != null).length;
    final photoStyle = OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(0, 48));
    final fileButton = FilledButton.icon(
        style: DrawingPhoto.mobile
            ? FilledButton.styleFrom(minimumSize: const Size(0, 48))
            : null,
        onPressed: busy ? null : open,
        icon: const Icon(Icons.folder_open),
        label: Text(d == null
            ? tr('Wczytaj rysunek', 'Open drawing')
            : tr('Zmień rysunek', 'Change drawing')));
    final sources = [
      fileButton,
      if (DrawingPhoto.mobile) ...[
        OutlinedButton.icon(
            key: const Key('pid-gallery'),
            style: photoStyle,
            onPressed: busy ? null : () => _pickPhoto(DrawingSource.gallery),
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(tr('Galeria', 'Gallery'))),
        OutlinedButton.icon(
            style: photoStyle,
            onPressed: busy ? null : () => _pickPhoto(DrawingSource.camera),
            icon: const Icon(Icons.photo_camera_outlined),
            label: Text(tr('Zrób zdjęcie', 'Take photo')))
      ]
    ];
    final upload = d == null && DrawingPhoto.mobile
        ? LayoutBuilder(builder: (_, box) {
            final largeText = MediaQuery.textScalerOf(context).scale(14) > 17;
            final stacked = box.maxWidth < (largeText ? 440 : 300);
            final split = box.maxWidth < (largeText ? 670 : 500);
            return Wrap(spacing: 8, runSpacing: 6, children: [
              for (var i = 0; i < sources.length; i++)
                SizedBox(
                  width: stacked || (i == 0 && split) ? box.maxWidth
                      : split ? (box.maxWidth - 8) / 2 : null,
                  child: sources[i],
                ),
            ]);
          })
        : Wrap(spacing: 8, runSpacing: 6, children: sources);
    final duplicateCodes = pidDuplicateCodes(context, recent);
    final activeCode = duplicateCodes[project?.id];
    final groups = pidComparisonGroups(context, recent, duplicateCodes);
    final comparable = groups[project?.id];
    final saved = recent.isEmpty ? null : ExpansionTile(
        key: ValueKey(('saved-drawings', d == null)),
        initiallyExpanded: d == null,
        title: Text(tr('Zapisane rysunki', 'Saved drawings')),
        leading: const Icon(Icons.history),
        children: [
          for (final item in recent.take(3))
            PidSavedDrawingTile(item: item, duplicateCode: duplicateCodes[item['id']],
                peers: groups[item['id']], onOpen: busy ? null : reopen),
          if (recent.length > 3)
            TextButton.icon(
              icon: const Icon(Icons.manage_search),
              label: Text(tr('Szukaj we wszystkich (${recent.length})', 'Search all (${recent.length})')),
              onPressed: busy ? null : () async {
                final id = await _showProjectDialog<String>(context: context,
                  builder: (_) => PidSavedDrawings(recent));
                if (id != null && mounted) await reopen(id);
              },
            ),
        ]);
    return Scaffold(
        appBar: workshopAppBar(context,title: Text(tr('Czytnik P&ID', 'P&ID reader')), actions: [IconButton(tooltip: tr('Oznaczenia P&ID','P&ID symbols'), icon: const Icon(Icons.menu_book_outlined), onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PidGuidePage())))]),
        body: SafeArea(
            child: LayoutBuilder(
                builder: (context, box) => ListView(
                    // Opening another drawing should not inherit the scroll
                    // offset of its row at the bottom of the previous sheet.
                    key: ValueKey(('pid-page', _openCount)),
                    padding: const EdgeInsets.all(16), children: [
                      Center(
                          child: ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: d == null ? 800 : 1280),
                              child:
                                  Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                if (error.isNotEmpty)
                                  Semantics(
                                    liveRegion: true,
                                    child: Padding(
                                      padding: const EdgeInsets.only(bottom: 12),
                                      child: Text(_errorMessage(), style: TextStyle(color: theme.colorScheme.error)),
                                    ),
                                  ),
                                if (busy) ...[
                                  if (progress == PidReadStage.labels)
                                    PidLabelProgress(completed: _passes,
                                        pl: context.language == AppLanguage.pl)
                                  else ...[
                                    const LinearProgressIndicator(),
                                    const SizedBox(height: 6),
                                    Text(switch (progress) {
                                      PidReadStage.image =>
                                        tr('Odczytywanie linii arkusza…', 'Reading drawing lines…'),
                                      PidReadStage.geometry => tr('Łączenie symboli z przewodami…',
                                          'Matching symbols to lines…'),
                                      PidReadStage.save =>
                                        tr('Zapisywanie arkusza…', 'Saving the drawing…'),
                                      _ => tr('Wczytywanie schematu…', 'Reading the diagram…')
                                    }),
                                  ],
                                  const SizedBox(height: 12),
                                ],
                                if (d == null) ...[
                                  Card(
                                    child: Padding(
                                      padding: EdgeInsets.all(box.maxWidth < 480 ? 18 : 28),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          if(saved==null)...[
                                            Text(tr('Co jest z czym połączone?', 'What connects to what?'), style:theme.textTheme.titleLarge),
                                            const SizedBox(height:6),
                                            Text(tr('P&ID to schemat rur, urządzeń i pomiarów. Pokazuje połączenia i kierunki przepływu. Długości do cięcia znajdziesz na izometrii.',
                                              'A P&ID shows pipes, equipment, measurements and flow directions. Use the isometric for cut lengths.')),
                                            const PidPracticeButton(),
                                            const Divider(height:18),
                                          ],
                                          upload,
                                          if (saved != null) ...[
                                            const SizedBox(height: 8),
                                            saved,
                                            const PidPracticeButton(),
                                          ],
                                          TextButton.icon(icon: const Icon(Icons.menu_book_outlined), label: Text(tr('Oznaczenia i nauka P&ID','P&ID symbols and learning')), onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PidGuidePage()))),
                                          const SizedBox(height: 12),
                                          Text(tr('Sprawdź numer, rewizję i legendę arkusza. Dotknij symbolu, by poznać jego funkcję, lub rury, by prześledzić jej przebieg.',
                                              'Check the sheet number, revision and legend. Tap a symbol to learn its purpose or a pipe to trace it.')),
                                          const SizedBox(height: 8),
                                          Text(canReadPidPdf
                                              ? tr('PDF wielostronicowy, zdjęcie JPG/PNG lub projekt DEXPI XML',
                                                  'Multipage PDF, JPG/PNG photo or DEXPI XML project')
                                              : tr('Zdjęcie JPG/PNG lub projekt DEXPI XML',
                                                  'JPG/PNG photo or DEXPI XML project'),
                                              style: theme.textTheme.bodySmall),
                                        ],
                                      ),
                                    ),
                                  ),
                                ] else ...[
                                  Row(children: [
                                    Expanded(child: Tooltip(
                                        message: tr('Zmień nazwę w historii', 'Edit title in history'),
                                        child: InkWell(
                                          key: const Key('pid-edit-title'),
                                          onTap: busy || projectOwner == null ? null : _editTitle,
                                          borderRadius: BorderRadius.circular(8),
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(minHeight: 48),
                                            child: Row(children: [
                                              Flexible(child: Text(pidDisplayName(context, name, _personalTitle),
                                                  maxLines: 2, overflow: TextOverflow.ellipsis,
                                                  style: theme.textTheme.titleMedium)),
                                              const SizedBox(width: 6),
                                              Icon(Icons.edit_outlined, size: 18,
                                                  color: theme.colorScheme.primary),
                                            ]),
                                          ),
                                        ))),
                                    if (box.maxWidth >= 800 && MediaQuery.textScalerOf(context).scale(14) <= 17)
                                      upload
                                    else ...[
                                      IconButton(
                                        tooltip: tr('Zmień rysunek', 'Change drawing'),
                                        icon: const Icon(Icons.folder_open),
                                        onPressed: busy ? null : open),
                                      if (DrawingPhoto.mobile) ...[
                                        IconButton(
                                          key: const Key('pid-gallery'),
                                          tooltip: tr('Galeria', 'Gallery'),
                                          icon: const Icon(Icons.photo_library_outlined),
                                          onPressed: busy ? null : () => _pickPhoto(DrawingSource.gallery)),
                                        IconButton(
                                          tooltip: tr('Zrób zdjęcie', 'Take photo'),
                                          icon: const Icon(Icons.photo_camera_outlined),
                                          onPressed: busy ? null : () => _pickPhoto(DrawingSource.camera)),
                                      ],
                                    ],
                                  ]),
                                  if (activeCode != null &&
                                      _personalTitle != null &&
                                      _personalTitle != name)
                                    PidSourceName(name),
                                  if (activeCode != null)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: Text(comparable == null
                                            ? tr('#$activeCode · Sprawdź rewizję na rysunku. Inny arkusz ma tę samą nazwę.',
                                                '#$activeCode · Check the revision on the drawing. Another sheet has the same title.')
                                            : tr('#$activeCode · Sprawdź rewizję na rysunku.',
                                                '#$activeCode · Check the revision on the drawing.'),
                                        style: theme.textTheme.bodyMedium?.copyWith(
                                            color: theme.colorScheme.primary, fontWeight: FontWeight.w600))),
                                  Wrap(spacing: 8, runSpacing: 6, children: [
                                        if (comparable != null)
                                          OutlinedButton.icon(
                                            key: const Key('pid-active-compare'),
                                            icon: const Icon(Icons.compare_outlined),
                                            label: Text(tr('Porównaj zdjęcia (${comparable.length})',
                                                'Compare photos (${comparable.length})')),
                                            onPressed: busy ? null : () async {
                                              final current = project!.id;
                                              final id = await comparePidSources(context, comparable, current);
                                              if (!mounted || !widget.session.isCurrent || project?.id != current) return;
                                              if (id != null && id != current) await reopen(id);
                                            },
                                          ),
                                        if (pendingArrows > 0)
                                          OutlinedButton.icon(
                                            key: const Key('pid-sheet-arrows'),
                                            icon: const Icon(Icons.compare_arrows),
                                            label: Text(tr('Sprawdź strzałki · $pendingArrows',
                                                'Check arrows · $pendingArrows')),
                                            onPressed: busy ? null : _reviewSheetArrows,
                                          ),
                                        if (registerSourceId==project?.id && registerSourceId!=null && projectOwner!=null)
                                          OutlinedButton.icon(onPressed:busy?null:()=>viewXmlFile(registerSourceId!,projectOwner!),
                                              icon:const Icon(Icons.list_alt),label:Text(tr('Wykaz projektu','Project register'))),
                                      ]),
                                  if (project case final p? when p.retainedArrows > 0)
                                    _retainedDirections(p),
                                  PidPhotoReader(key: ValueKey(('photo-reader',project?.id)),drawing:d,notes:project?.notes??const [],parts:traces,onPart:inspectPart,
                                      turns: turns, onTurnLeft: _turnLeft, turnEnabled: !busy && !_turning,
                                      onReadLabels: project?.canReadLabels == true ? _readLabels : null,
                                      readingLabels: _readingLabels, labelHint: _labelHint,
                                      revealOnOpen: activeCode == null && pendingArrows == 0 && (project?.retainedArrows ?? 0) == 0 && error.isEmpty,
                                      work:projectOwner == null || project == null ? null :
                                          PidWorkLog.forProject(project!, projectOwner!),
                                      onTrace:busy || project?.origin=='dexpi' ? null : tracePhotoPipe,
                                      onDirection: busy || projectOwner == null || project == null ||
                                          project?.origin == 'dexpi' ? null : _reviewDirection,
                                      onVerifyPipe: busy || projectOwner == null || project == null ||
                                          project?.origin == 'dexpi' ? null : verifyPipe,
                                      onNote:openDrawingNote,onUnknown:inspectUnmodeled),
                                  Wrap(spacing: 8, children: [
                                    if (traces.isNotEmpty)
                                      TextButton.icon(
                                          icon: const Icon(Icons.list_alt),
                                          label: Text(tr('Lista elementów', 'Item list')),
                                          onPressed: busy ? null : choosePart),
                                    if (projectOwner case final owner?)
                                      PidDetailPhoto.legend(
                                          key: ValueKey(('legend', owner.key, project!.id)),
                                          projectId: project!.id,
                                          owner: owner),
                                  ]),
                                  ExpansionTile(key:ValueKey(('analysis-views',project?.id)),
                                    title:Text(tr('Edycja i widoki pomocnicze','Editing and reference views')),children:[
                                  Wrap(
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      spacing: 10,
                                      children: [
                                        Text(tr('Branża instalacji', 'Plant industry')),
                                        DropdownButton<PidIndustry>(
                                            value: industry,
                                            onChanged: savingIndustry ? null : changeIndustry,
                                            items: [
                                              for (final item in PidIndustry.values)
                                                DropdownMenuItem(
                                                    value: item, child: Text(tr(item.pl, item.en)))
                                            ]),
                                      ]),
                                  if (box.maxWidth >= 900)
                                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Expanded(child: panel(d, isModel: false, titled: true)),
                                      const SizedBox(width: 20),
                                      Expanded(child: panel(d, isModel: true, titled: true)),
                                    ])
                                  else ...[
                                    Align(
                                        alignment: Alignment.centerLeft,
                                        child: SegmentedButton<bool>(
                                          segments: [
                                            ButtonSegment(
                                                value: false,
                                                icon: const Icon(Icons.image_outlined),
                                                label: Text(tr('Rysunek', 'Drawing'))),
                                            ButtonSegment(
                                                value: true,
                                                enabled: traces.isNotEmpty,
                                                icon: const Icon(Icons.view_in_ar_outlined),
                                                label: const Text('3D'))
                                          ],
                                          selected: {model && traces.isNotEmpty},
                                          onSelectionChanged: (v) => setState(() {
                                            model = v.single;
                                            start = null;
                                            mode = _EditMode.inspect;
                                          }),
                                        )),
                                    const SizedBox(height: 12),
                                    panel(d, isModel: model && traces.isNotEmpty, titled: false),
                                  ],
                                  const SizedBox(height: 12),
                                  Text(
                                      tr('Na schemacie: ${traces.length} · odcinki rur: $pipes · inne elementy: $others · znaczniki na schemacie: $marks',
                                          'On drawing: ${traces.length} · pipe sections: $pipes · other elements: $others · drawing markers: $marks'),
                                      style: theme.textTheme.titleSmall),
                                  if (project?.coverage case final report?
                                      when report.unplaced + report.artworkSkipped > 0)
                                    Text(tr(
                                        'Brak pozycji lub geometrii · ${report.unplaced}. Pominięte elementy graficzne XML · ${report.artworkSkipped}.',
                                        'Missing position or geometry · ${report.unplaced}. Omitted XML graphics · ${report.artworkSkipped}.')),
                                  if (traces.any((p) => p.info.kind == PidKind.drawingMark))
                                    Text(tr(
                                        'Bursztynowy romb oznacza symbol do sprawdzenia. Dotknij go, aby obejrzeć oryginał.',
                                        'An amber diamond marks an item to review. Tap it to see the original symbol.')),
                                  details(),
                                  if (project?.origin != 'dexpi' &&
                                      traces.any((p) =>
                                          p.info.kind == PidKind.drawingMark ||
                                          p.info.source == PidSource.candidate))
                                    Padding(
                                        padding: const EdgeInsets.only(top: 8),
                                        child: Text(tr(
                                            'Jeśli oznaczenie jest rozmyte, dodaj ostre zdjęcie tego fragmentu. Porównasz je z oryginałem na karcie części.',
                                            'If a tag is blurry, add a clear close-up. You can compare it with the original on the part card.'))),
                                  ]),
                                  Wrap(spacing: 8, children: [
                                    if(project?.origin!='dexpi' && projectOwner!=null)
                                      TextButton.icon(key:const ValueKey('recognize-area'),onPressed:busy?null:readMoreParts,
                                          icon:const Icon(Icons.document_scanner_outlined),
                                          label:Text(tr('Odczytaj części we fragmencie','Read parts in an area'))),
                                    if (projectOwner case final owner?
                                        when project?.origin != 'dexpi')
                                      PidMatchPhotos(
                                          key: ValueKey(project!.id),
                                          projectId: project!.id,
                                          owner: owner,
                                          drawing:drawing!,
                                          onAdded:(before,added){
                                            if(!identical(traces,before) || !owner.isCurrent)return;
                                            loadingProject=true;
                                            setState((){
                                              traces=[...before,...added];selected=added.first;model=true;overlay=true;routeFilter=null;
                                              history.clear();
                                            });
                                            loadingProject=false;
                                          },
                                          parts: traces),
                                    TextButton.icon(
                                        onPressed: busy ? null : attachPipeData,
                                        icon: const Icon(Icons.attach_file),
                                        label: Text(tr('Uzupełnij dane z DEXPI',
                                            'Add engineering data from DEXPI'))),
                                  ]),
                                  if (projectOwner case final owner?
                                      when project?.origin != 'dexpi')
                                    PidSourceRegions(
                                        key: ValueKey(('source-regions', owner.key, project!.id)),
                                        id: project!.id,
                                        drawing: d,
                                        owner: owner,
                                        preview: (area, bounds) => sourceCrop(area,
                                            height: bounds.maxHeight,
                                            width: bounds.maxWidth,
                                            paddingTop: 0,
                                            alignment: Alignment.center)),
                                  if (projectOwner case final owner?)
                                    PidSchedulePanel(
                                        key: ValueKey(('schedule', owner.key, project!.id)),
                                        project: project!,
                                        owner: owner,
                                        rows: scheduleRows,
                                        modelTags: {
                                          for (final t in traces)
                                            if (t.info.kind != PidKind.drawingMark &&
                                                t.info.tag.isNotEmpty)
                                              PidScheduleRow.key(t.info.tag),
                                          for (final t in traces)
                                            if (t.info.kind == PidKind.pipe &&
                                                t.info.route.isNotEmpty)
                                              PidScheduleRow.key(t.info.route),
                                        },
                                        tags: {
                                          for (final t in traces)
                                            if (t.info.tag.isNotEmpty)
                                              PidScheduleRow.key(t.info.tag),
                                          for (final t in traces)
                                            if (t.info.kind == PidKind.pipe &&
                                                t.info.route.isNotEmpty)
                                              PidScheduleRow.key(t.info.route),
                                          for (final n in project!.notes) PidScheduleRow.key(n.text)
                                        },
                                        onSaved: refreshScheduleModel,
                                        onOpen: openScheduleTag),
                                  notesPanel(),
                                  if (traces.isEmpty)
                                    Text(tr(
                                        'Dotknij nieodczytanego miejsca na zdjęciu, aby oznaczyć je ręcznie.',
                                        'Tap an unreadable area on the photo to mark it manually.')),
                                ],
                                Wrap(spacing: 8, children: [
                                  if (project != null)
                                    TextButton.icon(
                                      key: const Key('pid-backup-save'),
                                      icon: const Icon(Icons.folder_zip_outlined),
                                      label: Text(tr('Kopia arkusza', 'Sheet backup')),
                                      onPressed: busy || _backupPending ? null : () => _sheetBackup(restore: false),
                                    ),
                                  TextButton.icon(
                                    key: const Key('pid-backup-read'),
                                    icon: const Icon(Icons.restore),
                                    label: Text(tr('Przywróć arkusz z ZIP', 'Restore sheet from ZIP')),
                                    onPressed: busy || _backupPending ? null : () => _sheetBackup(restore: true),
                                  ),
                                ]),
                                if (d != null && saved != null) saved,
                                if (d != null && model) ...[
                                  const SizedBox(height: 16),
                                  const Divider(),
                                  const SizedBox(height: 6),
                                  Text(
                                    tr('Model poglądowy bez skali montażowej. Położenie na schemacie nie określa rzeczywistych wysokości ani długości rur.',
                                        'Schematic model. Drawing positions do not specify physical elevations or pipe lengths.'),
                                    style: theme.textTheme.bodySmall),
                                ],
                              ])))
                    ]))));
  }
}
