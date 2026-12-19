import '../widgets/workshop_app_bar.dart';
import '../widgets/workshop_calculation.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../database/passivation_dao.dart';
import '../domain/passivation/passivation_record.dart';
import '../domain/weld_journal/weld_dates.dart';
import '../i18n/app_language.dart';
import '../services/passivation_export.dart';
import '../services/welder_identity.dart';
import '../theme/app_theme.dart' show kArc, kOnArc;
import '../widgets/number_field.dart';
import '../utils/search_text.dart';
import '../widgets/field_caption.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/workspace_body.dart';

class _Step {
  final String pl;
  final String en;
  const _Step(this.pl, this.en);
}

// Post-weld surface treatment guide for stainless steel in food & pharma.
// This is a PROCESS guide — the steps, the order, the hazards — not a recipe:
// concentrations and dwell times always come from the product data sheet of
// the paste/bath actually used, and from the project specification.

const List<_Step> _pickling = [
  _Step(
      'Odtłuść spoinę i strefę wpływu ciepła — brak smaru, oleju, odcisków palców.',
      'Degrease the weld and heat-affected zone — no grease, oil or fingerprints.'),
  _Step(
      'Usuń luźne tlenki / żużel mechanicznie szczotką ze stali nierdzewnej (dedykowaną).',
      'Remove loose oxide / slag mechanically with a dedicated stainless brush.'),
  _Step(
      'Nałóż pastę trawiącą równomiernie na spoinę i przebarwienia (heat tint).',
      'Apply pickling paste evenly over the weld and the heat-tint band.'),
  _Step(
      'Odczekaj czas oddziaływania WG KARTY PRODUKTU — zależny od temperatury otoczenia.',
      'Leave for the dwell time PER THE DATA SHEET — depends on ambient temperature.'),
  _Step(
      'Spłucz obficie wodą demineralizowaną — usuń całą pastę, też od wewnątrz rury.',
      'Rinse thoroughly with demineralised water — remove all paste, inside the tube too.'),
  _Step(
      'Sprawdź: powierzchnia jednolicie matowa, bez przebarwień i śladów pasty.',
      'Check: surface uniformly matt, no tint and no paste residue left.'),
];

const List<_Step> _passivation = [
  _Step(
      'Powierzchnia czysta i sucha — po trawieniu i płukaniu, po obróbce '
          'mechanicznej albo (instalacje BPE) w obiegu chemicznym wg procedury.',
      'Surface clean and dry — after pickling and rinsing, after mechanical '
          'finishing or (BPE systems) by circulation per the procedure.'),
  _Step(
      'Nałóż środek pasywujący (kwas azotowy lub — bezpieczniejszy — kwas cytrynowy).',
      'Apply the passivation agent (nitric acid or — safer — citric acid).'),
  _Step('Odczekaj czas WG SPECYFIKACJI / karty produktu.',
      'Leave for the time PER THE SPECIFICATION / data sheet.'),
  _Step('Spłucz wodą demineralizowaną i wysusz czystym, niepylącym materiałem.',
      'Rinse with demineralised water and dry with a clean, lint-free cloth.'),
  _Step(
      'Wykonaj test pasywacji (np. ferroxyl / test wilgotnościowy) jeśli wymaga '
          'specyfikacja. Na powierzchniach produktowych pharma ferroxyl bywa '
          'zakazany (pozostałości) — sprawdź specyfikację. Zapisz zabieg w '
          'zakładce „Rejestr”.',
      'Run a passivation test (e.g. ferroxyl / humidity test) if the spec '
          'requires it. On pharma product-contact surfaces ferroxyl may be '
          'prohibited (residues) — check the spec. Record the treatment in the '
          '"Register" tab.'),
];

class PassivationScreen extends StatelessWidget {
  const PassivationScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          title: Text(context.tr(
              pl: 'Trawienie i pasywacja', en: 'Pickling & passivation')),
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: context.tr(pl: 'Trawienie', en: 'Pickling')),
              Tab(text: context.tr(pl: 'Pasywacja', en: 'Passivation')),
              Tab(text: context.tr(pl: 'Rejestr', en: 'Register')),
            ],
          ),
        ),
        body: WorkspaceBody(
            child: TabBarView(
          children: [
            _StepList(
              intro: context.tr(
                pl: 'Trawienie (pickling) usuwa przebarwienia i warstwę zubożoną '
                    'w chrom po spawaniu — przywraca odporność korozyjną spoiny.',
                en: 'Pickling removes heat tint and the chromium-depleted layer '
                    'left by welding — it restores the weld\'s corrosion resistance.',
              ),
              steps: _pickling,
              showHfWarning: true,
            ),
            _StepList(
              intro: context.tr(
                pl: 'Pasywacja odtwarza pasywną warstwę tlenku chromu na '
                    'powierzchni — wymóg dla instalacji spożywczych i farmaceutycznych.',
                en: 'Passivation rebuilds the passive chromium-oxide layer on the '
                    'surface — a requirement for food and pharma installations.',
              ),
              steps: _passivation,
              showHfWarning: false,
            ),
            // v34: rejestr należy do konta — po zmianie konta od nowa.
            LocalRecordScope(builder: (_, __) => const PassivationRegister()),
          ],
        )),
      ),
    );
  }
}

class _StepList extends StatelessWidget {
  final String intro;
  final List<_Step> steps;
  final bool showHfWarning;
  const _StepList({
    required this.intro,
    required this.steps,
    required this.showHfWarning,
  });

  @override
  Widget build(BuildContext context) {
    final isPl = context.language == AppLanguage.pl;
    return ListView(
      padding: EdgeInsets.fromLTRB(
          16, 16, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        Text(intro,
            style: TextStyle(
                color: context.calcTextSec, fontSize: 13, height: 1.5)),
        const SizedBox(height: 16),
        // Mandatory safety note.
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.calcFail.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.calcFail.withValues(alpha: 0.35)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.dangerous_outlined, color: context.calcFail, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  showHfWarning
                      ? context.tr(
                          pl: 'BHP: pasty trawiące mogą zawierać kwas fluorowodorowy (HF) — '
                              'skrajnie niebezpieczny, wchłania się przez skórę. Wymagane: '
                              'odzież kwasoodporna, gogle, wentylacja, glukonian wapnia w '
                              'zasięgu. Zawsze stosuj kartę charakterystyki (SDS).',
                          en: 'SAFETY: pickling pastes may contain hydrofluoric acid (HF) — '
                              'extremely hazardous, absorbed through skin. Required: '
                              'acid-resistant PPE, goggles, ventilation, calcium gluconate '
                              'on hand. Always follow the safety data sheet (SDS).',
                        )
                      : context.tr(
                          pl: 'BHP: środki pasywujące to kwasy — stosuj odzież ochronną, '
                              'gogle i wentylację. Zawsze według karty charakterystyki (SDS). '
                              'Stężenia i czasy — wg karty produktu, nie z pamięci.',
                          en: 'SAFETY: passivation agents are acids — use protective PPE, '
                              'goggles and ventilation. Always per the safety data sheet '
                              '(SDS). Concentrations and times — from the data sheet, not memory.',
                        ),
                  style: TextStyle(
                      color: context.calcTextSec, fontSize: 12, height: 1.45),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        ...steps.asMap().entries.map((e) {
          final i = e.key;
          final s = e.value;
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.calcCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: context.calcBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.calcArc.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text('${i + 1}',
                      style: TextStyle(
                          color: context.calcArc,
                          fontSize: 13,
                          fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(isPl ? s.pl : s.en,
                      style: TextStyle(
                          color: context.calcText, fontSize: 13, height: 1.45)),
                ),
              ],
            ),
          );
        }),
        const SizedBox(height: 8),

        const SizedBox(height: 10),
        Row(
          children: [
            Icon(Icons.menu_book_outlined, color: context.calcArc, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.tr(
                  pl: 'Przewodnik procesowy — kolejność i kontrola. '
                      'Wiążące parametry: karta produktu + specyfikacja projektu.',
                  en: 'Process guide — sequence and checks. '
                      'Binding parameters: product data sheet + project specification.',
                ),
                style: TextStyle(
                    color: context.calcTextMut,
                    fontSize: 11,
                    fontStyle: FontStyle.italic),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Rejestr wykonanych zabiegów (v25) — lista, dodawanie, edycja, miękkie
/// usuwanie z „Cofnij” i eksport CSV / PDF do data booka.
class PassivationRegister extends StatefulWidget {
  final PassivationDao? dao;
  const PassivationRegister({super.key, this.dao});

  @override
  State<PassivationRegister> createState() => _PassivationRegisterState();
}

class _PassivationRegisterState extends State<PassivationRegister> {
  final _session = LocalRecordSession.capture();
  late final PassivationDao _dao =
      widget.dao ?? PassivationDao(captureOwner: _session.captureOwner);
  bool _failed = false;
  bool _busy = false;
  int _loadId = 0;
  final _query = TextEditingController();
  bool _nokOnly = false;

  List<PassivationRecord> get _matches {
    final tokens = foldSearchText(_query.text)
        .split(' ')
        .where((s) => s.isNotEmpty)
        .toList();
    return _items.where((r) {
      if (_nokOnly && r.testResult != PassivationResult.nok) return false;
      if (tokens.isEmpty) return true;
      final fields = [
        r.date,
        r.line,
        r.testPackage,
        r.area,
        r.agent,
        r.agentBatch,
        r.byStamp,
        r.testMethod,
        r.notes
      ].map(foldSearchText);
      final haystack =
          fields.expand((f) => [f, f.replaceAll(' ', '')]).join(' ');
      return tokens.every(haystack.contains);
    }).toList();
  }

  List<PassivationRecord> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    PassivationDao.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _query.dispose();
    PassivationDao.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final id = ++_loadId;
    try {
      final all = await _dao.listAll();
      if (!mounted || id != _loadId || !_session.isCurrent) return;
      setState(() {
        _failed = false;
        _items = all;
        _loading = false;
      });
    } catch (e) {
      debugPrint('[passivation] load failed: $e');
      if (mounted && id == _loadId && _session.isCurrent) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _edit([PassivationRecord? r]) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final record = r ??
        PassivationRecord(
          id: const Uuid().v4(),
          date: isoDate(DateTime.now()),
          byStamp: WelderIdentityService.instance.current?.stamp ?? '',
          createdAt: now,
          updatedAt: now,
        );
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: context.calcCard,
      builder: (_) => LocalRecordScope(
          originSession: _session,
          restartOnAccountChange: false,
          builder: (_, session) => _PassivationForm(
              initial: record,
              save: (item) async {
                session.requireCurrent();
                await _dao.save(item);
              })),
    );
    if (saved == true && mounted && _session.isCurrent) await _load();
  }

  Future<void> _delete(PassivationRecord r, {bool undo = false}) async {
    if (!mounted || !_session.isCurrent) return;
    try {
      if (undo) {
        await _dao.restore(r.id);
      } else {
        await _dao.softDelete(r.id);
      }
      if (!mounted || !_session.isCurrent) return;
      await _load();
      if (!mounted || !_session.isCurrent || undo) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(pl: 'Usunięto wpis.', en: 'Entry deleted.')),
          action: SnackBarAction(
              label: context.tr(pl: 'Cofnij', en: 'Undo'),
              onPressed: () => _delete(r, undo: true))));
    } catch (_) {
      if (!mounted || !_session.isCurrent) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się zmienić wpisu.',
              en: 'Could not update the record.'))));
    }
  }

  Future<void> _export(Future<void> Function() job) async {
    if (_busy || !_session.isCurrent) return;
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      if (!mounted || !_session.isCurrent) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Eksport nie powiódł się. Spróbuj ponownie.',
              en: 'Export failed. Try again.'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: kArc));
    }
    if (_failed) {
      return Center(
          child: TextButton.icon(
              key: const ValueKey('passivation-retry'),
              onPressed: _load,
              icon: const Icon(Icons.refresh),
              label: Text(context.tr(
                  pl: 'Nie wczytano rejestru. Spróbuj ponownie',
                  en: 'Register unavailable. Retry'))));
    }
    final entries = _matches;
    return ListView(
      padding: EdgeInsets.fromLTRB(
          16, 16, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        Text(
          context.tr(
              pl: 'Zapis zabiegów do data booka: linia / pakiet testowy, '
                  'środek i partia, czas, temperatura, płukanie, test.',
              en: 'Treatment records for the data book: line / test package, '
                  'agent and batch, time, temperature, rinse, test.'),
          style:
              TextStyle(color: context.calcTextSec, fontSize: 13, height: 1.45),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              key: const ValueKey('passivation-add'),
              style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  backgroundColor: kArc,
                  foregroundColor: kOnArc),
              onPressed: () => _edit(),
              icon: const Icon(Icons.add),
              label: Text(context.tr(pl: 'Dodaj zabieg', en: 'Add treatment')),
            ),
          ),
          IconButton(
            tooltip: context.tr(pl: 'Eksport CSV', en: 'Export CSV'),
            onPressed: _busy || entries.isEmpty
                ? null
                : () => _export(() => PassivationExport.shareCsv(entries,
                    canDeliver: () => _session.isCurrent)),
            icon: const Icon(Icons.table_view_outlined),
          ),
          IconButton(
            tooltip: context.tr(pl: 'Eksport PDF', en: 'Export PDF'),
            onPressed: _busy || entries.isEmpty
                ? null
                : () => _export(() => PassivationExport.sharePdf(entries,
                    canDeliver: () => _session.isCurrent)),
            icon: const Icon(Icons.picture_as_pdf_outlined),
          ),
        ]),
        const SizedBox(height: 12),
        if (_items.isNotEmpty || _nokOnly || _query.text.isNotEmpty) ...[
          TextField(
              key: const ValueKey('passivation-query'),
              controller: _query,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: context.tr(
                      pl: 'Szukaj w rejestrze', en: 'Search records'),
                  suffixIcon: _query.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
                          onPressed: () => setState(_query.clear),
                          icon: const Icon(Icons.close)))),
          const SizedBox(height: 6),
          Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilterChip(
                    key: const ValueKey('passivation-nok'),
                    selected: _nokOnly,
                    onSelected: (v) => setState(() => _nokOnly = v),
                    label: Text(context.tr(pl: 'Tylko NOK', en: 'NOK only'))),
                Text(context.tr(
                    pl: 'Do eksportu: ${entries.length} z ${_items.length}',
                    en: 'Export: ${entries.length} of ${_items.length}')),
              ]),
          const SizedBox(height: 10),
          if (entries.isEmpty)
            Text(context.tr(
                pl: 'Brak pasujących wpisów.', en: 'No matching records.')),
        ] else
          Text(context.tr(pl: 'Brak wpisów.', en: 'No records yet.'),
              style: TextStyle(color: context.calcTextMut)),
        for (final r in entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            // Material, nie kolorowy Container: ListTile rysuje tło
            // i „atrament" na najbliższym Material.
            child: Material(
              color: context.calcCard,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: context.calcBorder),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: ValueKey('passivation-row-${r.id}'),
                onTap: () => _edit(r),
                leading: r.testResult.isEmpty
                    ? null
                    : Text(r.testResult,
                        style: TextStyle(
                            color: r.testResult == PassivationResult.nok
                                ? context.calcFail
                                : context.calcPass,
                            fontWeight: FontWeight.w800)),
                title: Text(
                  [
                    r.date,
                    PassivationTreatment.label(r.treatment, en: en),
                    if (r.line.isNotEmpty) r.line,
                    if (r.testPackage.isNotEmpty) r.testPackage,
                  ].join(' · '),
                  style: TextStyle(
                      color: context.calcText,
                      fontSize: 13,
                      fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  [
                    if (r.agent.isNotEmpty)
                      '${r.agent}${r.agentBatch.isEmpty ? '' : ' (${r.agentBatch})'}',
                    if (r.testMethod.isNotEmpty) r.testMethod,
                    if (r.byStamp.isNotEmpty) r.byStamp,
                  ].join(' · '),
                  style: TextStyle(color: context.calcTextSec, fontSize: 12),
                ),
                trailing: IconButton(
                  tooltip: context.tr(pl: 'Usuń', en: 'Delete'),
                  icon: Icon(Icons.delete_outline, color: context.calcTextMut),
                  onPressed: () => _delete(r),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _PassivationForm extends StatefulWidget {
  final PassivationRecord initial;
  final Future<void> Function(PassivationRecord) save;
  const _PassivationForm({required this.initial, required this.save});

  @override
  State<_PassivationForm> createState() => _PassivationFormState();
}

class _PassivationFormState extends State<_PassivationForm> {
  late final PassivationRecord _r = widget.initial;
  late String _treatment = _r.treatment;
  late String _result = _r.testResult;
  late final _date = TextEditingController(text: _r.date);
  late final _line = TextEditingController(text: _r.line);
  late final _pkg = TextEditingController(text: _r.testPackage);
  late final _area = TextEditingController(text: _r.area);
  late final _agent = TextEditingController(text: _r.agent);
  late final _batch = TextEditingController(text: _r.agentBatch);
  late final _dwell =
      TextEditingController(text: _formNumber(_r.dwellMin));
  late final _temp =
      TextEditingController(text: _formNumber(_r.tempC));
  late final _rinse =
      TextEditingController(text: _formNumber(_r.rinseUsCm));
  late final _test = TextEditingController(text: _r.testMethod);
  late final _by = TextEditingController(text: _r.byStamp);
  late final _notes = TextEditingController(text: _r.notes);
  String? _dateError;
  bool _saving = false;
  String? _issue;
  static String _formNumber(double? v) =>
      v == null || !v.isFinite ? '' : formatPassivationNumber(v);
  String? _invalid(TextEditingController c) =>
      c.text.trim().isNotEmpty && parsePassivationNumber(c.text) == null
          ? context.tr(pl: 'Sprawdź liczbę', en: 'Check number')
          : null;

  List<TextEditingController> get _all => [
        _date,
        _line,
        _pkg,
        _area,
        _agent,
        _batch,
        _dwell,
        _temp,
        _rinse,
        _test,
        _by,
        _notes,
      ];

  @override
  void dispose() {
    for (final c in _all) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final date = normalizeWeldDate(_date.text);
    if (date == null || date.isEmpty) {
      setState(() => _dateError = context.tr(
          pl: 'Data RRRR-MM-DD lub DD.MM.RRRR',
          en: 'Date YYYY-MM-DD or DD.MM.YYYY'));
      return;
    }
    if ([_dwell, _temp, _rinse].any((c) => _invalid(c) != null)) {
      setState(() => _issue = context.tr(
          pl: 'Popraw błędne pomiary.', en: 'Fix invalid readings.'));
      return;
    }
    setState(() {
      _saving = true;
      _issue = null;
    });
    try {
      await widget.save(PassivationRecord(
        id: _r.id,
        date: date,
        treatment: _treatment,
        line: _line.text.trim(),
        testPackage: _pkg.text.trim(),
        area: _area.text.trim(),
        agent: _agent.text.trim(),
        agentBatch: _batch.text.trim(),
        dwellMin: parsePassivationNumber(_dwell.text),
        tempC: parsePassivationNumber(_temp.text),
        rinseUsCm: parsePassivationNumber(_rinse.text),
        testMethod: _test.text.trim(),
        testResult: _result,
        byStamp: _by.text.trim(),
        notes: _notes.text.trim(),
        createdAt: _r.createdAt,
        updatedAt: _r.updatedAt,
      ));
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _issue = context.tr(
              pl: 'Nie zapisano. Dane są w formularzu. Spróbuj ponownie.',
              en: 'Could not save. Your entries are here. Retry.');
        });
      }
    }
  }

  Widget _field(TextEditingController c, String pl, String en,
          {bool numeric = false, String? error}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: FieldCaption(
            label: context.tr(pl: pl, en: en),
            builder: (label, _) => TextField(
                  controller: c,
                  enabled: !_saving,
                  onChanged: (_) => setState(() {
                    _issue = null;
                    if (c == _date) _dateError = null;
                  }),
                  keyboardType: numeric ? numberKeyboard() : TextInputType.text,
                  inputFormatters: numeric ? numberInputFormatters() : null,
                  decoration: InputDecoration(
                      labelText: label,
                      errorText: numeric ? _invalid(c) : error,
                      errorMaxLines: 2),
                )),
      );

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.9,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
              child: Row(children: [
                Expanded(
                  child: Text(
                    context.tr(pl: 'Zabieg', en: 'Treatment'),
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: context.calcText),
                  ),
                ),
                IconButton(
                  tooltip: context.tr(pl: 'Zamknij', en: 'Close'),
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ]),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                children: [
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final t in PassivationTreatment.values)
                      ChoiceChip(
                        label: Text(PassivationTreatment.label(t, en: en)),
                        selected: _treatment == t,
                        onSelected: (_) => setState(() => _treatment = t),
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                      ),
                  ]),
                  const SizedBox(height: 10),
                  _field(_date, 'Data', 'Date', error: _dateError),
                  _field(_line, 'Linia', 'Line'),
                  _field(_pkg, 'Pakiet testowy', 'Test package'),
                  _field(_area, 'Obszar / zakres', 'Area / scope'),
                  _field(_agent, 'Środek (produkt)', 'Agent (product)'),
                  _field(_batch, 'Partia środka', 'Agent batch'),
                  _field(_dwell, 'Czas (min)', 'Time (min)', numeric: true),
                  _field(_temp, 'Temperatura (°C)', 'Temperature (°C)',
                      numeric: true),
                  _field(_rinse, 'Płukanie — konduktywność (µS/cm)',
                      'Rinse — conductivity (µS/cm)',
                      numeric: true),
                  _field(_test, 'Test (np. ferroxyl)', 'Test (e.g. ferroxyl)'),
                  Wrap(spacing: 8, children: [
                    for (final r in [
                      (PassivationResult.none, '—', context.calcTextSec),
                      (PassivationResult.ok, 'OK', context.calcPass),
                      (PassivationResult.nok, 'NOK', context.calcFail),
                    ])
                      ChoiceChip(
                        label: Text(r.$2),
                        selected: _result == r.$1,
                        selectedColor: r.$3.withValues(alpha: 0.25),
                        onSelected: (_) => setState(() => _result = r.$1),
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                      ),
                  ]),
                  const SizedBox(height: 10),
                  _field(_by, 'Wykonał (stempel)', 'Performed by (stamp)'),
                  _field(_notes, 'Uwagi', 'Notes'),
                ],
              ),
            ),
            if (_issue != null || _dateError != null)
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(_issue ?? _dateError!,
                      style: TextStyle(color: context.calcFail))),
            Padding(
              padding: EdgeInsets.fromLTRB(
                  16, 8, 16, 8 + MediaQuery.viewPaddingOf(context).bottom),
              child: FilledButton.icon(
                key: const ValueKey('passivation-save'),
                style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                    backgroundColor: kArc,
                    foregroundColor: kOnArc),
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_outlined),
                label: Text(context.tr(pl: 'Zapisz', en: 'Save')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
