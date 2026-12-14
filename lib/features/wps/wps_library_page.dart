// Biblioteka WPS spawacza: lista, wyszukiwanie, import / eksport JSON jednej
// WPS (wymiana w brygadzie przez komunikator albo plik).
//
// To są WPS spawacza — wpisane z dokumentów jego zakładu. Nie mylić
// z zakładką „Startowe" w parametrach rur (dane dostarczone z aplikacją,
// nie WPS zakładu).

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../../widgets/empty_state.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import '../../services/share_workshop_file.dart';
import 'package:uuid/uuid.dart';

import '../../database/wps_dao.dart';
import '../../domain/qualification/weld_process.dart';
import '../../domain/welding/heat_input.dart';
import '../../domain/wps/wps_record.dart';
import '../../i18n/app_language.dart';
import '../../services/welder_identity.dart';
import '../../services/welder_qualification_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/help_button.dart';
import '../qualification/form_bits.dart';
import 'wps_edit_page.dart';
import 'wps_revision_dialog.dart';
import '../../widgets/local_record_scope.dart';
import '../../widgets/account_session_popup.dart';
import '../../widgets/workspace_body.dart';

/// v33: biblioteka należy do konta — po zmianie konta lista startuje od nowa.
class WpsLibraryPage extends StatelessWidget {
  const WpsLibraryPage({super.key});

  @override
  Widget build(BuildContext context) =>
      LocalRecordScope(builder: (_, session) => _WpsLibrary(session: session));
}

class _WpsLibrary extends StatefulWidget {
  final LocalRecordSession session;
  const _WpsLibrary({required this.session});

  @override
  State<_WpsLibrary> createState() => _WpsLibraryPageState();
}

class _WpsLibraryPageState extends State<_WpsLibrary> {
  late final _dao = WpsDao(captureOwner: widget.session.captureOwner);
  final _search = TextEditingController();
  List<WpsRecord> _all = const [];
  bool _loading = true;
  bool _failed = false;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted || !widget.session.isCurrent) return;
    if (!_loading) setState(() => _loading = true);
    List<WpsRecord> all = const [];
    var failed = false;
    try {
      all = await _dao.listAll();
    } catch (_) {
      failed = true;
    }
    if (!mounted || !widget.session.isCurrent) return;
    setState(() {
      _all = all;
      _failed = failed;
      _loading = false;
    });
  }

  void _snack(String pl, String en) {
    if (!mounted || !widget.session.isCurrent) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(context.tr(pl: pl, en: en))));
  }

  Future<void> _openEditor([WpsRecord? wps]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WpsEditPage(wps: wps, originSession: widget.session)),
    );
    if (saved == true) await _load();
  }

  // ─── Import ───────────────────────────────────────────────────────────────

  Future<void> _startImport(String source) async {
    if (_importing || !mounted || !widget.session.isCurrent) return;
    setState(() => _importing = true);
    try {
      if (source == 'file') {
        await _importFromFile();
      } else {
        await _importFromClipboard();
      }
    } catch (_) {
      _snack('Nie udało się wczytać WPS. Sprawdź dostęp do pliku lub schowka.',
          'Could not import the WPS. Check file or clipboard access.');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _importFromFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json', 'txt'],
      withData: kIsWeb,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    String text;
    try {
      if (file.bytes != null) {
        // Bajty z pickera to UTF-8 — dekodujemy porządnie (polskie znaki).
        text = utf8.decode(file.bytes!);
      } else if (file.path != null) {
        text = await File(file.path!).readAsString();
      } else {
        _snack('Nie udało się odczytać pliku.', 'Could not read the file.');
        return;
      }
    } catch (_) {
      _snack('Nie udało się odczytać pliku.', 'Could not read the file.');
      return;
    }
    await _importText(text);
  }

  Future<void> _importFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      _snack('Schowek jest pusty.', 'The clipboard is empty.');
      return;
    }
    await _importText(text);
  }

  Future<void> _importText(String text) async {
    if (!mounted || !widget.session.isCurrent) return;
    WpsRecord incoming;
    try {
      incoming = decodeWpsJson(text);
    } on WpsFormatException catch (e) {
      _snack(e.messagePl, e.messageEn);
      return;
    }
    final List<WpsRecord> matches;
    try {
      matches = await _dao.duplicatesOf(incoming.wpsNo, incoming.revision);
    } catch (_) {
      _snack('Nie udało się sprawdzić numeru WPS. Spróbuj ponownie.',
          'Could not check the WPS number. Please try again.');
      return;
    }
    if (!mounted || !widget.session.isCurrent) return;
    if (matches.any((w) => w.sameContentAs(incoming))) {
      _search.text = incoming.wpsNo.trim();
      _snack('${incoming.displayName} jest już zapisana bez zmian.',
          '${incoming.displayName} is already up to date.');
      await _load();
      return;
    }
    var record = incoming.withIdentity(
        id: const Uuid().v4(), now: DateTime.now().millisecondsSinceEpoch);
    if (matches.isNotEmpty) {
      final existing = matches.length == 1 ? matches.single : null;
      final choice = await showOwnerBoundDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
          title: Text(incoming.displayName,
              style: Theme.of(ctx).textTheme.titleLarge),
          content: SizedBox(
            width: 440,
            child: existing == null
                ? Text(ctx.tr(
                    pl: 'Kilka dokumentów ma ten numer i rewizję. Aby nie zastąpić niewłaściwego wpisu, sprawdź oznaczenie w dokumentacji.',
                    en: 'Several documents have this number and revision. Check the revision before saving a separate entry.'))
                : _WpsChanges(saved: existing, incoming: incoming),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.tr(pl: 'Anuluj', en: 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'revision'),
              child: Text(ctx.tr(pl: 'Nowa rewizja', en: 'New revision')),
            ),
            if (existing != null)
              FilledButton(
                onPressed: () => Navigator.pop(ctx, 'replace'),
                child: Text(ctx.tr(pl: 'Zastąp', en: 'Replace')),
              ),
          ],
        ),
      );
      if (choice == null || !mounted || !widget.session.isCurrent) return;
      if (choice == 'replace' && existing != null) {
        record = WpsRecord.fromRow({
          ...incoming.toRow(),
          'id': existing.id,
          'attachment_path': existing.attachmentPath,
          'created_at': existing.createdAt,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        });
      } else {
        final all = await _dao.listAll();
        if (!mounted || !widget.session.isCurrent) return;
        final revision = await askWpsRevision(context, incoming.revision,
            used: all, number: incoming.wpsNo, suggest: false);
        if (revision == null || !mounted || !widget.session.isCurrent) return;
        record = WpsRecord.fromRow({...record.toRow(), 'revision': revision});
      }
    }
    try {
      await _dao.upsert(record,
          by: WelderIdentityService.instance.current?.stamp ?? '');
    } catch (_) {
      _snack('Nie udało się zapisać WPS.', 'Could not save the WPS.');
      return;
    }
    if (!mounted || !widget.session.isCurrent) return;
    _search.text = record.wpsNo.trim();
    _snack('Zaimportowano ${record.displayName}.',
        'Imported ${record.displayName}.');
    await _load();
  }

  // ─── Eksport ──────────────────────────────────────────────────────────────

  Future<void> _share(WpsRecord wps) async {
    if (kIsWeb) return _copyJson(wps);
    try {
      final json = encodeWpsJson(wps, exportedAt: DateTime.now());
      final dir = await createWorkshopShareDirectory('wps_');
      if (!mounted || !widget.session.isCurrent) return;
      final file = File(p.join(dir.path, wpsExportFileName(wps)));
      await file.writeAsString(json, flush: true);
      await shareWorkshopFile(
        XFile(file.path, mimeType: 'application/json'),
        canDeliver: () => mounted && widget.session.isCurrent,
        subject: 'WPS ${wps.displayName}',
      );
    } catch (_) {
      _snack('Nie udało się udostępnić pliku.', 'Could not share the file.');
    }
  }

  Future<void> _copyJson(WpsRecord wps) async {
    if (!mounted || !widget.session.isCurrent) return;
    try {
      await Clipboard.setData(
          ClipboardData(text: encodeWpsJson(wps, exportedAt: DateTime.now())));
      _snack('Skopiowano JSON WPS.', 'WPS JSON copied.');
    } catch (_) {
      _snack('Nie udało się skopiować WPS.', 'Could not copy the WPS.');
    }
  }

  Future<void> _openAttachment(WpsRecord wps) async {
    final path = wps.attachmentPath;
    if (path == null || kIsWeb) return;
    if (!await File(path).exists()) {
      _snack('Plik WPS nie istnieje na tym telefonie.',
          'The WPS file is not on this phone.');
      return;
    }
    try {
      await shareWorkshopFile(XFile(path), canDeliver: () => mounted && widget.session.isCurrent, subject: 'WPS ${wps.displayName}');
    } catch (_) {
      _snack('Nie udało się otworzyć pliku.', 'Could not open the file.');
    }
  }

  Future<void> _delete(WpsRecord wps) async {
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
          scrollable: true,
        title: Text(context.tr(pl: 'Usunąć WPS?', en: 'Delete the WPS?')),
        content: Text(context.tr(
          pl: '${wps.displayName} zniknie z biblioteki. Spoiny w dzienniku, '
              'które ją wskazują, zachowają numer.',
          en: '${wps.displayName} will be removed from the library. Journal '
              'welds that refer to it keep the number.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kFail),
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(context.tr(pl: 'Usuń', en: 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || !widget.session.isCurrent) return;
    try {
      await _dao.delete(wps.id);
    } catch (_) {
      _snack('Nie udało się usunąć WPS.', 'Could not delete the WPS.');
      return;
    }
    // Nowa rewizja może dzielić plik ze starą — nie kasujemy cudzego.
    final shared = _all.any(
        (w) => w.id != wps.id && w.attachmentPath == wps.attachmentPath);
    if (!shared) {
      await WelderQualificationService.instance
          .deleteOwnedFile(wps.attachmentPath);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final visible = filterWpsRecords(_all, _search.text);
    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(context.tr(pl: 'Biblioteka WPS', en: 'WPS library')),
        actions: [
          HelpButton(help: kHelpWpsLibrary),
          PopupMenuButton<String>(
            tooltip: context.tr(pl: 'Import', en: 'Import'),
            icon: const Icon(Icons.download_outlined),
            enabled: !_importing && !_loading,
            onSelected: _startImport,
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'file',
                child: Text(context.tr(
                    pl: 'Importuj z pliku JSON', en: 'Import from JSON file')),
              ),
              PopupMenuItem(
                value: 'clipboard',
                child: Text(context.tr(
                    pl: 'Wklej JSON ze schowka',
                    en: 'Paste JSON from clipboard')),
              ),
            ],
          ),
        ],
      ),
      body: WorkspaceBody(child: _loading
          ? const Center(child: CircularProgressIndicator(color: kArc))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                if (_failed)
                  EmptyState(
                    icon: Icons.storage_outlined,
                    title: context.tr(pl: 'Nie udało się odczytać biblioteki WPS', en: 'Could not load the WPS library'),
                    actionLabel: context.tr(pl: 'Ponów odczyt', en: 'Retry loading'),
                    actionIcon: Icons.refresh,
                    onAction: _load,
                  ),
                if (_all.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _search,
                            textInputAction: TextInputAction.search,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _search.text.isEmpty ? null : IconButton(
                                tooltip: context.tr(pl: 'Wyczyść wyszukiwanie', en: 'Clear search'),
                                icon: const Icon(Icons.close),
                                onPressed: _search.clear,
                              ),
                              hintText: context.tr(
                                  pl: 'Szukaj WPS', en: 'Search WPSs'),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          tooltip: context.tr(pl: 'Dodaj WPS', en: 'Add WPS'),
                          onPressed: () => _openEditor(),
                          icon: const Icon(Icons.add),
                        ),
                      ],
                    ),
                  ),
                if (_all.isEmpty && !_failed)
                  EmptyState(
                    icon: Icons.menu_book_outlined,
                    title: context.tr(pl: 'Biblioteka jest pusta', en: 'The library is empty'),
                    actionLabel: context.tr(pl: 'Dodaj WPS', en: 'Add WPS'),
                    onAction: () => _openEditor(),
                    subtitle: context.tr(
                      pl: 'Dodaj instrukcję zakładową lub wczytaj otrzymany plik przyciskiem Import.',
                      en: 'Add a company procedure or use Import to open a shared file.',
                    ),
                  )
                else if (visible.isEmpty && !_failed)
                  EmptyState(
                    icon: Icons.search_off_outlined,
                    title: context.tr(pl: 'Brak pasujących WPS', en: 'No matching WPS'),
                    actionLabel: context.tr(pl: 'Wyczyść wyszukiwanie', en: 'Clear search'),
                    actionIcon: Icons.clear,
                    onAction: _search.clear,
                  ),
                for (final w in visible)
                  _WpsCard(
                    key: ValueKey('wps-${w.id}'),
                    wps: w,
                    onEdit: () => _openEditor(w),
                    onShare: () => _share(w),
                    onCopy: () => _copyJson(w),
                    onDelete: () => _delete(w),
                    onOpenFile: w.attachmentPath == null || kIsWeb
                        ? null
                        : () => _openAttachment(w),
                  ),
              ],
            )),
    );
  }
}

class _WpsChanges extends StatelessWidget {
  final WpsRecord saved;
  final WpsRecord incoming;
  const _WpsChanges({required this.saved, required this.incoming});

  static const _fields = {
    'wps_no': ('Numer WPS', 'WPS number'),
    'revision': ('Rewizja', 'Revision'),
    'doc_status': ('Status', 'Status'),
    'standard': ('Norma', 'Standard'),
    'pqr_ref': ('WPQR/PQR', 'WPQR/PQR'),
    'processes': ('Procesy', 'Processes'),
    'material_group': ('Grupa materiałowa', 'Material group'),
    'thickness_min_mm': ('Grubość min. (mm)', 'Min. thickness (mm)'),
    'thickness_max_mm': ('Grubość maks. (mm)', 'Max. thickness (mm)'),
    'diameter_min_mm': ('Średnica min. (mm)', 'Min. diameter (mm)'),
    'diameter_max_mm': ('Średnica maks. (mm)', 'Max. diameter (mm)'),
    'positions': ('Pozycje', 'Positions'),
    'joint_kinds': ('Rodzaje spoin', 'Joint types'),
    'filler': ('Spoiwo', 'Filler'),
    'shielding_gas': ('Gaz osłonowy', 'Shielding gas'),
    'backing_gas': ('Gaz formujący', 'Backing gas'),
    'preheat_min_c': ('Podgrzewanie min. (°C)', 'Min. preheat (°C)'),
    'interpass_max_c': ('Międzyściegowa maks. (°C)', 'Max. interpass (°C)'),
    'heat_input_min_kj_mm': ('Energia min. (kJ/mm)', 'Min. energy (kJ/mm)'),
    'heat_input_max_kj_mm': ('Energia maks. (kJ/mm)', 'Max. energy (kJ/mm)'),
    'heat_input_method': ('Metoda obliczeń', 'Calculation method'),
    'pwht': ('PWHT', 'PWHT'),
    'notes': ('Uwagi', 'Notes'),
  };

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final old = saved.contentRow();
    final next = incoming.contentRow();
    final changed = next.keys.where((key) => old[key] != next[key]);
    String show(String key, Object? value) {
      if (value == null || value == '') return '—';
      if (key == 'doc_status') {
        final status = WpsDocStatus.fromCode(value.toString());
        return en ? status.labelEn : status.labelPl;
      }
      if (key == 'standard') {
        final standard = WpsStandard.fromCode(value.toString());
        return en ? standard.labelEn : standard.labelPl;
      }
      if (value is num && !en) return value.toString().replaceAll('.', ',');
      return value.toString();
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(context.tr(pl: 'Zmiany w dokumencie', en: 'Document changes'),
          style: Theme.of(context).textTheme.titleSmall),
      for (final key in changed)
        Container(
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: kArc.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text((en ? _fields[key]?.$2 : _fields[key]?.$1) ?? key,
                style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Wrap(spacing: 20, runSpacing: 8, children: [
              for (final (label, row) in [
                (en ? 'Saved' : 'Zapisano', old),
                (en ? 'Incoming' : 'Import', next),
              ])
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 80),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(label, style: const TextStyle(fontSize: 12, color: kTextSec)),
                    Text(show(key, row[key]), style: TextStyle(
                        color: row == next ? kArc : kText,
                        fontWeight: row == next ? FontWeight.w700 : FontWeight.w400)),
                  ]),
                ),
            ]),
          ]),
        ),
      const SizedBox(height: 12),
      Text(context.tr(
          pl: 'Po zastąpieniu poprzednia treść pozostanie w historii wersji.',
          en: 'Replacing keeps the previous content in version history.')),
    ]);
  }
}

class _WpsCard extends StatelessWidget {
  final WpsRecord wps;
  final VoidCallback onEdit;
  final VoidCallback onShare;
  final VoidCallback onCopy;
  final VoidCallback onDelete;
  final VoidCallback? onOpenFile;

  const _WpsCard({
    super.key,
    required this.wps,
    required this.onEdit,
    required this.onShare,
    required this.onCopy,
    required this.onDelete,
    required this.onOpenFile,
  });

  @override
  Widget build(BuildContext context) {
    final english = context.language == AppLanguage.en;
    final w = wps;
    final method = w.heatInputMethod == HeatInputStandard.en1011
        ? 'EN 1011-1 (k)'
        : 'ASME IX';
    final lines = <String>[
      [
        english ? w.standard.labelEn : w.standard.labelPl,
        if (w.docStatus != WpsDocStatus.unknown)
          english ? w.docStatus.labelEn : w.docStatus.labelPl,
        if (w.pqrRef.trim().isNotEmpty)
          context.tr(
              pl: 'WPQR/PQR ${w.pqrRef.trim()}',
              en: 'WPQR/PQR ${w.pqrRef.trim()}'),
      ].join(' · '),
      [
        if (w.processes.trim().isNotEmpty) w.processes.trim(),
        if (w.materialGroup.trim().isNotEmpty)
          context.tr(
              pl: 'grupa ${w.materialGroup.trim()}',
              en: 'group ${w.materialGroup.trim()}'),
        if (w.thicknessMinMm != null || w.thicknessMaxMm != null)
          't ${describeRange(w.thicknessMinMm, w.thicknessMaxMm, 'mm')}',
        if (w.diameterMinMm != null || w.diameterMaxMm != null)
          'D ${describeRange(w.diameterMinMm, w.diameterMaxMm, 'mm')}',
        if (w.positions.trim().isNotEmpty) w.positions.trim(),
        if (w.jointKinds.isNotEmpty) encodeJointKinds(w.jointKinds),
      ].join(' · '),
      [
        if (w.filler.trim().isNotEmpty) w.filler.trim(),
        if (w.shieldingGas.trim().isNotEmpty)
          context.tr(
              pl: 'osłona ${w.shieldingGas.trim()}',
              en: 'shield ${w.shieldingGas.trim()}'),
        if (w.backingGas.trim().isNotEmpty)
          context.tr(
              pl: 'formowanie ${w.backingGas.trim()}',
              en: 'backing ${w.backingGas.trim()}'),
      ].join(' · '),
      [
        if (w.preheatMinC != null)
          context.tr(
              pl: 'podgrzewanie ≥ ${formatDecimalField(w.preheatMinC)} °C',
              en: 'preheat ≥ ${formatDecimalField(w.preheatMinC)} °C'),
        if (w.interpassMaxC != null)
          context.tr(
              pl: 'międzyściegowa ≤ ${formatDecimalField(w.interpassMaxC)} °C',
              en: 'interpass ≤ ${formatDecimalField(w.interpassMaxC)} °C'),
        if (w.heatInputMinKjMm != null || w.heatInputMaxKjMm != null)
          'Q ${describeRange(w.heatInputMinKjMm, w.heatInputMaxKjMm, 'kJ/mm')} ($method)',
        if (w.pwht.trim().isNotEmpty) 'PWHT: ${w.pwht.trim()}',
      ].join(' · '),
    ].where((l) => l.trim().isNotEmpty).toList();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 4),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.description_outlined, color: kArc, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(w.displayName,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              IconButton(
                tooltip: context.tr(pl: 'Usuń', en: 'Delete'),
                icon: const Icon(Icons.delete_outline, size: 20),
                onPressed: onDelete,
              ),
            ],
          ),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 8),
              child: Text(l,
                  style: const TextStyle(fontSize: 12.5, color: kTextSec)),
            ),
          Wrap(
            spacing: 2,
            children: [
              TextButton.icon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: Text(context.tr(pl: 'Edytuj', en: 'Edit')),
              ),
              TextButton.icon(
                onPressed: onShare,
                icon: const Icon(Icons.share_outlined, size: 18),
                label: Text(context.tr(pl: 'Udostępnij', en: 'Share')),
              ),
              TextButton.icon(
                onPressed: onCopy,
                icon: const Icon(Icons.copy_outlined, size: 18),
                label: Text(context.tr(pl: 'Kopiuj JSON', en: 'Copy JSON')),
              ),
              if (onOpenFile != null)
                TextButton.icon(
                  onPressed: onOpenFile,
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: Text(context.tr(pl: 'Plik WPS', en: 'WPS file')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
