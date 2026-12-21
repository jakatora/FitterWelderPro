import 'package:flutter/material.dart';

import '../database/project_dao.dart';
import '../database/segment_dao.dart';
import '../i18n/app_language.dart';
import '../models/project.dart';
import '../models/segment.dart';
import '../services/bar_nesting.dart' show formatCutMm;
import '../services/pipe_cut_optimizer.dart';
import '../services/pipe_cut_optimizer_export.dart';
import '../theme/app_theme.dart';
import '../utils/decimal_input_text.dart';
import '../widgets/help_button.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/number_field.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

/// Optymalizator rozkroju rur 6 m / 12 m z istniejącej listy CUT.
class PipeCutOptimizerScreen extends StatelessWidget {
  const PipeCutOptimizerScreen({super.key, this.projectId});

  final String? projectId;

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _PipeCutOptimizerBody(
          key: ValueKey(projectId ?? 'pick'),
          projectId: projectId,
          session: session,
        ),
      );
}

class _PipeCutOptimizerBody extends StatefulWidget {
  const _PipeCutOptimizerBody({
    super.key,
    required this.projectId,
    required this.session,
  });

  final String? projectId;
  final LocalRecordSession session;

  @override
  State<_PipeCutOptimizerBody> createState() => _PipeCutOptimizerBodyState();
}

enum _StockChoice { m6, m12, custom }

class _PipeCutOptimizerBodyState extends State<_PipeCutOptimizerBody> {
  late final _projectDao = ProjectDao(captureOwner: widget.session.captureOwner);
  late final _segmentDao = SegmentDao(captureOwner: widget.session.captureOwner);

  bool _loading = true;
  String? _loadError;
  List<Project> _projects = const [];
  Project? _project;
  List<Segment> _segments = const [];

  _StockChoice _stockChoice = _StockChoice.m6;
  final _customStock = TextEditingController(text: '6000');
  final _kerf = TextEditingController(text: '3');
  final _allowance = TextEditingController(text: '0');
  final _remnantMin = TextEditingController(text: '300');

  PipeCutOptimizerResult? _result;
  String? _planError;
  bool _exporting = false;
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _loadGen++;
    _customStock.dispose();
    _kerf.dispose();
    _allowance.dispose();
    _remnantMin.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      if (widget.projectId == null) {
        final projects = await _projectDao.listAll();
        if (gen != _loadGen || !mounted || !widget.session.isCurrent) return;
        setState(() {
          _projects = projects;
          _loading = false;
        });
        return;
      }
      final project = await _projectDao.getById(widget.projectId!);
      final segments = project == null
          ? const <Segment>[]
          : await _segmentDao.listForProject(project.id);
      if (gen != _loadGen || !mounted || !widget.session.isCurrent) return;
      if (project == null) {
        setState(() {
          _loading = false;
          _loadError = context.tr(
              pl: 'Nie znaleziono projektu.', en: 'Project not found.');
        });
        return;
      }
      _applyProjectDefaults(project);
      setState(() {
        _project = project;
        _segments = segments;
        _loading = false;
      });
      _recompute();
    } catch (e) {
      if (gen != _loadGen || !mounted || !widget.session.isCurrent) return;
      setState(() {
        _loading = false;
        _loadError = context.tr(
            pl: 'Nie udało się wczytać listy cięć.',
            en: 'Could not load the cut list.');
      });
    }
  }

  void _applyProjectDefaults(Project project) {
    final stock = project.stockLengthMm;
    if (stock == kPipeStock6mMm) {
      _stockChoice = _StockChoice.m6;
    } else if (stock == kPipeStock12mMm) {
      _stockChoice = _StockChoice.m12;
    } else if (stock.isFinite && stock > 0) {
      _stockChoice = _StockChoice.custom;
      _customStock.text = decimalInputText(stock);
    }
    if (project.sawKerfMm.isFinite && project.sawKerfMm >= 0) {
      _kerf.text = decimalInputText(project.sawKerfMm);
    }
  }

  Future<void> _openProject(Project project) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PipeCutOptimizerScreen(projectId: project.id),
    ));
  }

  double? get _stockMm {
    switch (_stockChoice) {
      case _StockChoice.m6:
        return kPipeStock6mMm;
      case _StockChoice.m12:
        return kPipeStock12mMm;
      case _StockChoice.custom:
        return parseDecimal(_customStock.text);
    }
  }

  void _recompute() {
    final project = _project;
    if (project == null) return;
    final stock = _stockMm;
    final kerf = parseDecimal(_kerf.text);
    final allowance = parseDecimal(_allowance.text);
    final remnant = parseDecimal(_remnantMin.text);
    if (stock == null || kerf == null || allowance == null || remnant == null) {
      setState(() {
        _result = null;
        _planError = context.tr(
            pl: 'Sprawdź długość sztangi, rzaz, naddatek i próg resztki.',
            en: 'Check the stock length, kerf, allowance and remnant threshold.');
      });
      return;
    }
    try {
      final result = optimizePipeCuts(
        pieces: pipeCutsFromCutList(project: project, segments: _segments),
        settings: PipeCutOptimizerSettings(
          stockLengthMm: stock,
          kerfMm: kerf,
          endAllowanceMm: allowance,
          remnantMinMm: remnant,
        ),
      );
      setState(() {
        _result = result;
        _planError = result.skippedInvalid.isEmpty
            ? null
            : pipeCutOptimizerErrorText(
                PipeCutOptimizerException(PipeCutOptimizerErrorCode.invalidCuts,
                    result.skippedInvalid),
                english: context.language == AppLanguage.en,
                stockLengthMm: stock,
              );
      });
    } on PipeCutOptimizerException catch (e) {
      setState(() {
        _result = null;
        _planError = pipeCutOptimizerErrorText(
          e,
          english: context.language == AppLanguage.en,
          stockLengthMm: stock,
        );
      });
    }
  }

  String _projectTitle(Project p) {
    final name = p.name?.trim();
    if (name != null && name.isNotEmpty) return name;
    return context.tr(pl: 'Lista cięć', en: 'Cut list');
  }

  Future<void> _exportPdf() async {
    final project = _project;
    final result = _result;
    if (project == null || result == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      await exportPipeCutOptimizerPdf(
        projectName: _projectTitle(project),
        result: result,
        english: context.language == AppLanguage.en,
        canDeliver: () => mounted && widget.session.isCurrent,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
            pl: 'Nie udało się zapisać PDF.', en: 'Could not save the PDF.')),
      ));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportCsv() async {
    final project = _project;
    final result = _result;
    if (project == null || result == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final csv = buildPipeCutOptimizerCsv(
        projectName: _projectTitle(project),
        result: result,
        english: context.language == AppLanguage.en,
      );
      await sharePipeCutOptimizerCsv(
        csv: csv,
        projectName: _projectTitle(project),
        canShare: () => mounted && widget.session.isCurrent,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
            pl: 'Nie udało się zapisać CSV.', en: 'Could not save the CSV.')),
      ));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final picking = widget.projectId == null;
    return Scaffold(
      appBar: workshopAppBar(
        context,
        feedbackId: 'pipe_cut_optimizer',
        title: Text(context.tr(
            pl: 'Optymalizator rozkroju', en: 'Pipe cutting optimizer')),
        actions: [
          HelpButton(help: kHelpPipeCutOptimizer),
          if (!picking && _result != null) ...[
            IconButton(
              key: const ValueKey('pipe-cut-export-pdf'),
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: context.tr(pl: 'Eksportuj PDF', en: 'Export PDF'),
              onPressed: _exporting ? null : _exportPdf,
            ),
            IconButton(
              key: const ValueKey('pipe-cut-export-csv'),
              icon: const Icon(Icons.table_view_outlined),
              tooltip: context.tr(pl: 'Eksportuj CSV', en: 'Export CSV'),
              onPressed: _exporting ? null : _exportCsv,
            ),
          ],
        ],
      ),
      body: WorkspaceBody(
        maxWidth: 960,
        child: _loading
            ? const Center(child: CircularProgressIndicator(color: kArc))
            : _loadError != null
                ? Center(child: Text(_loadError!))
                : picking
                    ? _projectPicker()
                    : _planBody(),
      ),
    );
  }

  Widget _projectPicker() {
    if (_projects.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            context.tr(
              pl: 'Brak list cięć. Utwórz projekt w module Lista cięć, potem wróć tutaj.',
              en: 'No cut lists yet. Create a project in Cut list, then come back.',
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
      itemCount: _projects.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final p = _projects[i];
        return ListTile(
          key: ValueKey('pipe-cut-project-${p.id}'),
          tileColor: kCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: kBorder),
          ),
          title: Text(_projectTitle(p)),
          subtitle: Text(
              '${p.materialGroup} · Ø ${formatCutMm(p.diameterMm)} × ${formatCutMm(p.wallThicknessMm)}'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _openProject(p),
        );
      },
    );
  }

  Widget _planBody() {
    final project = _project!;
    final result = _result;
    return ListView(
      padding: EdgeInsets.fromLTRB(
          14, 14, 14, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        Text(_projectTitle(project),
            style: const TextStyle(
                fontSize: 18, fontWeight: FontWeight.w700, color: kText)),
        const SizedBox(height: 4),
        Text(
          context.tr(
            pl: 'Rozkrój z listy cięć. Odcinki dłuższe niż sztanga nie są dzielone.',
            en: 'Nesting from the cut list. Pieces longer than the bar are not split.',
          ),
          style: const TextStyle(fontSize: 13, color: kTextSec),
        ),
        const SizedBox(height: 14),
        _settingsCard(),
        const SizedBox(height: 12),
        if (_planError != null)
          Container(
            key: const ValueKey('pipe-cut-error'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF8E8E6),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: kFail.withValues(alpha: 0.35)),
            ),
            child: Text(_planError!,
                style: const TextStyle(color: kFail, height: 1.35)),
          ),
        if (result != null) ...[
          const SizedBox(height: 12),
          _summaryCard(result),
          const SizedBox(height: 12),
          for (final group in result.groups) ...[
            _groupCard(group),
            const SizedBox(height: 10),
          ],
        ],
      ],
    );
  }

  Widget _settingsCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.tr(pl: 'Sztanga', en: 'Stock bar'),
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                key: const ValueKey('pipe-cut-stock-6m'),
                label: const Text('6 m'),
                selected: _stockChoice == _StockChoice.m6,
                onSelected: (_) {
                  setState(() => _stockChoice = _StockChoice.m6);
                  _recompute();
                },
              ),
              ChoiceChip(
                key: const ValueKey('pipe-cut-stock-12m'),
                label: const Text('12 m'),
                selected: _stockChoice == _StockChoice.m12,
                onSelected: (_) {
                  setState(() => _stockChoice = _StockChoice.m12);
                  _recompute();
                },
              ),
              ChoiceChip(
                key: const ValueKey('pipe-cut-stock-custom'),
                label: Text(context.tr(pl: 'Własna', en: 'Custom')),
                selected: _stockChoice == _StockChoice.custom,
                onSelected: (_) {
                  setState(() => _stockChoice = _StockChoice.custom);
                  _recompute();
                },
              ),
            ],
          ),
          if (_stockChoice == _StockChoice.custom) ...[
            const SizedBox(height: 8),
            _mmField(
              key: const ValueKey('pipe-cut-custom-stock'),
              controller: _customStock,
              label: context.tr(
                  pl: 'Długość sztangi (mm)', en: 'Stock length (mm)'),
            ),
          ],
          const SizedBox(height: 10),
          _mmField(
            key: const ValueKey('pipe-cut-kerf'),
            controller: _kerf,
            label: context.tr(pl: 'Rzaz piły (mm)', en: 'Saw kerf (mm)'),
          ),
          const SizedBox(height: 8),
          _mmField(
            key: const ValueKey('pipe-cut-allowance'),
            controller: _allowance,
            label: context.tr(
                pl: 'Naddatek na czoło / obróbkę (mm)',
                en: 'End / machining allowance (mm)'),
          ),
          const SizedBox(height: 8),
          _mmField(
            key: const ValueKey('pipe-cut-remnant'),
            controller: _remnantMin,
            label: context.tr(
                pl: 'Resztka użyteczna od (mm)',
                en: 'Reusable remnant from (mm)'),
          ),
        ],
      ),
    );
  }

  Widget _mmField({
    required Key key,
    required TextEditingController controller,
    required String label,
  }) {
    return TextField(
      key: key,
      controller: controller,
      keyboardType: numberKeyboard(),
      inputFormatters: numberInputFormatters(),
      decoration: InputDecoration(labelText: label, isDense: true),
      onChanged: (_) => _recompute(),
    );
  }

  Widget _summaryCard(PipeCutOptimizerResult result) {
    return Container(
      key: const ValueKey('pipe-cut-summary'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr(
              pl: '${result.totalBars} szt. · odpad ${formatCutMm(result.wasteMm)} mm (${pipeCutCsvPct(result.wastePct)} %)',
              en: '${result.totalBars} bars · waste ${formatCutMm(result.wasteMm)} mm (${pipeCutCsvPct(result.wastePct)} %)',
            ),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 4),
          Text(
            context.tr(
              pl: 'Resztki użyteczne: ${formatCutMm(result.usableRemnantMm)} mm · ścinki: ${formatCutMm(result.scrapMm)} mm · rzaz: ${formatCutMm(result.kerfLossMm)} mm',
              en: 'Reusable remnants: ${formatCutMm(result.usableRemnantMm)} mm · scrap: ${formatCutMm(result.scrapMm)} mm · kerf: ${formatCutMm(result.kerfLossMm)} mm',
            ),
            style: const TextStyle(fontSize: 13, color: kTextSec),
          ),
        ],
      ),
    );
  }

  Widget _groupCard(PipeCutGroupPlan group) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Ø ${formatCutMm(group.diameterMm)} × ${formatCutMm(group.wallMm)} mm · ${group.material} · ${group.barCount}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < group.bars.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _barTile(group.bars[i], i + 1),
            ),
        ],
      ),
    );
  }

  Widget _barTile(PackedPipeBar bar, int number) {
    final pieces = bar.pieces.map((p) {
      final tag = (p.label == null || p.label!.isEmpty) ? '' : '${p.label}: ';
      return '$tag${formatCutMm(p.cutMm)}';
    }).join(' + ');
    final remnantLabel = bar.remnantUsable
        ? context.tr(pl: 'reszta użyteczna', en: 'reusable remnant')
        : context.tr(pl: 'ścinek', en: 'scrap');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(pl: 'Sztanga $number', en: 'Bar $number'),
          style: const TextStyle(fontWeight: FontWeight.w600, color: kArc),
        ),
        Text(pieces, style: const TextStyle(fontSize: 13, height: 1.35)),
        Text(
          context.tr(
            pl: 'Zostaje ${formatCutMm(bar.remainingMm)} mm · $remnantLabel · rzaz ${formatCutMm(bar.kerfLossMm)} mm',
            en: 'Left ${formatCutMm(bar.remainingMm)} mm · $remnantLabel · kerf ${formatCutMm(bar.kerfLossMm)} mm',
          ),
          style: const TextStyle(fontSize: 12, color: kTextMut),
        ),
      ],
    );
  }
}
