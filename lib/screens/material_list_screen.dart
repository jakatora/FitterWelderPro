import '../widgets/local_record_scope.dart';
import '../widgets/workshop_app_bar.dart';
import '../utils/decimal_input_text.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:share_plus/share_plus.dart';

import '../database/component_library_dao.dart';
import '../database/project_dao.dart';
import '../database/segment_dao.dart';
import '../i18n/app_language.dart';
import '../models/material_item.dart';
import '../models/project.dart';
import '../database/component_heat_dao.dart';
import '../services/heat_traceability.dart' show HeatReportRow;
import '../services/material_list_builder.dart';
import '../utils/clipboard_helper.dart';
import '../utils/haptic.dart';
import '../widgets/help_button.dart';
import '../theme/app_theme.dart' show kTextMut;

// ── Tekst BOM (wiersz na ekranie, kopiowanie, udostępnianie) ────────────────
// Pure functions of (item, language) so the on-screen row, the long-press
// copy of one row and the "copy all" / "share" of the whole list can never
// disagree — and can be checked without a widget tree.

/// Chip / line label for [item]'s category. PIPE and the kind-only fittings
/// are localised; library codes (ELB90, TEE…) are shop-floor standard and
/// stay as they are.
String bomCategoryLabel(MaterialItem item, {required bool english}) {
  if (item.category == 'PIPE') return english ? 'PIPE' : 'RURA';
  if (item.endKind != null) return english ? 'FITTING' : 'KSZT.';
  return item.category;
}

/// Row description in the active language. Library fittings keep their
/// library label; fittings known only by their end kind (ISO-scanner
/// projects, deleted library entries) say what is known and what is not.
String bomDescription(MaterialItem item, {required bool english}) {
  if (item.category == 'PIPE') {
    // The builder writes an English "Pipe Ø…" label; the PL screen says Rura.
    return english || !item.description.startsWith('Pipe ')
        ? item.description
        : 'Rura ${item.description.substring(5)}';
  }
  if (item.fitting != null) return item.fitting!.describe(english);
  final kind = item.endKind;
  if (kind == null) return item.description;
  final axial = kind == 'axial';
  final dia =
      item.diameterMm == null ? '' : ' Ø${decimalInputText(item.diameterMm!)}';
  final t = item.takeoutMm;
  final takeout = axial && t != null && t > 0
      ? (english
          ? ' · C-E ${t.toStringAsFixed(1)} mm'
          : ' · do osi ${t.toStringAsFixed(1)} mm')
      : '';
  final what = axial
      ? (english ? 'Axial fitting (elbow / tee)' : 'Kształtka osiowa (kolano / trójnik)')
      : (english
          ? 'Fitting with body (flange / valve / reducer)'
          : 'Kształtka z korpusem (kołnierz / zawór / redukcja)');
  final why = item.libraryEntryMissing
      ? (english ? 'deleted from the component library' : 'usunięta z biblioteki komponentów')
      : (english
          ? 'type unknown (scanned project), check the drawing'
          : 'typ nieznany (projekt ze skanu), sprawdź rysunek');
  return '$what$dia$takeout — $why';
}

/// `3.500 m` for pipes, `4 szt.` / `4 pcs` / `1 pc` for fittings.
String bomLengthText(MaterialItem item) {
  final mm = item.totalLengthMm ?? 0;
  // Guard against NaN/Infinity propagating from upstream aggregations —
  // on the shop floor "NaN m" is unreadable through gloves and noise.
  if (!mm.isFinite) return '— m';
  final metres = ((mm * 10).round() / 10000).toStringAsFixed(4);
  return '${metres.endsWith("0") ? metres.substring(0, metres.length - 1) : metres} m';
}

/// `2 sztangi × 6000 mm` — what to take from the rack for a PIPE row, from
/// the cut-list nesting (kerf included); null when the stock is unknown.
String? bomBarsText(MaterialItem item, {required bool english}) {
  final bars = item.bars;
  final stock = item.stockLengthMm;
  if (item.category != 'PIPE' || bars == null || stock == null) return null;
  final s = decimalInputText(stock).replaceFirst(RegExp(r'\.0$'), '');
  if (english) return '${bars == 1 ? '1 bar' : '$bars bars'} × $s mm';
  final mod10 = bars % 10;
  final mod100 = bars % 100;
  final word = bars == 1
      ? 'sztanga'
      : (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14))
          ? 'sztangi'
          : 'sztang';
  return '$bars $word × $s mm';
}

/// Quantity as the storeroom line carries it: for a pipe the net length AND
/// the bars the cut list needs (`3.000 m netto · 1 sztanga × 6000 mm`) — the
/// net sum alone undercounted the order by the kerf and the offcuts; for a
/// fitting `4 szt.` / `4 pcs` / `1 pc`.
String bomQuantityText(MaterialItem item, {required bool english}) {
  if (item.category == 'PIPE') {
    final len = bomLengthText(item);
    final bars = bomBarsText(item, english: english);
    if (bars == null) return len;
    return english ? '$len net · $bars' : '$len netto · $bars';
  }
  final qty = item.quantity ?? 0;
  if (!english) return '$qty szt.';
  return qty == 1 ? '1 pc' : '$qty pcs';
}

String bomPipeDetails(MaterialItem item, {required bool english, String separator = ' · '}) {
  final mass = item.netMassKg;
  final density = item.densityKgM3;
  final joins = item.joiningWelds;
  return [
    if (mass != null && density != null)
      '${item.materialGroup} · ${english ? "Net pipe" : "Rura netto"} ≈ ${mass.toStringAsFixed(2)} kg '
      '(${density.toStringAsFixed(0)} kg/m³)',
    if (joins > 0)
      '${english ? "Additional joining welds" : "Dodatkowe spoiny łączące"}: $joins',
  ].join(separator);
}

/// One BOM line as the storeroom reads it: `KAT - opis - ilość`.
String bomLine(MaterialItem item, {required bool english}) {
  final details = bomPipeDetails(item, english: english);
  return '${bomCategoryLabel(item, english: english)} - '
      '${bomDescription(item, english: english)} - '
      '${bomQuantityText(item, english: english)}'
      '${details.isEmpty ? "" : " · $details"}';
}

/// The whole BOM as plain text for the clipboard / share sheet.
///
/// A non-empty [identity] (line / ISO / revision / client / class) goes on
/// the line under the title, so the storeroom knows which drawing to pull.
///
/// [heatRows] (heat numbers recorded for the project) follow under their own
/// heading, so the storeroom and QC get the traceability with the order.
String buildBomText({
  required List<MaterialItem> items,
  required String? projectName,
  required bool english,
  ProjectIdentity? identity,
  List<HeatReportRow> heatRows = const [],
}) {
  final title = english ? 'Material list (BOM)' : 'Lista materiałowa (BOM)';
  final buf = StringBuffer(
      projectName == null || projectName.isEmpty ? title : '$title — $projectName');
  buf.writeln();
  if (identity != null && identity.isNotEmpty) {
    buf.writeln(identity.summary(english: english));
  }
  for (final item in items) {
    buf.writeln(bomLine(item, english: english));
  }
  if (heatRows.isNotEmpty) {
    buf.writeln();
    buf.writeln(english ? 'Heat numbers:' : 'Numery wytopów:');
    for (final r in heatRows) {
      buf.writeln(r.line);
    }
  }
  return buf.toString();
}

// P1-35: category-coded chip colors promoted to top-level const literals so
// the per-row build doesn't allocate a new Color each frame. Muted alphas keep
// the chip readable on the dark BOM background but still distinguishable
// through gloves + sunlight on the shop floor.
const Color _kPipeChipBg = Color(0x332D7BD7); // blue tint
const Color _kPipeChipFg = Color(0xFF7FB1FF);
const Color _kElbowChipBg = Color(0x33E08A2A); // orange tint
const Color _kElbowChipFg = Color(0xFFFFB066);
const Color _kTeeChipBg = Color(0x3328A050); // green tint
const Color _kTeeChipFg = Color(0xFF6FD592);
const Color _kValveChipBg = Color(0x33C94D4D); // red tint
const Color _kValveChipFg = Color(0xFFFF8B8B);
const Color _kDefaultChipBg = Color(0x33555F7A);
const Color _kDefaultChipFg = Color(0xFFB4BCD4);

// P1-35: tabular figures on every number in the BOM so "1.500" vs "12.345"
// columns align — dot/comma confusion is an order-of-magnitude error in the
// fabrication shop. Hoisted to const so itemBuilder doesn't rebuild the style.
const TextStyle _kTrailingStyle = TextStyle(
  fontSize: 14,
  fontWeight: FontWeight.w700,
  fontFeatures: [FontFeature.tabularFigures()],
);
const TextStyle _kMetaStyle = TextStyle(
  fontSize: 12,
  fontFeatures: [FontFeature.tabularFigures()],
);

class MaterialListScreen extends StatelessWidget {
  final String projectId;

  /// Test seam: a builder over fake DAOs. Production passes nothing and gets
  /// the SQLite-backed builder.
  final MaterialListBuilder? builder;

  const MaterialListScreen({super.key, required this.projectId, this.builder});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _MaterialListBody(projectId: projectId, session: session, builder: builder),
      );
}

class _MaterialListBody extends StatefulWidget {
  const _MaterialListBody({required this.projectId, required this.session, this.builder});
  final String projectId;
  final LocalRecordSession session;
  final MaterialListBuilder? builder;

  @override
  State<_MaterialListBody> createState() => _MaterialListScreenState();
}

class _MaterialListScreenState extends State<_MaterialListBody> {
  late final MaterialListBuilder _builder;
  bool _loading = true;
  // True when the screen was opened without a project id — the empty state
  // then says so instead of "add segments", which would be a dead end.
  bool _missingPid = false;
  List<MaterialItem> _items = [];
  // Heat numbers of the project (v23), appended to the copied / shared BOM.
  List<HeatReportRow> _heatRows = const [];
  // Title line of the copied / shared BOM, so the storeroom knows which job
  // the list belongs to. Null when the project has no name.
  String? _projectName;
  // Line / ISO / revision / client / class of the project (schema v22) — shown
  // above the list and under the title of the copied / shared BOM.
  ProjectIdentity? _identity;
  // Anchor for the iPad share popover.
  final _shareButtonKey = GlobalKey();
  bool _shareInFlight = false;

  @override
  void initState() {
    super.initState();
    _builder = widget.builder ??
        MaterialListBuilder(
          SegmentDao(captureOwner: widget.session.captureOwner),
          ComponentLibraryDao(captureOwner: widget.session.captureOwner),
          ProjectDao(captureOwner: widget.session.captureOwner),
          ComponentHeatDao(captureOwner: widget.session.captureOwner),
        );
    _load();
  }

  bool get _english => context.language == AppLanguage.en;

  /// "Kopiuj całość": the whole BOM (one line per row, project in the title)
  /// to the clipboard — until now only single rows could be copied, by long
  /// press, one at a time.
  Future<void> _copyAll() async {
    if (_items.isEmpty) return;
    final text = buildBomText(
      items: _items,
      projectName: _projectName,
      english: _english,
      identity: _identity,
      heatRows: _heatRows,
    );
    final done = context.tr(
      pl: 'Skopiowano listę materiałową (${_items.length} poz.)',
      en: 'Material list copied (${_items.length} rows)',
    );
    await copyToClipboard(context, text, confirmationLabel: done);
  }

  /// "Udostępnij": the whole BOM through the OS share sheet (SMS, mail,
  /// messenger to the storeroom).
  Future<void> _shareAll() async {
    if (_items.isEmpty || _shareInFlight) return;
    _shareInFlight = true;
    final english = _english;
    final text = buildBomText(
      items: _items,
      projectName: _projectName,
      english: english,
      identity: _identity,
      heatRows: _heatRows,
    );
    final title = english ? 'Material list (BOM)' : 'Lista materiałowa (BOM)';
    final failed = context.tr(
      pl: 'Nie udało się udostępnić listy',
      en: 'Could not share the list',
    );
    final box = _shareButtonKey.currentContext?.findRenderObject();
    final origin = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    try {
      await Haptic.tap();
      await Share.share(
        text,
        subject: _projectName == null ? title : '$title — $_projectName',
        sharePositionOrigin: origin,
      );
    } catch (e, st) {
      debugPrint('material_list share failed: $e\n$st');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('$failed: $e'),
          behavior: SnackBarBehavior.floating,
        ));
    } finally {
      _shareInFlight = false;
    }
  }

  /// Loads (or reloads) the BOM. When [isRefresh] is true the previous list
  /// is kept rendered while we work (P2-08 — pull-to-refresh shouldn't blank
  /// the shop-floor BOM the welder is reading from), and on success we fire a
  /// short "Zaktualizowano BOM (N pozycji)" SnackBar. On failure the last
  /// list stays on screen with a "showing saved data" toast.
  Future<void> _load({bool isRefresh = false}) async {
    if (!isRefresh) {
      setState(() => _loading = true);
    }
    try {
      final pid = widget.projectId;
      _missingPid = pid.isEmpty;
      final items = pid.isEmpty
          ? <MaterialItem>[]
          : await _builder.buildForProject(pid);
      if (!mounted) return;
      // Best effort: the BOM is still useful without a title or heats.
      String? projectName;
      ProjectIdentity? identity;
      var heatRows = const <HeatReportRow>[];
      if (pid.isNotEmpty) {
        try {
          projectName = await _builder.projectName(pid);
          identity = await _builder.projectIdentity(pid);
          heatRows = await _builder.heatReport(pid, english: _english);
        } catch (e) {
          debugPrint('material_list projectName failed: $e');
        }
        if (!mounted) return;
      }
      setState(() {
        _items = items;
        _projectName = projectName;
        _identity = identity;
        _heatRows = heatRows;
        _loading = false;
      });
      // P2-08: on refresh confirm with a short toast — without it the welder
      // can't tell whether a pull-to-refresh actually re-ran the builder
      // (silent success on identical data == "is this thing broken?").
      if (isRefresh && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(context.tr(
                pl: 'Zaktualizowano BOM (${items.length} pozycji)',
                en: 'BOM refreshed (${items.length} items)',
              )),
              duration: const Duration(seconds: 3),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
    } catch (e, st) {
      debugPrint('material_list _load failed: $e\n$st');
      if (!mounted) return;
      if (isRefresh) {
        // P2-08: keep the previously-rendered list visible and flag it as
        // stale. Welder still sees the last-known BOM (better than a blank
        // page mid-job) but the SnackBar tells them the refresh failed.
        setState(() => _loading = false);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(context.tr(
                pl: 'Nie udało się odświeżyć — pokazuję zapisane dane.',
                en: 'Refresh failed — showing saved data.',
              )),
              duration: const Duration(seconds: 7),
              behavior: SnackBarBehavior.floating,
              action: SnackBarAction(
                label: context.tr(pl: 'Ponów', en: 'Retry'),
                onPressed: () => _load(isRefresh: true),
              ),
            ),
          );
      } else {
        setState(() {
          _loading = false;
          _items = [];
        });
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(context.tr(
                pl: 'Nie udało się wczytać listy materiałowej.',
                en: 'Failed to load material list.',
              )),
              duration: const Duration(seconds: 7),
              behavior: SnackBarBehavior.floating,
              action: SnackBarAction(
                label: context.tr(pl: 'Ponów', en: 'Retry'),
                onPressed: _load,
              ),
            ),
          );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Labels, descriptions and quantities come from the bom* functions above
    // (PIPE and kind-only fittings localised; library codes such as ELB90 /
    // TEE are shop-floor standard and stay as-is across PL/EN).
    final english = _english;
    final hasItems = !_loading && _items.isNotEmpty;
    final identity = _identity;
    final identityLine = identity == null || identity.isEmpty
        ? null
        : identity.summary(english: english);

    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(MediaQuery.sizeOf(context).width < 480
            ? context.tr(pl: 'Lista materiałowa', en: 'Material list')
            : context.tr(pl: 'Lista materiałowa (BOM)', en: 'Material list (BOM)')),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_all_outlined),
            tooltip: context.tr(pl: 'Kopiuj całość', en: 'Copy all'),
            onPressed: hasItems ? _copyAll : null,
          ),
          IconButton(
            key: _shareButtonKey,
            icon: const Icon(Icons.share_outlined),
            tooltip: context.tr(pl: 'Udostępnij', en: 'Share'),
            onPressed: hasItems ? _shareAll : null,
          ),
          HelpButton(help: kHelpMaterialList),
        ],
      ),
      body: WorkspaceBody(maxWidth: 900, child: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _missingPid
                              ? Icons.folder_off_outlined
                              : Icons.inventory_2_outlined,
                          size: 56,
                          // P3: dark-theme contrast — black38 empty-state icon
                          // was invisible on the dark background; muted slate.
                          color: kTextMut,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _missingPid
                              ? context.tr(
                                  pl: 'Brak projektu — otwórz BOM z poziomu konkretnego projektu.',
                                  en: 'No project selected — open BOM from a specific project.',
                                )
                              : context.tr(
                                  pl: 'Brak danych (dodaj segmenty).',
                                  en: 'No data yet. Add segments first.',
                                ),
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 16),
                        // First-time coaching: BOM is auto-built from segments, but a
                        // brand-new user lands here from the project menu without ever
                        // seeing the ISO notebook — show them where pipes/elbows come from.
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.amber.withValues(alpha: 0.35)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.lightbulb_outline, size: 14, color: Colors.amber),
                                  const SizedBox(width: 6),
                                  Text(
                                    context.tr(pl: 'Spróbuj tego', en: 'Try this'),
                                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.5),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                context.tr(
                                  pl: 'Wróć do projektu i dodaj segmenty przyciskiem „Dodaj segment”. Lista materiałowa zbuduje się sama z rur i kształtek segmentów.',
                                  en: 'Go back to the project and add segments with "Add segment". The BOM builds itself from their pipes and fittings.',
                                ),
                                style: const TextStyle(fontSize: 12, height: 1.3),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              // P2-08: wrap the list in a RefreshIndicator so a gloved pull-down
              // gesture re-runs the builder. The empty-state column above is NOT
              // wrapped — pulling on empty would be confusing and the "Wyczyść
              // filtr" / "Try this" CTAs are the explicit recovery paths.
              : RefreshIndicator(
                  onRefresh: () => _load(isRefresh: true),
                  child: ListView.separated(
                    // Always-scrollable so the RefreshIndicator works even when
                    // the list is short enough to not overflow the viewport.
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: _items.length + (identityLine == null ? 0 : 1),
                    separatorBuilder: (_, __) => const Divider(height: 0),
                    itemBuilder: (context, index) {
                      // Line / ISO / revision / client / class above the
                      // rows (schema v22): the storeroom pulls the drawing
                      // by them.
                      if (identityLine != null && index == 0) {
                        return Padding(
                          key: const ValueKey('bom-identity'),
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: Text(
                            identityLine,
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        );
                      }
                      final i = identityLine == null ? index : index - 1;
                      final it = _items[i];
                      final isPipe = it.category == 'PIPE';
                      // PIPE: net metres on the right, bars to take from the
                      // rack (+ inches) under the description. Fittings: the
                      // piece count once, on the right — it used to be
                      // printed twice in the same row.
                      final trailingText = isPipe
                          ? bomLengthText(it)
                          : bomQuantityText(it, english: english);
                      final bars = bomBarsText(it, english: english);
                      final details = bomPipeDetails(it, english: english, separator: '\n');
                      final trailingDual = isPipe
                          ? [
                              if (bars != null) bars,
                              if (details.isNotEmpty) details,
                              if (it.totalLengthMm?.isFinite == true)
                                '${english ? "Net length" : "Długość netto"} · ${(it.totalLengthMm! / 25.4).toStringAsFixed(1)} in',
                            ].join('\n')
                          : null;
                      return _BomRow(
                        catLabel: bomCategoryLabel(it, english: english),
                        category: it.category,
                        description: bomDescription(it, english: english),
                        trailingText: trailingText,
                        trailingDual: trailingDual,
                        qtyText: null,
                        // P3-10: long-press copies "CAT - desc - trailing" so
                        // welder can paste a single BOM line straight into
                        // chat/SMS to the storeroom without re-typing through
                        // gloves. Same line format as "Kopiuj całość".
                        copyPayload: bomLine(it, english: english),
                      );
                    },
                  ),
                )),
    );
  }
}

/// P1-35: extracted const-friendly row so the itemBuilder doesn't rebuild the
/// chip + tabular-figure styles per scroll frame. Two-line layout:
///   row 1: [CAT chip]  description (2 lines, ellipsis)
///   row 2: qty · trailing · dual-unit note
/// Tabular figures on every numeric column so dot-vs-comma columns align —
/// the historical 12.345/1,500 confusion is an order-of-magnitude scrap risk.
class _BomRow extends StatelessWidget {
  final String catLabel;
  final String category;
  final String description;
  final String trailingText;
  final String? trailingDual;
  final String? qtyText;
  final String copyPayload;

  const _BomRow({
    required this.catLabel,
    required this.category,
    required this.description,
    required this.trailingText,
    required this.trailingDual,
    required this.qtyText,
    required this.copyPayload,
  });

  // Category → (bg, fg) chip color. PIPE blue / ELB orange / TEE green /
  // valve red / everything else neutral grey. Kept as a static fn rather
  // than a Map so the call-site stays const-friendly with no allocation.
  static (Color, Color) _chipColors(String cat) {
    if (cat == 'PIPE') return (_kPipeChipBg, _kPipeChipFg);
    if (cat.startsWith('ELB')) return (_kElbowChipBg, _kElbowChipFg);
    if (cat == 'TEE') return (_kTeeChipBg, _kTeeChipFg);
    if (cat.contains('VALVE') || cat.contains('VLV')) {
      return (_kValveChipBg, _kValveChipFg);
    }
    return (_kDefaultChipBg, _kDefaultChipFg);
  }

  @override
  Widget build(BuildContext context) {
    final (chipBg, darkInk) = _chipColors(category);
    final colors = Theme.of(context).colorScheme;
    final chipFg = colors.brightness == Brightness.dark ? darkInk : switch (category) {
      'PIPE' => const Color(0xFF12487C),
      'ELB90' || 'ELB45' => const Color(0xFF783900),
      'TEE' => const Color(0xFF125D2B),
      'VALVE' => const Color(0xFF862323),
      _ => const Color(0xFF354255),
    };
    final meta = _kMetaStyle.copyWith(color: colors.onSurfaceVariant, height: 1.45);

    // P1-09: Material+InkWell row with 48dp min-height tap target and haptic
    // on tap so gloved users get a confirmation that the tap landed even when
    // sunlight washes out the ripple.
    return RepaintBoundary(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          // Long-press copies the line; a plain tap does nothing, so it no
          // longer buzzes as if something had happened.
          onLongPress: () => copyToClipboard(context, copyPayload),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10),
              child: MediaQuery.sizeOf(context).width < 412 * MediaQuery.textScalerOf(context).scale(14) / 14
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(catLabel, style: TextStyle(color: chipFg, fontWeight: FontWeight.w700)),
                      Text(description, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 3),
                      Text(trailingText, style: _kTrailingStyle.copyWith(color: colors.onSurface)),
                      if (qtyText != null || trailingDual != null)
                        Text(qtyText ?? trailingDual!, style: meta),
                    ])
                  : Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  // Fixed-width category chip — keeps descriptions left-aligned
                  // across rows even when the code length differs (PIPE vs
                  // ELB90 vs TEE) so the welder's eye tracks a clean column.
                  Container(
                    width: 64 * MediaQuery.textScalerOf(context).scale(11) / 11,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 4),
                    decoration: BoxDecoration(
                      color: chipBg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: chipFg.withValues(alpha: 0.55)),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      catLabel,
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      softWrap: false,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.3,
                        color: chipFg,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Title + meta column. Two lines: description on top
                  // (truncates at 2 lines), then a meta strip with qty +
                  // dual-unit note in muted tabular-figure type.
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          description,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                          ),
                        ),
                        if (qtyText != null || trailingDual != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            // Meta line: piece-count for non-pipe rows;
                            // dual-unit (mm / in) for pipes. Both render in
                            // tabular figures so columns align scroll-to-scroll.
                            qtyText ?? trailingDual ?? '',
                            softWrap: true,
                            style: meta,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Trailing — primary number, right-aligned, fixed width so
                  // PIPE "12.345 m" and "1.500 m" line up on the decimal.
                  SizedBox(
                    width: 100 * MediaQuery.textScalerOf(context).scale(14) / 14,
                    child: Text(
                      trailingText,
                      textAlign: TextAlign.end,
                      style: _kTrailingStyle,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
