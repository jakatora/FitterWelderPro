import '../widgets/account_session_popup.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/iso_reference_photo.dart';
import '../widgets/scan_photo_comparison.dart';
import '../widgets/drawing_photo.dart';
import '../widgets/workshop_app_bar.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../config/feature_flags.dart';
import '../database/iso_scan_dao.dart';
import '../i18n/app_language.dart';
import '../services/heat_photo_storage.dart';
import '../services/iso_scanner_ai.dart';
import '../theme/app_theme.dart' show kTextMut;
import '../utils/haptic.dart';
import '../utils/decimal_input_text.dart';
import '../utils/decimal_parse.dart';
import '../widgets/premium_gate.dart';
import '../widgets/scan_consent_gate.dart';
import 'scan_review_screen.dart';
import 'local_iso_dimensions_screen.dart';
import 'iso_scan_archive.dart';
import '../domain/iso3d/scan_pipe_scene.dart';
import 'iso3d_preview_screen.dart';

String scanRecognitionMessage(AppLanguage language, int segments, int components,
    {int? tookMs}) {
  final String message;
  if (language == AppLanguage.pl) {
    final segmentWord = Intl.pluralLogic(segments, locale: 'pl',
        one: 'odcinek', few: 'odcinki', many: 'odcinków', other: 'odcinków');
    final componentWord = Intl.pluralLogic(components, locale: 'pl',
        one: 'element', few: 'elementy', many: 'elementów', other: 'elementów');
    message = 'AI rozpoznała $segments $segmentWord i $components $componentWord';
  } else {
    final segmentWord = segments == 1 ? 'segment' : 'segments';
    final componentWord = components == 1 ? 'component' : 'components';
    message = 'AI found $segments $segmentWord and $components $componentWord';
  }
  if (tookMs == null) return '$message.';
  final seconds = NumberFormat('0.0', language.name).format(tookMs / 1000);
  return '$message ($seconds s).';
}

const _kCard   = Color(0xFFFFFFFF);
const _kBorder = Color(0xFFD8E3DD);
const _kOrange = Color(0xFF09695E);
const _kBlue   = Color(0xFF316781);
const _kRed    = Color(0xFFA63535);
const _kSec    = Color(0xFF41594F);
const _kMuted  = kTextMut; // token motywu (kontrast ≥ 4,5:1)

// ═══════════════════════════════════════════════════════════════════════════
// ISO SCANNER — read a piping isometric from a phone photo / scan and turn
// it into a cut list.
//
// The fitter loads a photo of the iso, pans / zooms it on the top half of
// the screen, and sends it to the AI. What comes back is listed as READ —
// dimensions as printed (ISO), never as cut lengths. The cut list is made on
// the review screen (ScanReviewScreen → ProjectDao/SegmentDao) by the one
// engine, with take-outs, root gap and blocks on uncertain values.
//
// Until 2026-09 this screen kept its own list with its own "CUT" = ISO minus
// typed deducts: a 1200 elbow–elbow run showed and copied "CUT 1200" while
// the review said 892. That second formula is gone. Every reading is stored
// on the phone (iso_scans, schema v24) and reopens without a second scan.
//
// This is the ONLY screen in the app that needs a connection: the scan is a
// Claude Vision call on the Railway backend. Everything else — calculators,
// cut lists, journals — works with the phone in flight mode, so the screen
// says so out loud instead of letting a failed scan read as a broken app.
// ═══════════════════════════════════════════════════════════════════════════

/// Per-install daily scan budget.
///
/// Every scan is a paid Vision call. The backend (version of 2026-09-24)
/// enforces its own per-device and per-IP daily limits and a monthly budget
/// (see [kAiScannerEnabled]); this counter is the phone-side fuse on top of
/// them, kept in the fitter's own SharedPreferences and shown to him
/// ("Pozostało dziś: N") before he spends a scan.
/// Kept deliberately dumb: a day string plus a counter. It rolls over on the
/// local calendar day, which is the "resets at midnight" the UI promises.
class _ScanBudget {
  static const String _kDayKey = 'iso_scan_day_v1';
  static const String _kCountKey = 'iso_scan_count_v1';

  static String _today() {
    final now = DateTime.now();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }

  /// Scans already spent today. A storage failure returns 0 — a fitter who
  /// paid for Premium must not be locked out because SharedPreferences
  /// hiccuped; the paywall is still in front of him.
  static Future<int> usedToday() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_kDayKey) != _today()) return 0;
      return prefs.getInt(_kCountKey) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  static Future<int> remainingToday() async =>
      (kAiScanDailyLimitPerDevice - await usedToday()).clamp(0, 1 << 30);

  /// Marks today's budget as spent — the server said its daily limit for this
  /// install or network is used up, so the counter must not promise more.
  static Future<void> exhaust() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kDayKey, _today());
      await prefs.setInt(_kCountKey, kAiScanDailyLimitPerDevice);
    } catch (_) {}
  }

  /// Books one scan. Called when a request actually reached the model, i.e.
  /// when the money was (or may have been) spent — never for a request that
  /// died on the device or was refused before it got there.
  static Future<void> record() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final today = _today();
      final used = prefs.getString(_kDayKey) == today
          ? (prefs.getInt(_kCountKey) ?? 0)
          : 0;
      await prefs.setString(_kDayKey, today);
      await prefs.setInt(_kCountKey, used + 1);
    } catch (_) {
      // Losing one tick of the counter is not worth failing a scan the
      // fitter already paid for.
    }
  }
}

class IsoScannerScreen extends StatelessWidget {
  /// Scan result to start from.
  ///
  /// Production leaves this null and gets its result from a reading or the archive.
  /// A widget test injects one so the path from a finished scan to the review
  /// screen can be walked without spending a Vision call.
  @visibleForTesting
  final AiScanResult? initialScan;

  const IsoScannerScreen({super.key, this.initialScan});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _IsoScannerBody(initialScan: initialScan, session: session),
      );
}

class _IsoScannerBody extends StatefulWidget {
  const _IsoScannerBody({required this.session, this.initialScan});
  final LocalRecordSession session;
  final AiScanResult? initialScan;
  @override
  State<_IsoScannerBody> createState() => _IsoScannerScreenState();
}

class _IsoScannerScreenState extends State<_IsoScannerBody> {
  late final _scans = IsoScanDao(captureOwner: widget.session.captureOwner);
  ({IsoScanRecord row, String name})? _stored;
  bool _restoring = false;
  bool _choosingPhoto = false;
  static const _maxPhotoBytes = 25 * 1024 * 1024;
  bool _renaming = false;
  bool get _readingSaved => _stored != null;
  bool get _nameDirty => _readingSaved && _projectName.text.trim() != _stored!.name;
  // A reopened record without its file has no preview. Only a fresh analysis
  // has both an in-memory original and an unfinished local save.
  bool get _needsSave => _lastScan?.envelope != null && _preview != null &&
      _stored?.row.imagePath == null;
  String? _imagePath;
  IsoReferencePhoto? _preview;
  void _replacePreview(IsoReferencePhoto? next) {
    final old = _preview;
    _preview = next;
    if (old != null && !identical(old, next)) unawaited(old.preview.evict());
  }
  final _projectName = TextEditingController();
  final _pageScroll = ScrollController(keepScrollOffset: false);

  /// Readings stored on this phone (newest first) — reopened without a
  /// second, paid scan.
  List<StoredIsoReading> _savedScans = const [];
  final TransformationController _viewer = TransformationController();

  bool _aiBusy = false;
  String? _aiStatus; // shown under the image during scan
  AiScanResult? _lastScan; // for title block strip, BOM and weld list views

  /// Scans left in today's per-install budget. Null until the first read of
  /// SharedPreferences comes back.
  int? _scansLeft;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _lastScan = widget.initialScan;
    _refreshBudget();
    unawaited(_loadSavedScans());
    unawaited(IsoReferencePhoto.cleanInterruptedCopies());
    if (_lastScan == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final path = await DrawingPhoto.resume(context, widget.session, DrawingTarget.isoScan,
            maxBytes: _maxPhotoBytes,
            available: () => !_choosingPhoto && !_restoring && !_aiBusy &&
                _lastScan == null && _imagePath == null && !_isDirty);
        if (mounted && widget.session.isCurrent && path != null) {
          await _pickImage(recovered: path);
        }
      });
    }
  }

  int _loadVersion = 0;

  StoredIsoReading? _readingFor(IsoScanRecord? row) {
    if (row == null) return null;
    return _savedScans.where((r) => r.record.id == row.id &&
        r.record.createdAt == row.createdAt &&
        r.record.envelopeJson == row.envelopeJson).firstOrNull;
  }

  Future<bool> _loadSavedScans() async {
    final version = ++_loadVersion;
    try {
      final list = await _scans.listWithReviews();
      if (!mounted || !widget.session.isCurrent || version != _loadVersion) return false;
      setState(() {
        _savedScans = [for (final (row, draft) in list) StoredIsoReading.fromDraft(row, draft)];
        final stored = _stored;
        if (stored != null && !_nameDirty) {
          final reading = _readingFor(stored.row);
          if (reading != null && stored.row.name == _lastScan?.titleBlock.lineNumber) {
            final name = _lineName(reading.archiveName);
            if (name != stored.name) {
              _projectName.text = name;
              _stored = (row: stored.row, name: name);
            }
          }
        }
      });
      return true;
    } catch (e) {
      // No stored readings to offer is not a reason to fail the screen.
      debugPrint('ISO scanner: reading stored scans failed: $e');
      return false;
    }
  }

  /// Commit the small reading first. If the OS stops us while writing a
  /// camera original, the archive can still reopen the result offline.
  /// Only link a fully flushed photo to the same owner and reading.
  Future<void> _persistScan(AiScanResult result, IsoReferencePhoto photo) async {
    final envelope = result.envelope;
    bool current() => mounted && widget.session.isCurrent &&
        identical(result, _lastScan) && identical(_preview, photo);
    if (envelope == null || !current()) return;
    void storageFailure() {
      if (current() && _restoring) {
        _toast(_tr('Sprawdź wolne miejsce i ponów zapis.',
            'Check your available storage and retry saving.'));
      }
    }

    var saved = _stored;
    if (saved == null) {
      final name = _projectName.text.trim();
      final row = IsoScanRecord(
        id: const Uuid().v4(),
        name: name.isEmpty ? result.titleBlock.lineNumber : name,
        envelopeJson: jsonEncode(envelope),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      try {
        await _scans.insert(row);
      } catch (e) {
        debugPrint('ISO scanner: storing the scan failed: ${e.runtimeType}');
        storageFailure();
        return;
      }
      if (!current()) return;
      saved = (row: row, name: name);
      setState(() {
        _stored = saved;
        if (_aiBusy) {
          _aiStatus = _tr('Odczyt zapisany. Zapisuję zdjęcie…',
              'Reading saved. Saving photo…');
        }
      });
    }
    if (saved.row.imagePath != null) return;
    String? pending;
    try {
      final copy = pending = await photo.saveCopy();
      if (!current()) return;
      if (!await _scans.restorePhoto(saved.row, copy)) {
        if (current()) {
          _toast(_tr('Odczyt zmienił się. Otwórz archiwum ponownie.',
              'Reading changed. Reopen the archive.'));
        }
        return;
      }
      pending = null;
      if (!current()) return;
      final row = IsoScanRecord.fromRow({...saved.row.toRow(), 'image_path': copy});
      _stored = (row: row, name: saved.name);
      _imagePath = copy;
    } catch (e) {
      debugPrint('ISO scanner: keeping the photo failed: ${e.runtimeType}');
      storageFailure();
    } finally {
      if (pending != null) await deleteUnusedHeatPhoto(pending);
      if (current()) await _loadSavedScans();
    }
  }

  /// Retry persistence only. Never call the scanner, consume a second scan
  /// or trust a gallery path that may already refer to a different file.
  Future<void> _retrySave() async {
    final photo = _preview;
    final result = _lastScan;
    if (photo == null || result == null || !_needsSave || _restoring ||
        _choosingPhoto || _renaming || _aiBusy || !widget.session.isCurrent) {
      return;
    }
    bool current() => mounted && widget.session.isCurrent &&
        identical(result, _lastScan) && identical(_preview, photo);
    setState(() => _restoring = true);
    try {
      await _persistScan(result, photo);
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
    if (current() && !_needsSave) await Haptic.saved();
  }

  /// Puts a stored reading back on screen — no network, no budget.
  Future<void> _reopenScan(IsoScanRecord r) async {
    if (_aiBusy || _restoring || !widget.session.isCurrent) return;
    final env = r.envelope;
    late final AiScanResult scan;
    try {
      if (env == null || env['result'] is! Map) {
        throw const FormatException('Missing stored reading');
      }
      scan = AiScanResult.fromEnvelope(env);
    } catch (e) {
      _toast(_tr('Tego odczytu nie da się otworzyć.', 'This reading cannot be opened.'));
      return;
    }
    if (_isDirty && !await _confirmDiscard(replacing: true)) return;
    if (!mounted || !widget.session.isCurrent || _aiBusy || _restoring) return;
    final photo = r.imagePath;
    IsoReferencePhoto? preview;
    if (photo != null) {
      setState(() => _restoring = true);
      try {
        preview = await IsoReferencePhoto.read(photo);
      } catch (_) {
        // Keep the paid reading and offer the existing photo recovery flow.
      } finally {
        if (mounted) setState(() => _restoring = false);
      }
    }
    if (!mounted || !widget.session.isCurrent || _aiBusy) return;
    setState(() {
      _lastScan = scan;
      _replacePreview(preview);
      if (_pageScroll.hasClients) _pageScroll.jumpTo(0);
      _imagePath = preview != null ? photo : null;
      _aiStatus = null;
      final reading = _readingFor(r) ?? StoredIsoReading(r);
      final storedName = (reading.archiveName ?? '').trim();
      _projectName.text = _lineName(storedName.isEmpty
          ? reading.titleBlock.lineNumber : storedName);
      _stored = (row: r, name: _projectName.text.trim());
      _viewer.value = Matrix4.identity();
    });
  }

  Future<void> _saveReadingName() async {
    final record = _stored;
    if (record == null || _renaming || _restoring || !widget.session.isCurrent) return;
    final typed = _projectName.text.trim();
    final header = _readingFor(record.row)?.titleBlock ?? _lastScan?.titleBlock;
    final name = typed.isEmpty ? _lineName(header?.lineNumber) : typed;
    setState(() => _renaming = true);
    try {
      final saved = await _scans.rename(record.row.id, name, expected: record.row);
      if (!mounted || !widget.session.isCurrent || !identical(_stored?.row, record.row)) return;
      if (!saved) {
        _toast(_tr('Skan lub jego nazwa zmieniły się. Otwórz archiwum ponownie.',
            'The scan or its name changed. Reopen the archive.'));
        await _loadSavedScans();
        return;
      }
      setState(() {
        final row = IsoScanRecord.fromRow({..._stored!.row.toRow(), 'name': name});
        _stored = (row: row, name: name);
        if (_projectName.text.trim() == typed && typed != name) _projectName.text = name;
      });
      await _loadSavedScans();
      if (mounted && widget.session.isCurrent && _stored?.row.projectRef == record.row.projectRef) {
        _toast(_tr('Nazwa skanu zapisana.', 'Scan name saved.'));
      }
    } catch (e) {
      if (mounted && widget.session.isCurrent && _stored?.row.projectRef == record.row.projectRef) {
        _toast(_tr('Nie udało się zapisać nazwy. Spróbuj ponownie.',
            'Could not save the name. Try again.'));
      }
    } finally {
      if (mounted) setState(() => _renaming = false);
    }
  }

  Future<void> _pickSavedScan() async {
    final loaded = await _loadSavedScans();
    if (!mounted || !widget.session.isCurrent || _aiBusy) return;
    if (!loaded || _savedScans.isEmpty) {
      _toast(loaded ? _tr('Nie ma zapisanych skanów.', 'There are no stored scans.')
          : _tr('Nie udało się odczytać archiwum. Spróbuj ponownie.',
              'Could not load stored scans. Try again.'));
      return;
    }
    final picked = await Navigator.of(context).push(ownerBoundPageRoute<IsoScanRecord>(
      builder: (_) => IsoScanArchive(readings: _savedScans),
    ));
    if (picked != null && mounted && widget.session.isCurrent) await _reopenScan(picked);
  }

  Future<void> _refreshBudget() async {
    final left = await _ScanBudget.remainingToday();
    if (!mounted) return;
    setState(() => _scansLeft = left);
  }

  @override
  void dispose() {
    _replacePreview(null);
    _projectName.dispose();
    _pageScroll.dispose();
    _viewer.dispose();
    super.dispose();
  }

  Future<void> _restorePhoto() async {
    final stored = _stored;
    final scan = _lastScan;
    if (_restoring || _aiBusy || stored == null || scan == null) return;
    bool current() => mounted && widget.session.isCurrent && !_aiBusy &&
        identical(_lastScan, scan) && identical(_stored?.row, stored.row) &&
        ModalRoute.of(context)?.isCurrent == true;
    if (!current()) return;
    setState(() => _restoring = true);
    IsoReferencePhoto? candidate;
    String? pending;
    var saving = false;
    try {
      final String path;
      if (DrawingPhoto.androidGallery) {
        final selected = await DrawingPhoto.pickReference(widget.session);
        if (!current() || selected == null) return;
        path = selected;
      } else {
        final result = await FilePicker.platform.pickFiles(type: FileType.image);
        if (!current() || result == null) return;
        path = result.files.single.path ?? (throw const FormatException());
      }
      final photo = candidate = await IsoReferencePhoto.read(path);
      if (!mounted || !current()) return;
      bool failed = false;
      await precacheImage(photo.preview, context, onError: (_, __) => failed = true);
      if (failed) throw const FormatException();
      if (!mounted || !current()) return;
      final review = await _scans.readCuts(stored.row.projectRef);
      if (!mounted || !current()) return;
      final reading = StoredIsoReading.fromDraft(stored.row, review);
      if (reading.invalidReview) {
        _toast(_tr('Sprawdź uszkodzone poprawki przed dodaniem zdjęcia.',
            'Review the damaged edits before adding a photo.'));
        return;
      }
      final approved = await Navigator.of(context).push(ownerBoundPageRoute<bool>(
        builder: (_) => ConfirmIsoPhoto(photo: photo, header: reading.titleBlock,
            name: reading.archiveName ?? ''),
      ));
      if (approved != true || !current()) return;
      saving = true;
      final copy = pending = await photo.saveCopy();
      if (!current()) return;
      if (!await _scans.restorePhoto(stored.row, copy, review: review)) {
        if (current()) {
          _toast(_tr('Odczyt zmienił się. Otwórz archiwum ponownie.',
              'Reading changed. Reopen the archive.'));
          await _loadSavedScans();
        }
        return;
      }
      pending = null;
      if (!mounted || !widget.session.isCurrent || !identical(_lastScan, scan)) return;
      setState(() {
        final row = IsoScanRecord.fromRow({...stored.row.toRow(), 'image_path': copy});
        _stored = (row: row, name: _stored!.name);
        _replacePreview(photo);
        candidate = null;
        _imagePath = copy;
        if (_pageScroll.hasClients) _pageScroll.jumpTo(0);
        _viewer.value = Matrix4.identity();
      });
      await _loadSavedScans();
    } catch (error) {
      if (!current()) return;
      if (saving) {
        _toast(_tr('Nie udało się zapisać zdjęcia. Sprawdź wolne miejsce.',
            'Could not save the photo. Check available storage.'));
      } else if (error is FormatException && error.message == 'size') {
        _toast(_tr('Wybierz zdjęcie do 25 MB i 64 MP.', 'Choose a photo up to 25 MB and 64 MP.'));
      } else {
        _toast(_tr('Nie można otworzyć zdjęcia. Wybierz dostępny plik JPG lub PNG.',
            'Cannot open this photo. Choose an available JPG or PNG file.'));
      }
    } finally {
      if (pending != null) await deleteUnusedHeatPhoto(pending);
      await candidate?.preview.evict();
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _pickImage({String? recovered}) async {
    if (_choosingPhoto || _restoring || _aiBusy || !widget.session.isCurrent) return;
    _choosingPhoto = true;
    final initialImage = _imagePath;
    final initialScan = _lastScan;
    // File picker can throw on Android (permission denied, security
    // exception, OEM picker crash) or iOS (PhotoKit not authorised). Without
    // a catch the tap silently does nothing and the fitter is stuck staring
    // at the empty state with no idea why — offer a Retry instead.
    try {
      String? path = recovered;
      if (path == null) {
        final source = await DrawingPhoto.chooseSource(context);
        if (!mounted || !widget.session.isCurrent || source == null) return;
        if (source == DrawingSource.files) {
          final res = await FilePicker.platform.pickFiles(
            type: FileType.image,
            allowMultiple: false,
          );
          path = res?.files.singleOrNull?.path;
        } else {
          path = await DrawingPhoto.pick(widget.session, DrawingTarget.isoScan, source);
        }
      }
      if (_lastScan != initialScan || _imagePath != initialImage) return;
      if (!mounted || !widget.session.isCurrent || path == null) return;

      // P1-02: validate picked image before any AI call. Cloud-stub photos,
      // zero-byte temp files and 12 MP HDR shots burn Claude Vision tokens
      // and jobsite 4G bandwidth — refuse them up front with a specific
      // PL/EN toast so the fitter picks a real photo instead.
      final file = File(path);
      if (!file.existsSync()) {
        await Haptic.error();
        if (!mounted) return;
        _toast(_tr(
          'Plik nie istnieje lub jest niedostępny. Wybierz inne zdjęcie.',
          'File does not exist or is unavailable. Pick another photo.',
        ));
        return;
      }
      final ext = path.toLowerCase().split('.').last;
      // Same set iso_scanner_ai.dart recognises by magic bytes; HEIC/HEIF is
      // converted to JPEG before upload (or refused there with a clear
      // message if the platform cannot decode it).
      const allowedExt = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'heif'};
      if (!allowedExt.contains(ext)) {
        await Haptic.error();
        if (!mounted) return;
        _toast(_tr(
          'Nieobsługiwany format. Użyj JPG, PNG, WEBP lub HEIC.',
          'Unsupported format. Use JPG, PNG, WEBP or HEIC.',
        ));
        return;
      }
      final size = file.lengthSync();
      const minBytes = 1024; // 1 KB — anything smaller is a stub/placeholder.
      // The upload is downscaled to 2576 px on the long side before it leaves
      // the phone (iso_scanner_ai.dart), so the raw file may be a full-size
      // camera shot; this only stops absurd files from being decoded at all.
      const maxBytes = _maxPhotoBytes;
      if (size < minBytes) {
        await Haptic.error();
        if (!mounted) return;
        _toast(_tr(
          'Zdjęcie jest zbyt małe lub uszkodzone. Wybierz inne.',
          'Photo is too small or corrupted. Pick another one.',
        ));
        return;
      }
      if (size > maxBytes) {
        await Haptic.error();
        if (!mounted) return;
        _toast(_tr(
          'Plik przekracza 25 MB. Zrób zwykłe zdjęcie (nie RAW) i spróbuj ponownie.',
          'File exceeds 25 MB. Take a regular photo (not RAW) and try again.',
        ));
        return;
      }

      // A damaged replacement must not cost the fitter the current reading.
      bool current() => mounted && widget.session.isCurrent && !_aiBusy &&
          !_restoring && identical(initialScan, _lastScan) && initialImage == _imagePath;
      final IsoReferencePhoto photo;
      try {
        photo = await IsoReferencePhoto.read(path);
      } catch (error) {
        if (!current()) return;
        _toast(error is FormatException && error.message == 'size'
            ? _tr('Wybierz zdjęcie do 25 MB i 64 MP.', 'Choose a photo up to 25 MB and 64 MP.')
            : _tr('Nie można odczytać zdjęcia. Wybierz inny plik.',
                'Cannot read this photo. Choose another file.'));
        return;
      }
      if (!current()) return;
      // A gallery provider can reuse a temporary filename for a different
      // image. Only skip the duplicate when the actual photo matches too.
      if (path == initialImage && _preview?.sameBytes(photo) == true) return;
      if ((_lastScan != null || _imagePath != null) &&
          _isDirty && !await _confirmDiscard(replacing: true)) {
        return;
      }
      if (!current()) return;
      setState(() {
        if (_lastScan != null) _projectName.clear();
        _viewer.value = Matrix4.identity();
        _replacePreview(photo);
        if (_pageScroll.hasClients) _pageScroll.jumpTo(0);
        _imagePath = path;
        _aiStatus = null;
        _stored = null;
        _lastScan = null; // a new photo invalidates the previous AI read
      });
    } catch (_) {
      await Haptic.error();
      if (!mounted || !widget.session.isCurrent) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_tr(
            'Nie udało się otworzyć zdjęcia. Sprawdź uprawnienia lub wybierz plik.',
            'Could not open the photo. Check permissions or choose a file.',
          )),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: _tr('Ponów', 'Retry'),
            onPressed: _pickImage,
          ),
        ),
      );
    } finally {
      _choosingPhoto = false;
    }
  }

  // ── Reading the drawing ───────────────────────────────────────────────
  Future<void> _readOffline() async {
    final photo = _preview;
    if (photo == null || _aiBusy || _restoring || _choosingPhoto ||
        _lastScan != null || !widget.session.isCurrent) {
      return;
    }
    FocusScope.of(context).unfocus();
    final draft = await Navigator.of(context).push(
      ownerBoundPageRoute<AiScanResult>(
        builder: (_) => LocalIsoDimensionsScreen(photo: photo),
      ),
    );
    bool current() => mounted && widget.session.isCurrent && identical(_preview, photo);
    if (draft == null || !current() || _lastScan != null || _aiBusy) return;
    setState(() {
      _aiBusy = true;
      _aiStatus = _tr('Zapisuję szkic…', 'Saving draft…');
    });
    try {
      _applyAiResult(draft);
      await _persistScan(draft, photo);
    } finally {
      if (current()) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }
    if (current() && !_needsSave) await _openScanReview();
  }

  bool get _offlineDraft => _lastScan?.envelope?['localIso'] == true;

  Future<void> _runAiAnalysis() async {
    if (_offlineDraft) return;
    if (_aiBusy || _restoring || _choosingPhoto || _needsSave || !widget.session.isCurrent) return;
    final photo = _preview;
    if (photo == null) return;
    bool current() => mounted && widget.session.isCurrent && identical(_preview, photo);

    // Reserve the operation before the first await: budget/consent may be slow.
    setState(() {
      _aiBusy = true;
      _aiStatus = _tr(
          'Sprawdzam limit i zgodę…', 'Checking scan limit and consent…');
    });
    var readyToUpload = false;
    try {
      // Spend the daily budget before the request, not after: a scan the
      // fitter cannot afford should never leave the phone.
      final left = await _ScanBudget.remainingToday();
      if (!mounted) return;
      setState(() => _scansLeft = left);
      if (left <= 0) {
        await Haptic.error();
        if (!mounted) return;
        _toast(_tr(
          'Dzienny limit skanów wyczerpany '
              '($kAiScanDailyLimitPerDevice/$kAiScanDailyLimitPerDevice). '
              'Odnowi się po północy — do tego czasu użyj Zeszytu ISO albo '
              'kreatora segmentu.',
          'Daily scan limit used up '
              '($kAiScanDailyLimitPerDevice/$kAiScanDailyLimitPerDevice). '
              'It resets after midnight — until then use the ISO notebook or '
              'the segment builder.',
        ));
        return;
      }

      // The photo leaves the phone for our server and Anthropic — ask once
      // (and again after the rules change) before the first upload.
      if (!current() || !await ensureScanConsent(context)) return;
      if (!current()) return;
      readyToUpload = true;
    } finally {
      if (!readyToUpload && mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
      }
    }

    setState(() {
      _aiBusy = true;
      _aiStatus = _tr('Wysyłam zdjęcie do AI…', 'Sending photo to AI…');
    });
    Haptic.tap();

    // Progress nudges so the user knows the request is still in flight on
    // slow connections. Sonnet vision typically returns in 20-40 s; on 4G
    // it can stretch to 60-90 s. Without these the spinner looks frozen.
    Timer? nudge30, nudge60;
    nudge30 = Timer(const Duration(seconds: 30), () {
      if (!mounted || !_aiBusy) return;
      setState(() => _aiStatus = _tr(
            'Wciąż pracuję — AI analizuje rysunek (potrafi potrwać do minuty).',
            'Still working — AI is reading the drawing (can take up to a minute).',
          ));
    });
    nudge60 = Timer(const Duration(seconds: 60), () {
      if (!mounted || !_aiBusy) return;
      setState(() => _aiStatus = _tr(
            'Skanowanie trwa dłużej niż zwykle. Daj jeszcze chwilę…',
            'The scan is taking longer than usual. Hold on a moment…',
          ));
    });

    try {
      // ~30-60s round trip on Sonnet. Don't block UI; user sees the spinner.
      final result = await scanIsoSnapshot(photo.bytes, stillCurrent: current);
      nudge30.cancel();
      nudge60.cancel();

      // The model ran, so the call was billed whatever the drawing turned
      // out to be — book it against today's budget before anything else.
      await _ScanBudget.record();
      unawaited(_refreshBudget());

      if (!current()) return;

      if (result.isError) {
        setState(() {
          _aiBusy = false;
          _aiStatus = null;
        });
        await Haptic.error();
        _toast(_tr(
          'To nie wygląda na rysunek izometryczny.',
          'This does not look like an isometric drawing.',
        ));
        return;
      }

      _applyAiResult(result);
      // The reading was paid for: keep it (and the photo) on the phone
      // before anything else can throw it away.
      await _persistScan(result, photo);
      if (!mounted) return;

      if (_readingSaved) await Haptic.saved();
      if (!mounted || !widget.session.isCurrent) return;
      setState(() {
        _aiBusy = false;
        _aiStatus = scanRecognitionMessage(
          context.language, result.segments.length, result.components.length,
          tookMs: result.tookMs,
        );
      });

      // If there are uncertainties or missing inputs, prompt the user.
      if (result.needsUserInput.isNotEmpty || result.uncertainty.isNotEmpty) {
        await _showAiReview(result);
      }
    } on IsoScannerAiException catch (e) {
      // The request reached the server. Whether it reached the model depends
      // on the answer: a 5xx after the model call or a timeout can mean the
      // scan was billed and the answer got lost, so those count against the
      // budget; a refusal before the model (limits, budget gate, Premium,
      // bad format, missing route) never got that far and must not.
      if (e.reachedModel) await _ScanBudget.record();
      // The server's own daily limit is spent — the counter on screen must
      // say 0, not promise scans the server will refuse.
      if (e.isDailyLimit) await _ScanBudget.exhaust();
      unawaited(_refreshBudget());
      await _failScan(_serverErrorMessage(e));
    } on TimeoutException {
      // 150 s without an answer. Sonnet may well have run and been charged.
      await _ScanBudget.record();
      unawaited(_refreshBudget());
      await _failScan(_tr(
        'Serwer nie odpowiedział w czasie. Przy słabym zasięgu spróbuj '
            'jeszcze raz albo zrób mniejsze zdjęcie.',
        'The server did not answer in time. On a weak signal try again or '
            'use a smaller photo.',
      ));
    } on SocketException {
      await _failScan(_offlineMessage());
    } on http.ClientException {
      await _failScan(_offlineMessage());
    } catch (e) {
      await _failScan(_tr(
        'Skan się nie udał: $e',
        'The scan failed: $e',
      ));
    } finally {
      nudge30.cancel();
      nudge60.cancel();
    }
  }

  /// Clears the busy state and explains what went wrong.
  Future<void> _failScan(String message) async {
    if (!mounted) return;
    await Haptic.error();
    if (!mounted) return;
    setState(() {
      _aiBusy = false;
      _aiStatus = null;
    });
    _toast(message);
  }

  /// Explain the connection requirement and the available manual alternative.
  String _offlineMessage() => _tr(
        'Brak sieci. Wybierz „Wymiary offline”. '
            'Wpisz wymiary ręcznie albo spróbuj ponownie w zasięgu.',
        'No network. Choose “Offline dimensions”. '
            'Enter the dimensions manually or try again when connected.',
      );

  /// Turns an HTTP failure into something a fitter can act on.
  ///
  /// [scanIsoImage] already translates the refusals the fitter cannot fix by
  /// retrying — daily limit (with the renewal time), per-minute limit,
  /// monthly AI budget, Premium, old backend (404 / 500) — into
  /// [IsoScannerAiException.message] (`friendlyScanError`). What is left here
  /// are the statuses whose server text still needs framing.
  String _serverErrorMessage(IsoScannerAiException e) {
    switch (e.statusCode) {
      case 429:
      case 402:
      case 404:
        return e.message;
      case 503:
        if (e.code != null) return e.message;
        return _tr(
          'Skaner AI jest chwilowo wyłączony po stronie serwera. '
              'Spróbuj później — wymiary możesz wpisać ręcznie.',
          'The AI scanner is switched off on the server for now. Try later — '
              'you can type the dimensions in by hand.',
        );
      case 413:
        return _tr(
          'Zdjęcie jest za duże dla serwera. Zrób je jeszcze raz w niższej '
              'rozdzielczości albo przytnij do samego rysunku.',
          'The photo is too large for the server. Retake it at a lower '
              'resolution or crop it to the drawing.',
        );
      case 400:
        return _tr(
          'Serwer odrzucił zdjęcie: ${e.message}',
          'The server rejected the photo: ${e.message}',
        );
      default:
        final status = e.statusCode ?? 0;
        // 500 (old backend) and coded 5xx (AI_BUSY, AI_CONFIG…) already
        // carry a message written for the fitter.
        if (status == 500 || (status > 500 && e.code != null)) {
          return e.message;
        }
        if (status >= 500) {
          return _tr(
            'Błąd serwera skanera (${e.statusCode}). To nie Twoje zdjęcie — '
                'spróbuj ponownie za chwilę.',
            'Scanner server error (${e.statusCode}). It is not your photo — '
                'try again in a moment.',
          );
        }
        return e.message;
    }
  }

  /// Takes an AI reading on screen: the title-block strip, the line name,
  /// and the list of what was read. The screen itself never turns a
  /// dimension into a cut length — the review screen does, through the one
  /// engine, with the fittings' take-outs and the root gap.
  void _applyAiResult(AiScanResult result) {
    // P1-13: AI-returned line numbers occasionally carry embedded CR/LF from
    // multi-line OCR. Strip them and clamp to the same 80-char ceiling the
    // _projectName field enforces so the auto-fill stays within bounds.
    final name = _lineName(result.titleBlock.lineNumber);
    if (name.isNotEmpty && _projectName.text.trim().isEmpty) {
      _projectName.text = name;
    }
    setState(() {
      _stored = null;
      _lastScan = result;
    });
  }

  String _lineName(String? value) {
    final name = (value ?? '').replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    return name.length > 80 ? name.substring(0, 80) : name;
  }

  /// Bottom-sheet review of AI findings — the key UX moment.
  ///
  /// Reopening this summary is local and never submits the drawing again.
  /// Table hints do not change the cut list.
  Future<void> _showAiReview(AiScanResult result) async {
    await showOwnerBoundBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.85,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: _kBorder,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(child: Text(
                              _tr('Szczegóły odczytu', 'Scan details'),
                              style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF203039)),
                            )),
                            IconButton(
                              tooltip: _tr('Zamknij', 'Close'),
                              icon: const Icon(Icons.close),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                        Align(alignment: Alignment.centerLeft, child: _StdPill(result: result, tr: _tr)),
                        if (result.isHygienic)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: _kBlue.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: _kBlue.withValues(alpha: 0.35)),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Icon(Icons.water_drop_outlined,
                                      color: _kBlue, size: 16),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      _tr(
                                        'Instalacja higieniczna. Sprawdź wymiary w dokumentacji kształtek.',
                                        'Hygienic pipework. Check dimensions against the fitting data sheets.',
                                      ),
                                      style: const TextStyle(
                                          color: Color(0xFF203039),
                                          fontSize: 12,
                                          height: 1.35),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),

                        // ── Missing inputs with B16.9 suggestions ────────────
                        if (result.needsUserInput.isNotEmpty) ...[
                          _SectionLabel(
                            text: _tr('Do uzupełnienia', 'Missing details'),
                          ),
                          const SizedBox(height: 6),
                          for (final need in result.needsUserInput)
                            _MissingInputRow(need: need, tr: _tr,
                                scan: result),
                          const SizedBox(height: 10),
                        ],

                        // ── Welds list — copy-ready for the welder ───────────
                        if (result.welds.isNotEmpty) ...[
                          _SectionLabel(
                            text: _tr('Spoiny rozpoznane na rysunku',
                                'Welds detected on drawing'),
                            count: result.welds.length,
                          ),
                          const SizedBox(height: 6),
                          for (final w in result.welds)
                            _WeldRow(w: w),
                          const SizedBox(height: 10),
                        ],

                        // ── Uncertainty notes ────────────────────────────────
                        if (result.uncertainty.isNotEmpty) ...[
                          _SectionLabel(
                            text: _tr('Niepewne odczyty',
                                'Uncertain readings'),
                          ),
                          const SizedBox(height: 6),
                          for (final note in result.uncertainty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('•  ',
                                      style: TextStyle(
                                          color: _kRed, fontSize: 14)),
                                  Expanded(
                                    child: Text(note,
                                        style: const TextStyle(
                                            color: Color(0xFF203039),
                                            fontSize: 13,
                                            height: 1.4)),
                                  ),
                                ],
                              ),
                            ),
                          const SizedBox(height: 10),
                        ],
                        if (result.warnings.isNotEmpty) ...[
                          _SectionLabel(
                              text: _tr('Uwagi', 'Warnings')),
                          const SizedBox(height: 6),
                          for (final w in result.warnings)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text('•  $w',
                                  style: const TextStyle(
                                      color: _kMuted,
                                      fontSize: 12,
                                      height: 1.4)),
                            ),
                          const SizedBox(height: 10),
                        ],
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(_tr('Gotowe', 'Done')),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    // Tune dwell to message length so a glanced glove-tap doesn't dismiss a
    // long error before the fitter has read it (≈18 chars/sec, 4-9s window).
    final secs = (msg.length / 18).ceil().clamp(4, 9);
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.error_outline, color: _kRed, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(msg)),
          ],
        ),
        duration: Duration(seconds: secs),
        action: SnackBarAction(
          label: _tr('Zamknij', 'Dismiss'),
          onPressed: messenger.hideCurrentSnackBar,
        ),
      ),
    );
  }

  bool get _isDirty => _readingSaved
      ? _nameDirty || _needsSave
      : _imagePath != null || _lastScan != null || _projectName.text.trim().isNotEmpty;

  Future<bool> _confirmDiscard({bool replacing = false}) async {
    final message = switch ((_needsSave, _readingSaved)) {
      (true, true) => _tr('W archiwum pozostanie odczyt bez zdjęcia. Niezapisane zmiany zostaną utracone.',
          'The archive will keep the reading without its photo. Unsaved changes will be lost.'),
      (true, false) => _tr('Stracisz niezapisany odczyt. Wróć, aby ponowić zapis bez skanowania.',
          'You will lose this unsaved reading. Go back to retry saving without scanning.'),
      (false, true) => _tr('Zmieniona nazwa nie została zapisana. Odczyt pozostanie w archiwum.',
          'The edited name has not been saved. The reading will stay in the archive.'),
      (false, false) => _tr('Bieżące zmiany w skanerze zostaną utracone.',
          'Your current changes in the scanner will be lost.'),
    };
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(replacing ? _tr('Zastąpić bieżący odczyt?', 'Replace the current reading?')
            : _tr('Wyjść ze skanera?', 'Leave the scanner?')),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_tr('Wróć', 'Back')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_tr('Porzuć', 'Discard')),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// Whether a scan result is on hand that the planner can work from.
  bool get _canOpenReview {
    final scan = _lastScan;
    return !_aiBusy && !_restoring && scan != null && !scan.isError && scan.segments.isNotEmpty;
  }

  void _openPreview() {
    final photo = _preview;
    if (photo == null || !widget.session.isCurrent || _aiBusy || _restoring || _choosingPhoto) return;
    FocusScope.of(context).unfocus();
    final title = _tr('Podgląd ISO', 'ISO preview');
    Navigator.of(context).push(ownerBoundPageRoute<void>(
      builder: (_) => ScanPhotoComparison.photo(image: photo.preview, title: title),
    ));
  }

  void _open3dPreview() {
    final scan = _lastScan;
    if (scan == null) return;
    Haptic.tap();
    final scene = buildScanPipeSceneWithCuts(
      scan,
      title: _projectName.text.trim().isEmpty
          ? _tr('Skaner ISO', 'ISO scanner')
          : _projectName.text.trim(),
    );
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Iso3dPreviewScreen(scene: scene),
    ));
  }

  /// Hands the scan to the review screen — the only place a dimension of
  /// the drawing becomes a cut length (one engine: take-outs, gap, blocks).
  Future<void> _openScanReview() async {
    final scan = _lastScan;
    if (scan == null) return;
    Haptic.tap();
    final name = _projectName.text.trim();
    await Navigator.of(context).push(
      ownerBoundPageRoute(
        builder: (_) => ScanReviewScreen(
          scan: scan,
          suggestedName: name.isEmpty ? null : name,
          // Never compare a completed reading with a recycled gallery path.
          imagePath: _stored?.row.imagePath == _imagePath ? _imagePath : null,
          scanRef: _stored?.row.projectRef,
        ),
      ),
    );
    if (mounted && widget.session.isCurrent) await _loadSavedScans();
  }

  @override
  Widget build(BuildContext context) {
    // Free tier (kAiScannerFreeTier): no Premium gate — the daily limits
    // (server + this phone) and the monthly AI budget on the server cap the
    // bill instead, and the first scan asks for consent to send the photo.
    if (kAiScannerFreeTier) return _buildScannerScaffold(context);
    // Scanner hits Claude Vision per scan → real $$ cost per call. Without
    // the free tier it stays gated even while the rest of PRO is free.
    return PremiumGate(
      featureName: _tr('Skaner izometryku', 'Isometric scanner'),
      alwaysEnforced: true,
      child: _buildScannerScaffold(context),
    );
  }

  Widget _saveWarning() {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            _readingSaved
                ? _tr('Zapisano odczyt bez zdjęcia', 'Reading saved without its photo')
                : _tr('Odczyt nie jest zapisany', 'Reading not saved'),
            style: Theme.of(context).textTheme.titleMedium?.copyWith(color: colors.onErrorContainer),
          ),
          const SizedBox(height: 4),
          Text(_tr('Ponów zapis na urządzeniu bez wysyłania zdjęcia i zużywania kolejnego skanu.',
              'Save on this device without uploading the photo or using another scan.'),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.onErrorContainer)),
          const SizedBox(height: 10),
          FilledButton.icon(
            key: const Key('iso-save-retry'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 48),
              animationDuration: Duration.zero,
              disabledForegroundColor: colors.onErrorContainer,
              disabledBackgroundColor: colors.onErrorContainer.withValues(alpha: .08),
            ),
            onPressed: _restoring || _renaming ? null : _retrySave,
            icon: Icon(_restoring ? Icons.hourglass_top : Icons.save_outlined,
                color: _restoring ? colors.onErrorContainer : null),
            label: Text(
              _restoring ? _tr('Zapisuję…', 'Saving…') : _tr('Ponów zapis', 'Retry save'),
              style: _restoring ? TextStyle(color: colors.onErrorContainer) : null,
            ),
          ),
        ]),
      ),
    );
  }

  /// One line the fitter reads before he spends a scan: that this screen
  /// needs a connection (nothing else in the app does), and how many scans
  /// today's budget has left.
  Widget _scanBudgetStrip() {
    if (_offlineDraft) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(_tr('Szkic offline · sprawdź każdy odcinek w przeglądzie.',
            'Offline draft · check each run in review.')),
      );
    }
    final left = _scansLeft;
    final exhausted = left != null && left <= 0;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      color: Theme.of(context).colorScheme.surface,
      child: Row(
        children: [
          Icon(
            exhausted ? Icons.hourglass_bottom : Icons.offline_bolt_outlined,
            size: 14,
            color: exhausted ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.secondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              exhausted
                  ? _tr(
                      'Limit AI do północy. Wymiary offline i zapisane skany działają dalej.',
                      'AI limit reached until midnight. Offline dimensions and stored scans still work.',
                    )
                  : _lastScan != null
                      ? _tr('Ten odczyt jest dostępny offline.', 'This reading is available offline.')
                      : _tr('Wymiary offline bez wysyłania zdjęcia', 'Offline dimensions without uploading the photo'),
              style: TextStyle(
                fontSize: 11.5,
                color: exhausted ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: exhausted ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
          if (left != null) ...[
            const SizedBox(width: 8),
            Flexible(
                child: Text(
              _tr('AI · Pozostało dziś: $left z $kAiScanDailyLimitPerDevice',
                  'AI · Left today: $left of $kAiScanDailyLimitPerDevice'),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: exhausted ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.end,
            )),
          ],
        ],
      ),
    );
  }

  /// Two short lines shown before a scan: what happens to the photo, and
  /// that the reading is a draft to be checked. The full wording (and the
  /// consent) comes in the dialog before the first upload.
  Widget _scanPrivacyNote() {
    Widget line(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                      fontSize: 11, height: 1.3, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          line(
            Icons.cloud_upload_outlined,
            _tr(
              'Analiza AI wymaga internetu. Tylko ten tryb wysyła zdjęcie do '
                  'Anthropic (Claude) przez nasz serwer, który go nie zapisuje.',
              'AI analysis requires internet access. Only this mode sends the photo '
                  'to Anthropic (Claude) through our server, which does not store it.',
            ),
          ),
          line(
            Icons.fact_check_outlined,
            _tr(
              'Wynik trzeba sprawdzić — niepewne wartości są oznaczone i nie '
                  'staną się cięciem bez Twojego potwierdzenia.',
              'Check the result — uncertain values are flagged and never '
                  'become a cut without your confirmation.',
            ),
          ),
        ],
      ),
    );
  }

  Widget _reviewAction() => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: FilledButton.icon(
          key: const ValueKey('scan-open-review'),
          onPressed: _canOpenReview ? _openScanReview : null,
          icon: const Icon(Icons.fact_check_outlined),
          label: Text(
            _tr('Sprawdź cięcia', 'Review cuts'),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
        ),
      );

  /// Before a scan, show the archive. After it, show dimensions as printed.
  /// Only the review computes and saves the cutting lengths.
  Widget _resultsPanel({required bool pinnedReview}) {
    final scan = _lastScan;
    if (scan == null || scan.isError) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        children: [
          Text(
            _tr(
                'Po skanie zobaczysz tu odczytane wymiary. Długości cięcia '
                    'policzy przegląd skanu — z odliczeniami kształtek, '
                    'szczeliną i blokadą niepewnych wartości.',
                'After a scan the dimensions read will be listed here. Cut '
                    'lengths are computed on the review screen — with the '
                    'fittings\' take-outs, the root gap and blocks on '
                    'uncertain values.'),
            style: TextStyle(fontSize: 13, height: 1.35, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          if (_savedScans.isNotEmpty) ...[
            const SizedBox(height: 14),
            _SectionLabel(
              text: _tr('Zapisane skany', 'Stored scans'),
              count: _savedScans.length,
            ),
            const SizedBox(height: 6),
            for (final r in _savedScans.take(3))
              Card(
                color: Theme.of(context).colorScheme.surface,
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  minVerticalPadding: 12,
                  leading: Icon(Icons.history, color: Theme.of(context).colorScheme.primary),
                  title: Text(r.title(context)),
                  subtitle: Text([r.details(context), r.date].where((s) => s.isNotEmpty).join(' · ')),
                  onTap: _aiBusy || _restoring ? null : () => _reopenScan(r.record),
                ),
              ),
            if (_savedScans.length > 3)
              TextButton.icon(
                onPressed: _aiBusy || _restoring ? null : _pickSavedScan,
                icon: const Icon(Icons.history),
                label: Text(_tr('Wszystkie skany (${_savedScans.length})',
                    'All scans (${_savedScans.length})')),
              ),
          ],
        ],
      );
    }
    final segments = scan.segments.where((s) => !s.auxiliary).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      children: [
        if (!pinnedReview) _reviewAction(),
        if (scan.needsUserInput.isNotEmpty || scan.uncertainty.isNotEmpty ||
            scan.warnings.isNotEmpty || scan.welds.isNotEmpty || scan.isHygienic) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('scan-open-details'),
            icon: const Icon(Icons.notes_outlined),
            onPressed: _aiBusy ? null : () => _showAiReview(scan),
            label: Text(_tr('Szczegóły odczytu', 'Scan details')),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          _tr(
              'Wymiary ISO z rysunku to NIE są długości cięcia. Sprawdź je w przeglądzie.',
              'ISO dimensions are not cut lengths. Check the cuts in the review.'),
          style: TextStyle(fontSize: 12.5, height: 1.35, color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        _SectionLabel(
          text: _tr('Odczytane wymiary', 'Dimensions read'),
          count: segments.length,
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < segments.length; i++)
          _ReadDimensionRow(index: i + 1, segment: segments[i], tr: _tr),
        if (segments.isEmpty)
          Text(
            _tr('AI nie odczytała żadnego odcinka rury.',
                'The AI read no pipe runs.'),
            style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 13),
          ),
      ],
    );
  }

  Widget _buildScannerScaffold(BuildContext context) {
    // Keep the action clear of Android gesture navigation. On very short
    // screens leave it inline so it does not cover the drawing or keyboard.
    final pinnedReview = _lastScan?.isError == false &&
        MediaQuery.sizeOf(context).height >= 440 &&
        MediaQuery.viewInsetsOf(context).bottom == 0;
    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || (_restoring && _needsSave)) return;
        final nav = Navigator.of(context);
        final discard = await _confirmDiscard();
        if (discard && mounted) nav.pop();
      },
      child: Scaffold(
        appBar: workshopAppBar(context,
          title: Text(_tr('Skaner izometryku', 'Isometric scanner')),
          actions: [
            if (!_offlineDraft) IconButton(
              icon: _aiBusy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: _kOrange,
                      ),
                    )
                  : const Icon(Icons.auto_awesome),
              tooltip: _tr('Analizuj AI', 'Analyse with AI'),
              onPressed:
                  (_preview == null || _aiBusy || _restoring || _needsSave) ? null : _runAiAnalysis,
            ),
            // The way out that ends in a cut list instead of a clipboard.
            // Only live once a scan actually came back — a hand-typed segment
            // list has no components for the planner to work from.
            IconButton(
              icon: const Icon(Icons.playlist_add_check_circle_outlined),
              tooltip: _tr('Utwórz projekt z tego skanu',
                  'Create a project from this scan'),
              onPressed: _canOpenReview ? _openScanReview : null,
            ),
            IconButton(
              key: const Key('iso-scanner-3d'),
              icon: const Icon(Icons.view_in_ar_outlined),
              tooltip: _tr('Podgląd 3D rurociągu', '3D pipe preview'),
              onPressed: _lastScan == null ||
                      _lastScan!.segments.isEmpty ||
                      _aiBusy ||
                      _restoring
                  ? null
                  : _open3dPreview,
            ),
            // Stored readings — reopened without a second, paid scan.
            IconButton(
              icon: const Icon(Icons.history),
              tooltip: _tr('Zapisane skany', 'Stored scans'),
              onPressed: _aiBusy || _restoring ? null : _pickSavedScan,
            ),
          ],
        ),
        bottomNavigationBar: pinnedReview
            ? SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: SizedBox(width: double.infinity, child: _reviewAction()),
                    ),
                  ),
                ),
              )
            : null,
        body: WorkspaceBody(maxWidth: 1280, child: LayoutBuilder(
            builder: (context, viewport) => SingleChildScrollView(
                  key: ObjectKey(_lastScan),
                  controller: _pageScroll,
                  child: Column(
                    children: [
                      if (!_aiBusy && _needsSave) _saveWarning(),
                      // ── Image viewer / pick button ─────────────────────────────────
                      if (_lastScan != null && _imagePath == null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            Text(_tr('Odczyt bez zdjęcia', 'Reading without a photo'),
                                style: Theme.of(context).textTheme.titleMedium),
                            if (_readingSaved)
                              Text(_tr('Dołącz ten sam arkusz bez ponownego skanowania.',
                                  'Link the same sheet without scanning again.')),
                            const SizedBox(height: 6),
                            Wrap(spacing: 8, children: [
                              if (_readingSaved)
                                FilledButton.tonalIcon(
                                  key: const Key('iso-restore-photo'),
                                  onPressed: _restoring ? null : _restorePhoto,
                                  icon: const Icon(Icons.add_photo_alternate_outlined),
                                  label: Text(_tr('Przywróć zdjęcie', 'Restore photo')),
                                ),
                              TextButton(onPressed: _restoring ? null : _pickImage,
                                  child: Text(_tr('Nowy skan','New scan'))),
                            ]),
                          ]),
                        )
                      else
                      SizedBox(
                        height: (viewport.maxHeight * .4).clamp(180.0, 500.0) + (_imagePath == null ? 0 : 48),
                        child: Container(
                          color: Theme.of(context).colorScheme.surfaceContainerLow,
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: _imagePath == null
                                    ? Center(
                                        child: SingleChildScrollView(
                                          child: _PickEmpty(
                                              onPick: _pickImage, tr: _tr),
                                        ),
                                      )
                                    : _ImageViewer(
                                        image: _preview!.preview,
                                        viewer: _viewer,
                                        onOpen: _openPreview,
                                        onChange: _pickImage,
                                        onRestore: _readingSaved ? _restorePhoto : null,
                                        onResetZoom: () =>
                                            _viewer.value = Matrix4.identity(),
                                        tr: _tr,
                                      ),
                              ),
                              // Spinner overlay while AI is working — dims the photo
                              // and shows a status line so the fitter knows we're alive.
                              if (_aiBusy)
                                Positioned.fill(
                                  child: Container(
                                    color: Colors.black.withValues(alpha: 0.72),
                                    padding: const EdgeInsets.symmetric(horizontal: 16),
                                    child: Center(child: SingleChildScrollView(child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        const CircularProgressIndicator(color: Colors.white),
                                        const SizedBox(height: 12),
                                        Text(
                                          _aiStatus ??
                                              _tr('Analiza AI…',
                                                  'AI analysis…'),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 14),
                                        ),
                                      ],
                                    ))),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),

                      // ── What the scan costs and what it needs ──────────────────────
                      if (!_aiBusy && _aiStatus != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                          child: Text(_aiStatus!, style: Theme.of(context).textTheme.bodyMedium),
                        ),
                      if (_preview != null && _lastScan == null && !_aiBusy)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                          child: SizedBox(width: double.infinity, child: FilledButton.icon(
                            key: const Key('scan-local-dimensions'),
                            onPressed: _restoring || _choosingPhoto ? null : _readOffline,
                            icon: const Icon(Icons.offline_bolt_outlined),
                            label: Text(_tr('Wymiary offline', 'Offline dimensions')),
                          )),
                        ),
                      if (!_needsSave && _lastScan == null) _scanBudgetStrip(),

                      // ── Before the first scan: where the photo goes, and that the
                      //    result has to be checked ────────────────────────────────────
                      if (_lastScan == null && !_aiBusy) _scanPrivacyNote(),

                      // ── Title block strip from AI (line number, class, material…) ──
                      if (_lastScan != null) ...[
                        _TitleBlockStrip(scan: _lastScan!, tr: _tr,
                            reading: _readingFor(_stored?.row)),
                        if (!_needsSave) _scanBudgetStrip(),
                      ],

                      // ── Project name ───────────────────────────────────────────────
                      Container(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                        color: Theme.of(context).colorScheme.surface,
                        child: TextField(
                          controller: _projectName,
                          onChanged: (_) => setState(() {}),
                          // P1-13: cap project name length and strip newlines so the
                          // value is safe for clipboard, PDF watermark and AI prompts.
                          maxLength: 80,
                          inputFormatters: [
                            FilteringTextInputFormatter.deny(RegExp(r'[\r\n]')),
                          ],
                          decoration: InputDecoration(
                            isDense: true,
                            counterText: '',
                            labelText: _tr('Nazwa rurociągu', 'Pipe run name'),
                            hintText:
                                _tr('np. 6"-CWS-1234', 'e.g. 6"-CWS-1234'),
                            prefixIcon:
                                const Icon(Icons.label_outline, size: 18),
                          ),
                        ),
                      ),

                      if (_nameDirty)
                        Align(alignment: Alignment.centerRight, child: TextButton.icon(
                          icon: const Icon(Icons.save_outlined),
                          label: Text(_tr('Zapisz nazwę w archiwum', 'Save name in archive')),
                          onPressed: _renaming || _aiBusy || _restoring ? null : _saveReadingName,
                        )),

                      // ── What was read, and the one way to a cut list ───────────────
                      // This screen shows the drawing's dimensions as read, never a
                      // "CUT": a cut length needs the fittings' take-outs, the root gap
                      // and the blocks on uncertain values — the review screen computes
                      // all of that through the one engine.
                      SizedBox(
                        height: (viewport.maxHeight * .45).clamp(240.0, 600.0),
                        child: _resultsPanel(pinnedReview: pinnedReview),
                      ),
                    ],
                  ),
                ))),
      ),
    );
  }
}

// ── Empty state ──────────────────────────────────────────────────────────────

class _PickEmpty extends StatelessWidget {
  final VoidCallback onPick;
  final String Function(String, String) tr;
  const _PickEmpty({required this.onPick, required this.tr});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.image_search, size: 48,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            tr('Wybierz zdjęcie izometryku',
                'Pick a photo of the isometric'),
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 14),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: onPick,
            icon: const Icon(Icons.photo_camera_outlined),
            label: Text(tr('Wybierz zdjęcie', 'Choose photo')),
          ),
        ],
      ),
    );
  }
}

// ── Image viewer with zoom/pan ───────────────────────────────────────────────

class _ImageViewer extends StatelessWidget {
  final ImageProvider image;
  final TransformationController viewer;
  final VoidCallback onChange;
  final VoidCallback? onRestore;
  final VoidCallback onOpen;
  final VoidCallback onResetZoom;
  final String Function(String, String) tr;
  const _ImageViewer({
    required this.image,
    required this.viewer,
    required this.onChange,
    required this.onRestore,
    required this.onOpen,
    required this.onResetZoom,
    required this.tr,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: InteractiveViewer(
            transformationController: viewer,
            minScale: 0.5,
            maxScale: 8.0,
            child: Center(
              child: Image(
                image: image,
                fit: BoxFit.contain,
                semanticLabel: tr('Zdjęcie izometryku', 'Isometric drawing photo'),
                frameBuilder: (_, child, frame, sync) => frame != null || sync
                    ? child
                    : Center(child: Text(
                        tr('Wczytuję zdjęcie…', 'Loading photo…'),
                        key: const Key('iso-photo-loading'),
                        textAlign: TextAlign.center,
                      )),
                errorBuilder: (context, error, stack) => SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(tr('Nie udało się odczytać tego zdjęcia.',
                        'This photo could not be opened.'),
                        textAlign: TextAlign.center, style: const TextStyle(color: _kSec)),
                    TextButton(
                      key: const Key('iso-restore-photo'),
                      style: TextButton.styleFrom(foregroundColor: _kOrange),
                      onPressed: onRestore ?? onChange,
                      child: Text(onRestore != null
                          ? tr('Przywróć zdjęcie', 'Restore photo')
                          : tr('Wybierz inne zdjęcie', 'Choose another photo')),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.fit_screen_outlined),
                tooltip: tr('Resetuj zoom', 'Reset zoom'),
                onPressed: onResetZoom,
              ),
              IconButton(
                key: const Key('iso-open-preview'),
                tooltip: tr('Pełny ekran', 'Full screen'),
                icon: const Icon(Icons.fullscreen),
                onPressed: onOpen,
              ),
              Expanded(child: Align(alignment: Alignment.centerRight, child: TextButton.icon(
                icon: const Icon(Icons.swap_horiz),
                onPressed: onChange,
                label: Text(onRestore != null
                    ? tr('Nowy skan', 'New scan')
                    : tr('Zmień zdjęcie', 'Change photo')),
              ))),
            ],
          ),
        ),
      ],
    );
  }
}

// ── Title-block strip shown below the photo after a successful AI scan ──────

class _TitleBlockStrip extends StatelessWidget {
  final AiScanResult scan;
  final String Function(String, String) tr;
  final StoredIsoReading? reading;
  const _TitleBlockStrip({required this.scan, required this.tr, this.reading});

  @override
  Widget build(BuildContext context) {
    final tb = reading?.titleBlock ?? scan.titleBlock;
    final notice = reading?.notice(context);
    final chips = <(String, String)>[
      if (tb.drawingNumber != null) (tr('Rysunek', 'Drawing'), tb.drawingNumber!),
      if (tb.revision != null) (tr('Rewizja', 'Revision'), tb.revision!),
      if (tb.sheet != null) (tr('Arkusz', 'Sheet'), tb.sheet!),
      if (tb.lineNumber != null) (tr('Linia', 'Line'), tb.lineNumber!),
      if (tb.pipeClass != null) (tr('Klasa', 'Class'), tb.pipeClass!),
      if (tb.material != null) (tr('Materiał', 'Material'), tb.material!),
      if (tb.schedule != null)
        ('Sch', tb.schedule!.replaceFirst(
          RegExp(r'^sch(?:edule)?\.?\s*(?=\d)', caseSensitive: false), '')),

      if (tb.designPressure != null) ('P', tb.designPressure!),
      if (tb.designTemperature != null) ('T', tb.designTemperature!),
      if (tb.fluidService != null) (tr('Medium', 'Fluid'), tb.fluidService!),
      if (tb.insulationThickness != null)
        (tr('Izol.', 'Insul.'), tb.insulationThickness!),
    ];
    if (chips.isEmpty && notice == null) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          if (notice != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(notice, style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: reading!.invalidReview ? Theme.of(context).colorScheme.error
                      : Theme.of(context).colorScheme.onSurfaceVariant)),
            ),
          for (final entry in chips)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.secondary.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Theme.of(context).colorScheme.secondary.withValues(alpha: .35)),
              ),
              child: Text.rich(TextSpan(children: [
                TextSpan(text: '${entry.$1}: ', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                TextSpan(text: entry.$2, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
              ]), style: const TextStyle(fontSize: 12,fontWeight: FontWeight.w700)),
            ),
        ],
      ),
    );
  }
}

// ── AI review sub-widgets ────────────────────────────────────────────────────

class _StdPill extends StatelessWidget {
  final AiScanResult result;
  final String Function(String, String) tr;
  const _StdPill({required this.result, required this.tr});

  @override
  Widget build(BuildContext context) {
    final bits = <String>[];
    if (result.drawingStandard != 'unknown') {
      bits.add(result.drawingStandard);
    }
    if (result.sizeNotation != 'unknown') bits.add(result.sizeNotation);
    if (bits.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: _kOrange.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _kOrange.withValues(alpha: 0.4)),
      ),
      child: Text(
        bits.join(' · '),
        style: const TextStyle(
            color: _kOrange, fontSize: 10, fontWeight: FontWeight.w800),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  final int? count;
  const _SectionLabel({required this.text, this.count});
  @override
  Widget build(BuildContext context) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          text.toUpperCase(),
          style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 1),
        ),
        if (count != null) ...[
          const SizedBox(width: 6),
          Text('($count)',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 11)),
        ],
      ],
    );
  }
}

/// "The AI needs a take-out" with the offline ASME value, for information:
/// the take-out itself is set (and its CUT computed) on the review screen.
class _MissingInputRow extends StatelessWidget {
  final AiNeedsInput need;
  final String Function(String, String) tr;
  final AiScanResult scan;
  const _MissingInputRow({required this.need, required this.tr, required this.scan});

  @override
  Widget build(BuildContext context) {
    final suggested = scan.tableHintFor(need);
    final dn = need.guessDn();
    final id = need.componentId?.trim() ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.help_outline, color: _kOrange, size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text([if (id.isNotEmpty) id, need.ask].join(' · '),
                    style: const TextStyle(
                        color: Color(0xFF203039),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.35)),
              ),
            ],
          ),
          if (need.hint != null) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 22),
              child: Text(need.hint!,
                  style: const TextStyle(
                      color: _kMuted, fontSize: 11, height: 1.3)),
            ),
          ],
          if (suggested != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFE7F4F0),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('Oś do czoła · $suggested mm', 'Centre to end · $suggested mm'),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: _kOrange)),
                Text('DN$dn · ${need.is45 ? 45 : 90}° ${need.isShortRadius ? "SR" : "LR"} · ASME B16.9',
                    style: const TextStyle(fontSize: 13, color: _kSec)),
                const SizedBox(height: 4),
                Text(need.isLongRadius || need.isShortRadius
                    ? tr('Porównaj z kartą kolana przed zatwierdzeniem.',
                        'Check the fitting sheet before confirming.')
                    : tr('Przyjęto długi promień. Sprawdź typ kolana.',
                        'Long radius assumed. Check the elbow type.'),
                    style: const TextStyle(fontSize: 12, color: _kSec)),
              ]),
            ),
          ] else if (!scan.isHygienic && need.type == 'takeout') ...[
            const SizedBox(height: 8),
            Text(tr('Sprawdź wymiar w dokumentacji elementu.',
                'Check the dimension on the fitting sheet.'),
                style: const TextStyle(color: _kRed, fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ],
      ),
    );
  }
}

/// One dimension as the AI read it: the drawing's number (ISO) and how sure
/// the model was. Deliberately no CUT — see [_IsoScannerScreenState].
class _ReadDimensionRow extends StatelessWidget {
  final int index;
  final AiSegment segment;
  final String Function(String, String) tr;
  const _ReadDimensionRow({
    required this.index,
    required this.segment,
    required this.tr,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final raw = segment.rawDimension?.trim();
    final mm = segment.dimensionMm;
    final hasRaw = raw != null && raw.isNotEmpty;
    final hasMm = mm != null && mm.isFinite;
    final normalized = hasMm ? decimalInputText(mm).replaceFirst(RegExp(r'\.0$'), '') : null;
    final samePlainMm = hasRaw && hasMm && parseDecimal(raw) == mm;
    final showConversion = hasRaw && hasMm && !samePlainMm &&
        !RegExp(r'\bmm\b',caseSensitive:false).hasMatch(raw);
    final shown = hasRaw ? raw : normalized ?? '—';
    final (Color c, String conf) = switch (segment.confidence) {
      AiConfidence.high => (colors.onSurfaceVariant, tr('pewny', 'sure')),
      AiConfidence.medium => (Theme.of(context).brightness == Brightness.dark ? const Color(0xFFFFCE78) : const Color(0xFF80580D), tr('średnio pewny', 'medium')),
      _ => (colors.error, tr('niepewny', 'unsure')),
    };
    final compact = MediaQuery.sizeOf(context).width < 380 &&
        MediaQuery.textScalerOf(context).scale(12) >= 16;
    final confidence = Text(conf,
        style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w700));
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Row(
        children: [
          Text('$index.',
              style: TextStyle(
                  color: colors.secondary, fontSize: 13, fontWeight: FontWeight.w800)),
          const SizedBox(width: 10),
          Text('ISO ',
              style: TextStyle(
                  color: colors.onSurfaceVariant, fontSize: 12, fontWeight: FontWeight.w700)),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
                Text(shown, style: TextStyle(color: colors.onSurface, fontSize: 15, fontWeight: FontWeight.w800)),
                if (samePlainMm || (!hasRaw && hasMm)) Text('mm', style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13)),
              ]),
              if (compact) confidence,
              if (showConversion) Text('$normalized mm', style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13)),
            ],
          )),
          const SizedBox(width: 6),
          if (!compact) confidence,
        ],
      ),
    );
  }
}

class _WeldRow extends StatelessWidget {
  final AiComponent w;
  const _WeldRow({required this.w});
  @override
  Widget build(BuildContext context) {
    final isField = w.isField == true || w.type == 'fieldWeld';
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: _kBorder),
      ),
      child: Row(
        children: [
          Icon(
            isField ? Icons.flag_circle : Icons.circle_outlined,
            size: 14,
            color: isField ? _kRed : _kBlue,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              [
                if (w.weldNo != null) w.weldNo,
                if (w.weldType != null) w.weldType!,
                if (w.weldPosition != null) 'pos. ${w.weldPosition}',
                if (w.throatA != null) 'a${w.throatA}',
                if (w.weldNde != null) 'NDE: ${w.weldNde}',
                if (w.weldPwht == true) 'PWHT',
              ].whereType<String>().join('  ·  '),
              style:
                  const TextStyle(color: Color(0xFF203039), fontSize: 12),
            ),
          ),
          if (isField)
            Text('FW',
                style: TextStyle(
                    color: _kRed,
                    fontSize: 10,
                    fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }
}
