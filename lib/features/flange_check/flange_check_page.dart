// Odbiór połączenia kołnierzowego przed skręceniem: pomiary osiowania
// z werdyktem wg ASME PCC-1-2019 zał. E (tolerancje edytowalne, „przywróć
// PCC-1”), lista kontrolna montażu, dane połączenia, przejście do „Moment
// śrub”, historia protokołów (SharedPreferences, bez zmian w bazie)
// i udostępnianie protokołu jako tekst lub PDF.
//
// Logika i źródła wartości: lib/domain/flange/ (flange_pcc1.dart).

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../../widgets/workspace_body.dart';

import '../../domain/flange/flange_check.dart';
import '../../domain/flange/flange_labels.dart';
import '../../i18n/app_language.dart';
import '../../screens/bolt_torque_screen.dart';
import '../../services/flange_check_export.dart';
import '../../services/user_profile.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../widgets/local_record_scope.dart';
import '../../widgets/number_field.dart';
import '../quotes/quote_widgets.dart';
import 'flange_check_store.dart';
import 'flange_check_widgets.dart';

class FlangeCheckPage extends StatelessWidget {
  /// Udostępnianie protokołu — test podmienia, żeby nie wołać platformy.
  final FlangeShareFn? share;
  final FlangeCheckStore? store;

  /// „Dziś” — do testów.
  final DateTime Function()? clock;

  const FlangeCheckPage({
    super.key,
    this.share,
    this.store,
    this.clock,
  });

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        builder: (_, session) => _FlangeCheckBody(
          session: session,
          share: share ??
              (check, format, en) => shareFlangeCheck(check, format, en,
                  mayShare: () => session.isCurrent),
          store: store ?? FlangeCheckStore(captureOwner: session.captureOwner),
          clock: clock,
        ),
      );
}

class _FlangeCheckBody extends StatefulWidget {
  const _FlangeCheckBody({
    required this.session,
    required this.share,
    required this.store,
    this.clock,
  });
  final LocalRecordSession session;
  final FlangeShareFn share;
  final FlangeCheckStore store;
  final DateTime Function()? clock;

  @override
  State<_FlangeCheckBody> createState() => _FlangeCheckPageState();
}

class _FlangeCheckPageState extends State<_FlangeCheckBody>
    with SingleTickerProviderStateMixin {
  static int _seq = 0;

  late final TabController _tabs = TabController(length: 2, vsync: this);

  List<FlangeCheck> _history = [];
  bool _loading = true;
  late FlangeCheck _draft;
  bool _dirty = false;
  bool _tagError = false;
  bool _sharing = false;
  bool _writing = false;
  bool _autoCount = true;

  final _sections = {
    for (final id in [
      'summary',
      'joint',
      'measure',
      'gap',
      'tolerances',
      'checklist',
      'notes',
      'export'
    ])
      id: GlobalKey(),
  };

  void _jump(String id) {
    if (!mounted || !widget.session.isCurrent) return;
    FocusScope.of(context).unfocus();
    _tabs.animateTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.session.isCurrent) return;
      final target = _sections[id]?.currentContext;
      if (target != null) {
        unawaited(Scrollable.ensureVisible(target,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut));
      }
    });
  }

  Widget _sectionPicker() {
    final e = _draft.evaluate();
    final count = e.count(CheckVerdict.ok);
    final items = [
      (
        'summary',
        Icons.fact_check_outlined,
        protocolVerdictLabel(e.verdict, en: _en)
      ),
      (
        'joint',
        Icons.assignment_outlined,
        context.tr(pl: 'Dane połączenia', en: 'Joint data')
      ),
      (
        'measure',
        Icons.straighten,
        '${context.tr(pl: 'Pomiary', en: 'Measurements')}  $count/${e.criteria.length}'
      ),
      (
        'gap',
        Icons.pie_chart_outline,
        _draft.measurements.knownLayout
            ? '${context.tr(pl: 'Szczelina', en: 'Gap')}  ${_draft.measurements.enteredGaps.length}/${_draft.measurements.gapPointCount}'
            : context.tr(
                pl: 'Szczelina · sprawdź punkty', en: 'Gap · review positions')
      ),
      (
        'tolerances',
        Icons.tune,
        context.tr(pl: 'Tolerancje', en: 'Tolerances')
      ),
      (
        'checklist',
        Icons.checklist,
        '${context.tr(pl: 'Montaż', en: 'Assembly')}  ${e.checkedCount}/${e.checklistTotal}'
      ),
      ('notes', Icons.notes, context.tr(pl: 'Uwagi', en: 'Notes')),
      (
        'export',
        Icons.save_outlined,
        context.tr(pl: 'Zapis i PDF', en: 'Save and PDF')
      ),
    ];
    return PopupMenuButton<String>(
      key: const ValueKey('flange-jump'),
      tooltip: context.tr(pl: 'Przejdź do sekcji', en: 'Go to section'),
      icon: const Icon(Icons.format_list_bulleted),
      onSelected: _jump,
      itemBuilder: (_) => [
        for (final (id, icon, title) in items)
          PopupMenuItem<String>(
            value: id,
            key: ValueKey('flange-to-$id'),
            child: Row(children: [
              Icon(icon, size: 20),
              const SizedBox(width: 12),
              Expanded(child: Text(title)),
            ]),
          ),
      ],
    );
  }

  String _profileName = '';

  /// Zapis historii był uszkodzony (kopia trafi pod
  /// [FlangeCheckStore.corruptKey] przed pierwszym nadpisaniem).
  bool _historyDamaged = false;
  bool _historyReadFailed = false;

  final _tag = TextEditingController();
  final _rating = TextEditingController();
  final _gasketType = TextEditingController();
  final _gasketT = TextEditingController();
  final _boltGrade = TextEditingController();
  final _boltCount = TextEditingController();
  final _location = TextEditingController();
  final _fitter = TextEditingController();
  final _notes = TextEditingController();
  final _centerline = TextEditingController();
  final _rotation = TextEditingController();
  final _gaps = List.generate(8, (_) => TextEditingController());
  final _tolCenter = TextEditingController();
  final _tolPar = TextEditingController();
  final _tolRot = TextEditingController();
  final _tolFactor = TextEditingController();

  List<TextEditingController> get _allControllers => [
        _tag,
        _rating,
        _gasketType,
        _gasketT,
        _boltGrade,
        _boltCount,
        _location,
        _fitter,
        _notes,
        _centerline,
        _rotation,
        ..._gaps,
        _tolCenter,
        _tolPar,
        _tolRot,
        _tolFactor,
      ];

  DateTime get _now => (widget.clock ?? DateTime.now)();

  String get _todayIso {
    final d = _now;
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  bool get _en => context.language == AppLanguage.en;

  String _newId() => 'fc-${DateTime.now().microsecondsSinceEpoch}-${_seq++}';

  FlangeCheck _newDraft() {
    final latest = _latest;
    final now = _now.millisecondsSinceEpoch;
    return FlangeCheck(
      id: _newId(),
      joint: FlangeJoint(date: _todayIso, fitter: _profileName),
      measurements: FlangeMeasurements.empty(),
      unit: latest?.unit ?? LengthUnit.mm,
      // Nieważnych (np. uszkodzonych w zapisie) tolerancji nie przenosimy.
      tolerances:
          latest != null && !latest.unknownUnit && latest.tolerances.isValid
              ? latest.tolerances
              : FlangeTolerances.pcc1,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Ostatnio zmieniany protokół — od niego nowy bierze jednostkę
  /// i tolerancje (zakład z ostrzejszą specyfikacją nie wpisuje ich co raz).
  FlangeCheck? get _latest => _history.isEmpty
      ? null
      : _history.reduce((a, b) => a.updatedAt >= b.updatedAt ? a : b);

  @override
  void initState() {
    super.initState();
    _draft = _newDraft();
    _bind();
    unawaited(_load());
  }

  Future<void> _load() async {
    final loaded = await widget.store.loadWithStatus();
    var name = '';
    try {
      name = (await UserProfileService.instance.get())?.fullName ?? '';
    } catch (_) {
      name = '';
    }
    if (!mounted || !widget.session.isCurrent) return;
    setState(() {
      _history = loaded.checks;
      _historyDamaged = loaded.damaged;
      _historyReadFailed = loaded.readFailed;
      _profileName = name;
      _loading = false;
      if (!_dirty) {
        _draft = _newDraft();
        _bind();
      }
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final c in _allControllers) {
      c.dispose();
    }
    super.dispose();
  }

  // ── Wiązanie pól z modelem ────────────────────────────────────────────────

  /// Pola tekstowe z [_draft] (otwarcie, duplikat, zmiana jednostki).
  void _bind() {
    final d = _draft;
    final j = d.joint;
    _tag.text = j.tag;
    _rating.text = j.rating;
    _gasketType.text = j.gasketType;
    _boltGrade.text = j.boltGrade;
    _boltCount.text = j.boltCount?.toString() ?? '';
    // A saved number may be a deliberate override, even if it matches today.
    _autoCount =
        j.boltCountFromTable || (j.boltCount == null && !j.unreadableBoltCount);
    _location.text = j.location;
    _fitter.text = j.fitter;
    _notes.text = d.notes;
    _bindLengths();
  }

  /// Pola długości w jednostce protokołu (zmiana mm ↔ cale nie zmienia
  /// zapisanych wartości — tylko to, jak je widać).
  void _bindLengths() {
    final d = _draft;
    final u = d.unit;
    final en = AppLanguageController.isEnglish;
    _gasketT.text = fieldText(d.joint.gasketThicknessMm, u, en: en);
    _centerline.text = fieldText(d.measurements.centerlineMm, u, en: en);
    _rotation.text = fieldText(d.measurements.rotationMm, u, en: en);
    for (var i = 0; i < _gaps.length; i++) {
      final g = d.measurements.gapsMm;
      _gaps[i].text = i < g.length ? fieldText(g[i], u, en: en) : '';
    }
    _bindTolerances();
  }

  void _bindTolerances() {
    final t = _draft.tolerances;
    final u = _draft.unit;
    final en = AppLanguageController.isEnglish;
    // Wartość spoza zakresu też widać (z błędem pola); uszkodzona — puste.
    String lim(DualLimit l) {
      final v = l.inUnit(u);
      return v.isFinite && v > 0 ? fmtNum(v, decimals: 8, en: en) : '';
    }

    _tolCenter.text = lim(t.centerline);
    _tolPar.text = lim(t.parallelism);
    _tolRot.text = lim(t.rotation);
    _tolFactor.text = t.gapFactor.isFinite && t.gapFactor > 0
        ? fmtNum(t.gapFactor, decimals: 8, en: en)
        : '';
  }

  void _update(FlangeCheck next) {
    if (!widget.session.isCurrent) return;
    setState(() {
      _draft = next;
      _dirty = true;
    });
  }

  void _updateJoint(FlangeJoint j) => _update(_draft.copyWith(joint: j));

  void _updateMeasurements(FlangeMeasurements m) =>
      _update(_draft.copyWith(measurements: m));

  double? _mm(String text) {
    final v = parseDecimal(text);
    if (v == null) return null;
    final mm = unitToMm(v, _draft.unit);
    return mm.isFinite ? mm : null;
  }

  /// Zmiana mm ↔ cale. Przy wpisanych pomiarach — tylko za zgodą i z ich
  /// wyczyszczeniem ([FlangeCheck.withUnit]): granice w obu układach nie są
  /// dokładnym przeliczeniem, więc samo przełączenie nie może zmienić
  /// werdyktu (np. 1,55 mm „poza” → 0,061" „OK”).
  Future<void> _setUnit(LengthUnit u) async {
    if (!widget.session.isCurrent) return;
    if (_draft.unknownUnit) {
      final label =
          u == LengthUnit.mm ? 'mm' : context.tr(pl: 'cale', en: 'inches');
      final confirmed = await _confirm(
        title: context.tr(
            pl: 'Jednostka pomiaru: $label?', en: 'Measured in $label?'),
        body: context.tr(
            pl: 'Potwierdź jednostkę z oryginalnego protokołu. Zachowamy odczyty i zastosujemy właściwe granice.',
            en: 'Check the original record. We will keep the readings and apply the limits for that unit.'),
        confirmLabel: context.tr(pl: 'Potwierdź', en: 'Confirm'),
        confirmKey: const ValueKey('flange-restore-unit'),
      );
      if (!confirmed || !mounted || !widget.session.isCurrent) return;
      setState(() {
        _draft = _draft.copyWith(unit: u, unknownUnit: false);
        _dirty = true;
        _bindLengths();
      });
      if (!_draft.measurements.knownLayout) _jump('gap');
      return;
    }
    if (u == _draft.unit) return;
    if (_draft.measurements.hasLengthReadings) {
      final ok = await _confirm(
        title: context.tr(pl: 'Zmienić jednostkę?', en: 'Change the unit?'),
        body: context.tr(
            pl: 'Wpisane pomiary (przesunięcia i szczelina) zostaną usunięte — '
                'zmierz i wpisz je ponownie w nowej jednostce. Granice PCC-1 '
                'w mm i calach nie są dokładnym przeliczeniem, więc ten sam '
                'odczyt mógłby dostać inny werdykt.',
            en: 'The entered measurements (offsets and gap) will be cleared — '
                'measure and enter them again in the new unit. PCC-1 limits in '
                'mm and inches are not exact conversions, so the same reading '
                'could get a different verdict.'),
        confirmLabel: context.tr(pl: 'Zmień i wyczyść', en: 'Change and clear'),
        confirmKey: const ValueKey('flange-unit-confirm'),
      );
      if (!ok || !mounted || !widget.session.isCurrent) return;
    }
    setState(() {
      _draft = _draft.withUnit(u);
      _dirty = true;
      _bindLengths();
    });
  }

  /// 8 → 4 punkty usuwa odczyty z 45°, 135°… — tylko za zgodą.
  Future<void> _setGapPoints(int n) async {
    if (!widget.session.isCurrent) return;
    if (!_draft.measurements.knownLayout) {
      final confirmed = await _confirm(
        title: context.tr(
            pl: 'Nowy pomiar szczeliny?', en: 'Start a new gap check?'),
        body: context.tr(
            pl: 'Nie można ustalić kątów. Wyczyścić tylko szczeliny i przygotować $n pól do pomiaru?',
            en: 'The positions are unknown. Clear just the gap readings and prepare $n new fields?'),
        confirmLabel: context.tr(pl: 'Zacznij pomiar', en: 'Start measuring'),
        confirmKey: const ValueKey('flange-restore-points'),
      );
      if (!confirmed || !mounted || !widget.session.isCurrent) return;
    }
    final lost = _draft.measurements.readingsLostBy(n);
    if (lost.isNotEmpty) {
      final en = _en;
      final list = lost
          .map((r) => '${fmtNum(r.$1, decimals: 0, en: en)}° '
              '(${formatLength(r.$2, _draft.unit, en: en)})')
          .join(', ');
      final ok = await _confirm(
        title:
            context.tr(pl: 'Przejść na $n punkty?', en: 'Switch to $n points?'),
        body: context.tr(
            pl: 'Te odczyty szczeliny zostaną usunięte: $list. Mogą one '
                'decydować o werdykcie.',
            en: 'These gap readings will be deleted: $list. They may decide '
                'the verdict.'),
        confirmLabel: context.tr(pl: 'Usuń odczyty', en: 'Delete readings'),
        confirmKey: const ValueKey('flange-points-confirm'),
      );
      if (!ok || !mounted || !widget.session.isCurrent) return;
    }
    setState(() {
      _draft =
          _draft.copyWith(measurements: _draft.measurements.withGapPoints(n));
      _dirty = true;
      _bindLengths();
    });
  }

  int? get _catalogBolts => _draft.joint.catalogBolts;

  /// Puste pole liczby śrub dostaje wartość z B16.5 po wyborze DN i klasy.
  void _autofillBolts() {
    if (!_autoCount) return;
    final n = _catalogBolts;
    _boltCount.text = n?.toString() ?? '';
    _draft = _draft.copyWith(
        joint: _draft.joint
            .copyWith(boltCount: () => n, boltCountFromTable: n != null));
  }

  void _setDn(int? dn) {
    if (!widget.session.isCurrent) return;
    setState(() {
      var m = _draft.measurements;
      // Bez odczytów szczeliny: liczba punktów idzie za średnicą.
      if (m.knownLayout && m.gapsMm.every((g) => g == null)) {
        m = m.withGapPoints(recommendedGapPoints(dn));
      }
      _draft = _draft.copyWith(
          joint: _draft.joint.copyWith(dn: () => dn), measurements: m);
      _dirty = true;
      _autofillBolts();
    });
  }

  Future<void> _pickDate() async {
    if (!widget.session.isCurrent) return;
    final first = DateTime(2000);
    final last = DateTime(2100);
    var current = DateTime.tryParse(_draft.joint.date) ?? _now;
    if (current.isBefore(first)) current = first;
    if (current.isAfter(last)) current = last;
    final picked = await showDatePicker(
      context: context,
      builder: (_, child) => LocalRecordScope(
        restartOnAccountChange: false,
        originSession: widget.session,
        builder: (_, __) => child!,
      ),
      initialDate: current,
      firstDate: first,
      lastDate: last,
    );
    if (picked == null || !mounted || !widget.session.isCurrent) return;
    final iso = '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}';
    _updateJoint(_draft.joint.copyWith(date: iso));
  }

  // ── Akcje ─────────────────────────────────────────────────────────────────

  void _snack(String text, {SnackBarAction? action}) {
    if (!widget.session.isCurrent) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  /// Zapis [list] — `false` (z komunikatem) przy błędzie. Stan ekranu
  /// zmieniamy dopiero po udanym zapisie.
  Future<bool> _persist(List<FlangeCheck> list) async {
    if (!widget.session.isCurrent) return false;
    if (_writing) {
      _snack(context.tr(
          pl: 'Trwa zapis. Spróbuj za chwilę.',
          en: 'Saving. Try again shortly.'));
      return false;
    }
    setState(() => _writing = true);
    try {
      await widget.store.save(list, afterFailedRead: _historyReadFailed);
      if (mounted && widget.session.isCurrent) {
        _historyReadFailed = false;
        _historyDamaged = false;
      }
      return widget.session.isCurrent;
    } catch (_) {
      if (mounted && widget.session.isCurrent) {
        _snack(context.tr(
            pl: 'Nie udało się zapisać na telefonie.',
            en: 'Could not save on the phone.'));
      }
      return false;
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<void> _save() async {
    if (!widget.session.isCurrent) return;
    if (_draft.joint.tag.trim().isEmpty) {
      setState(() => _tagError = true);
      _jump('joint');
      Haptic.error();
      _snack(context.tr(
          pl: 'Podaj oznaczenie połączenia (nr linii / kołnierza).',
          en: 'Enter the joint tag (line / flange no.).'));
      return;
    }
    final before = _draft;
    final saved = before.copyWith(updatedAt: _now.millisecondsSinceEpoch);
    final next = [..._history];
    final i = next.indexWhere((c) => c.id == saved.id);
    if (i >= 0) {
      next[i] = saved;
    } else {
      next.insert(0, saved);
    }
    // Nieudany zapis: protokół zostaje „niezapisany” — wyjście nadal pyta.
    if (!await _persist(next) || !mounted || !widget.session.isCurrent) return;
    setState(() {
      _history = next;
      _tagError = false;
      // Zmiany wpisane w trakcie zapisu zostają niezapisane.
      if (identical(_draft, before)) {
        _draft = saved;
        _dirty = false;
      }
    });
    Haptic.saved();
    _snack(context.tr(pl: 'Zapisano protokół.', en: 'Protocol saved.'));
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
    required Key confirmKey,
  }) async {
    if (!widget.session.isCurrent) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => LocalRecordScope(
        restartOnAccountChange: false,
        originSession: widget.session,
        builder: (_, __) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
            TextButton(
                key: confirmKey,
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(confirmLabel)),
          ],
        ),
      ),
    );
    return widget.session.isCurrent && (ok ?? false);
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    return _confirm(
      title: context.tr(pl: 'Niezapisane zmiany', en: 'Unsaved changes'),
      body: context.tr(
          pl: 'Protokół nie jest zapisany. Odrzucić zmiany?',
          en: 'The protocol is not saved. Discard the changes?'),
      confirmLabel: context.tr(pl: 'Odrzuć', en: 'Discard'),
      confirmKey: const ValueKey('flange-discard'),
    );
  }

  Future<void> _openDraft(FlangeCheck next) async {
    if (!widget.session.isCurrent ||
        !await _confirmDiscard() ||
        !mounted ||
        !widget.session.isCurrent) {
      return;
    }
    setState(() {
      _draft = next;
      _dirty = false;
      _tagError = false;
      _bind();
    });
    _jump('summary');
  }

  Future<void> _newProtocol() => _openDraft(_newDraft());

  Future<void> _duplicate(FlangeCheck source) async {
    if (!widget.session.isCurrent) return;
    final copy = source.duplicate(
      id: _newId(),
      date: _todayIso,
      now: _now.millisecondsSinceEpoch,
    );
    if (!await _confirmDiscard() || !mounted || !widget.session.isCurrent) {
      return;
    }
    setState(() {
      _draft = copy;
      // Kopia nie jest jeszcze zapisana — wyjście bez zapisu pyta.
      _dirty = true;
      _tagError = false;
      _bind();
    });
    _jump('joint');
    final tag = source.joint.tag.trim();
    _snack(tag.isEmpty
        ? context.tr(
            pl: 'Kopia protokołu — wpisz pomiary i odhacz listę.',
            en: 'Protocol copy — enter measurements and tick the list.')
        : context.tr(
            pl: 'Kopia jak „$tag” — wpisz pomiary i odhacz listę.',
            en: 'Copy like “$tag” — enter measurements and tick the list.'));
  }

  Future<void> _delete(FlangeCheck c) async {
    if (!widget.session.isCurrent) return;
    final index = _history.indexWhere((h) => h.id == c.id);
    if (index < 0) return;
    final next = [..._history]..removeAt(index);
    if (!await _persist(next) || !mounted || !widget.session.isCurrent) return;
    setState(() {
      _history = next;
      if (_draft.id == c.id) _dirty = true;
    });
    _snack(
      context.tr(pl: 'Usunięto protokół.', en: 'Protocol deleted.'),
      action: SnackBarAction(
        label: context.tr(pl: 'Cofnij', en: 'Undo'),
        onPressed: () => unawaited(_undoDelete(c, index)),
      ),
    );
  }

  Future<void> _undoDelete(FlangeCheck c, int index) async {
    if (!mounted ||
        !widget.session.isCurrent ||
        _history.any((h) => h.id == c.id)) {
      return;
    }
    final restored = [..._history]..insert(index.clamp(0, _history.length), c);
    if (!await _persist(restored) || !mounted || !widget.session.isCurrent) {
      return;
    }
    setState(() {
      _history = restored;
      if (identical(_draft, c)) _dirty = false;
    });
  }

  Future<void> _share(FlangeCheck c, FlangeShareFormat f) async {
    if (_sharing || !widget.session.isCurrent) return;
    setState(() => _sharing = true);
    try {
      await widget.share(c, f, _en);
    } catch (_) {
      if (mounted && widget.session.isCurrent) {
        _snack(context.tr(
            pl: 'Nie udało się udostępnić protokołu.',
            en: 'Could not share the protocol.'));
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  void _openBoltTorque() {
    if (!widget.session.isCurrent) return;
    final j = _draft.joint;
    final matched = _catalogBolts != null && j.boltCount == _catalogBolts;
    final grade = RegExp(
            r'^(?:ASTM\s+)?(?:A193\s+)?(B7M|B7|B16)(?:\s*/\s*(?:ASTM\s+)?A194\s+\w+)?$')
        .firstMatch(j.boltGrade.trim().toUpperCase())
        ?.group(1);
    final cls = j.asmeClass;
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => BoltTorqueScreen.fromJoint(
            dn: matched ? j.dn : null,
            cls: matched ? cls : null,
            grade: grade))));
  }

  // ── Budowa ekranu ─────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (await _confirmDiscard() && mounted && widget.session.isCurrent) {
          setState(() => _dirty = false);
          nav.pop();
        }
      },
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          title: Text(context.tr(pl: 'Odbiór kołnierza', en: 'Flange check')),
          actions: [
            _sectionPicker(),
            IconButton(
              key: const ValueKey('flange-new'),
              tooltip: context.tr(pl: 'Nowy protokół', en: 'New protocol'),
              icon: const Icon(Icons.note_add_outlined),
              onPressed: _newProtocol,
            ),
          ],
          bottom: TabBar(
            controller: _tabs,
            indicatorColor: context.flangeColor(kArc),
            labelColor: context.flangeColor(kText),
            unselectedLabelColor: context.flangeColor(kTextSec),
            tabs: [
              Tab(
                  key: const ValueKey('flange-tab-check'),
                  text: context.tr(pl: 'Protokół', en: 'Protocol')),
              Tab(
                  key: const ValueKey('flange-tab-history'),
                  text: context.tr(
                      pl: 'Historia (${_history.length})',
                      en: 'History (${_history.length})')),
            ],
          ),
        ),
        body: WorkspaceBody(
            maxWidth: 880,
            child: TabBarView(
              controller: _tabs,
              children: [_checkTab(), _historyTab()],
            )),
      ),
    );
  }

  EdgeInsets get _pagePadding => EdgeInsets.fromLTRB(
      16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom);

  String get _unitSuffix => _draft.unit == LengthUnit.mm ? 'mm' : 'in';

  Widget _textField(
    TextEditingController c,
    String label, {
    required Key key,
    required ValueChanged<String> onChanged,
    String? helper,
    String? error,
    int maxLines = 1,
  }) =>
      TextField(
        key: key,
        controller: c,
        maxLines: maxLines,
        textInputAction: maxLines == 2 ? TextInputAction.done : null,
        minLines: 1,
        textCapitalization: TextCapitalization.sentences,
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 3,
          errorText: error,
          errorMaxLines: 3,
          border: const OutlineInputBorder(),
        ),
      );

  Widget _numField(
    TextEditingController c,
    String label, {
    required Key key,
    required ValueChanged<String> onChanged,
    String? unit,
    String? helper,
    String? error,
    bool decimal = true,
  }) =>
      TextField(
        key: key,
        controller: c,
        readOnly: _draft.unknownUnit && decimal,
        keyboardType: numberKeyboard(decimal: decimal),
        inputFormatters: numberInputFormatters(decimal: decimal),
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: label,
          suffixText: unit,
          helperText: helper,
          helperMaxLines: 3,
          errorText: error,
          errorMaxLines: 3,
          border: const OutlineInputBorder(),
        ),
      );

  Widget _checkTab() {
    final en = _en;
    final e = _draft.evaluate();
    Widget section(String id, Widget child) =>
        KeyedSubtree(key: _sections[id], child: child);
    return SingleChildScrollView(
      key: const ValueKey('flange-check-list'),
      padding: _pagePadding,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        section('summary', FlangeVerdictBanner(evaluation: e)),
        if (_draft.unknownUnit || !_draft.measurements.knownLayout)
          Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: OutlinedButton.icon(
                key: const ValueKey('flange-recover'),
                icon: const Icon(Icons.arrow_downward),
                label: Text(_draft.unknownUnit
                    ? context.tr(pl: 'Wybierz jednostkę', en: 'Select unit')
                    : context.tr(pl: 'Sprawdź punkty', en: 'Review points')),
                onPressed: () => _jump(_draft.unknownUnit ? 'measure' : 'gap'),
              )),
        section('joint', _jointSection()),
        section('measure', _alignmentSection(e, en)),
        section(
            'tolerances',
            _draft.unknownUnit
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(problemLabel(FlangeDataProblem.unit, en: en)))
                : _tolerancesSection(en)),
        section('checklist', _checklistSection(e, en)),
        section(
            'notes',
            QuoteSection(
              adaptToDark: true,
              title: context.tr(pl: 'Uwagi', en: 'Notes'),
              children: [
                _textField(
                  _notes,
                  context.tr(pl: 'Uwagi do protokołu', en: 'Protocol notes'),
                  key: const ValueKey('flange-notes'),
                  maxLines: 4,
                  onChanged: (v) => _update(_draft.copyWith(notes: v)),
                ),
              ],
            )),
        section('export', _actionsSection()),
      ]),
    );
  }

  Widget _jointSection() {
    final j = _draft.joint;
    final boltsInvalid = j.unreadableBoltCount ||
        j.boltCount != null && !isValidBoltCount(j.boltCount!) ||
        (_boltCount.text.trim().isNotEmpty && j.boltCount == null);
    final gasketInvalid =
        j.gasketThicknessMm != null && !(j.gasketThicknessMm! > 0);
    final catalog = _catalogBolts;
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Dane połączenia', en: 'Joint data'),
      children: [
        _textField(
          _tag,
          context.tr(pl: 'Nr linii / kołnierza', en: 'Tag (line / flange no.)'),
          key: const ValueKey('flange-tag'),
          maxLines: 2,
          error: _tagError && j.tag.trim().isEmpty
              ? context.tr(pl: 'Wymagane do zapisu', en: 'Required to save')
              : null,
          onChanged: (v) => _updateJoint(_draft.joint.copyWith(tag: v)),
        ),
        const SizedBox(height: 12),
        KeyedSubtree(
          key: const ValueKey('flange-dn'),
          child: DropdownButtonFormField<int?>(
            // Nowy klucz przy zmianie protokołu/DN — pole pokazuje wartość
            // z modelu (initialValue czytane tylko przy tworzeniu).
            key: ValueKey('flange-dn-${_draft.id}-${j.dn ?? 0}'),
            initialValue: j.dn,
            isExpanded: true,
            decoration: InputDecoration(
                labelText: 'DN / NPS',
                border: const OutlineInputBorder(),
                errorMaxLines: 4,
                errorText: j.unreadableDn
                    ? problemLabel(FlangeDataProblem.dn, en: _en)
                    : null),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('—')),
              if (j.dn != null && !kFlangeSizes.any((s) => s.$1 == j.dn))
                DropdownMenuItem<int?>(
                    value: j.dn, child: Text(flangeSizeLabel(j.dn!))),
              for (final (dn, _) in kFlangeSizes)
                DropdownMenuItem<int?>(
                    value: dn, child: Text(flangeSizeLabel(dn))),
            ],
            onChanged: _setDn,
          ),
        ),
        const SizedBox(height: 12),
        _textField(
          _rating,
          context.tr(pl: 'Klasa / PN', en: 'Class / PN'),
          key: const ValueKey('flange-rating'),
          helper: context.tr(
              pl: 'np. 300, CL600, PN40', en: 'e.g. 300, CL600, PN40'),
          onChanged: (v) => setState(() {
            _draft = _draft.copyWith(joint: _draft.joint.copyWith(rating: v));
            _dirty = true;
            _autofillBolts();
          }),
        ),
        const SizedBox(height: 12),
        _textField(
          _gasketType,
          context.tr(pl: 'Typ uszczelki', en: 'Gasket type'),
          key: const ValueKey('flange-gasket-type'),
          maxLines: 2,
          helper: context.tr(
              pl: 'np. spiralna z pierścieniem wewn., płaska 3 mm',
              en: 'e.g. spiral-wound with inner ring, 3 mm sheet'),
          onChanged: (v) => _updateJoint(_draft.joint.copyWith(gasketType: v)),
        ),
        const SizedBox(height: 12),
        _numField(
          _gasketT,
          context.tr(pl: 'Grubość uszczelki', en: 'Gasket thickness'),
          key: const ValueKey('flange-gasket-t'),
          unit: _unitSuffix,
          helper: context.tr(
              pl: 'Przed ściśnięciem — do kryterium nadmiernej szczeliny.',
              en: 'Uncompressed — for the excessive spacing check.'),
          error: gasketInvalid
              ? problemLabel(FlangeDataProblem.gasketThickness, en: _en)
              : null,
          onChanged: (v) => _updateJoint(
              _draft.joint.copyWith(gasketThicknessMm: () => _mm(v))),
        ),
        const SizedBox(height: 12),
        _textField(
          _boltGrade,
          context.tr(pl: 'Gatunek śrub / nakrętek', en: 'Stud / nut grade'),
          key: const ValueKey('flange-bolt-grade'),
          maxLines: 2,
          helper: context.tr(
              pl: 'np. A193 B7 / A194 2H', en: 'e.g. A193 B7 / A194 2H'),
          onChanged: (v) => _updateJoint(_draft.joint.copyWith(boltGrade: v)),
        ),
        const SizedBox(height: 12),
        _numField(
          _boltCount,
          context.tr(pl: 'Liczba śrub', en: 'Number of bolts'),
          key: const ValueKey('flange-bolt-count'),
          decimal: false,
          helper: catalog == null
              ? context.tr(
                  pl: '$kMinBolts–$kMaxBolts, wielokrotność 4',
                  en: '$kMinBolts–$kMaxBolts, a multiple of 4')
              : j.boltCountFromTable
                  ? context.tr(
                      pl: 'Automatycznie z ASME B16.5',
                      en: 'Automatic from ASME B16.5')
                  : null,
          error: boltsInvalid
              ? problemLabel(
                  j.unreadableBoltCount
                      ? FlangeDataProblem.unreadableBoltCount
                      : FlangeDataProblem.boltCount,
                  en: _en)
              : null,
          onChanged: (v) {
            _autoCount = v.trim().isEmpty;
            final n = int.tryParse(v);
            _updateJoint(_draft.joint.copyWith(
                boltCount: () => n,
                unreadableBoltCount: !_autoCount && n == null));
          },
        ),
        if (catalog != null && !j.boltCountFromTable) ...[
          if (!boltsInvalid)
            Padding(
                padding: const EdgeInsets.only(top: 18),
                child: Text(
                    j.boltCount != null && j.boltCount != catalog
                        ? context.tr(
                            pl:
                                'Sprawdź liczbę śrub. Tabela ASME B16.5 podaje $catalog.',
                            en:
                                'Check the bolt count. ASME B16.5 lists $catalog.')
                        : context.tr(
                            pl: 'Tabela ASME B16.5 podaje $catalog.',
                            en: 'ASME B16.5 lists $catalog.'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600))),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('flange-apply-count'),
            onPressed: () => setState(() {
              _autoCount = true;
              _autofillBolts();
              _dirty = true;
            }),
            icon: const Icon(Icons.refresh),
            label: Text(context.tr(
                pl: 'Użyj ASME ($catalog)', en: 'Use ASME count ($catalog)')),
          ),
        ],
        const SizedBox(height: 12),
        _textField(
          _location,
          context.tr(pl: 'Miejsce / projekt', en: 'Location / project'),
          key: const ValueKey('flange-location'),
          onChanged: (v) => _updateJoint(_draft.joint.copyWith(location: v)),
        ),
        const SizedBox(height: 12),
        _textField(
          _fitter,
          context.tr(pl: 'Monter', en: 'Fitter'),
          key: const ValueKey('flange-fitter'),
          onChanged: (v) => _updateJoint(_draft.joint.copyWith(fitter: v)),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const ValueKey('flange-date'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(kMinTapTarget),
            foregroundColor: context.flangeColor(kText),
            side: BorderSide(color: context.flangeColor(kBorder)),
            alignment: Alignment.centerLeft,
          ),
          onPressed: _pickDate,
          icon: const Icon(Icons.event_outlined),
          label: Text('${context.tr(pl: 'Data', en: 'Date')}: '
              '${j.date.isEmpty ? '—' : j.date}'),
        ),
      ],
    );
  }

  Widget _alignmentSection(FlangeEvaluation e, bool en) {
    final m = _draft.measurements;
    final u = _draft.unit;
    String line(FlangeCriterion c) =>
        criterionValueLine(_draft, e.of(c), en: en);
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Pomiary osiowania', en: 'Alignment checks'),
      subtitle: context.tr(
          pl: 'Przed skręceniem, kołnierze w spoczynku. $kPcc1Edition zał. E. Sprawdź wymagania projektu, zwłaszcza przy pompach i sztywnych rurociągach.',
          en: 'Before bolting up, flanges at rest. $kPcc1Edition Appendix E. Check project requirements, especially at pumps and on stiff piping.'),
      children: [
        if (_draft.unknownUnit)
          Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                  context.tr(
                      pl:
                          'Wybierz jednostkę z protokołu. Odczyty pokazano w mm, bez oceny.',
                      en:
                          'Select the original unit. Readings are shown in mm without assessment.'),
                  key: const ValueKey('flange-unknown-unit'),
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontWeight: FontWeight.w600))),
        SegmentedButton<LengthUnit>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
                value: LengthUnit.mm,
                label: Text('mm', key: const ValueKey('flange-unit-mm'))),
            ButtonSegment(
                value: LengthUnit.inch,
                label: Text(context.tr(pl: 'cale', en: 'inches'),
                    key: const ValueKey('flange-unit-inch'))),
          ],
          selected: _draft.unknownUnit ? <LengthUnit>{} : {u},
          emptySelectionAllowed: _draft.unknownUnit,
          onSelectionChanged: (s) => unawaited(_setUnit(s.first)),
        ),
        const SizedBox(height: 14),
        CriterionTile(
          result: e.of(FlangeCriterion.centerline),
          valueLine: line(FlangeCriterion.centerline),
          input: _numField(
            _centerline,
            context.tr(pl: 'Przesunięcie osi', en: 'Centerline offset'),
            key: const ValueKey('flange-centerline'),
            unit: _unitSuffix,
            onChanged: (v) => _updateMeasurements(
                _draft.measurements.copyWith(centerlineMm: () => _mm(v))),
          ),
        ),
        CriterionTile(
          result: e.of(FlangeCriterion.rotation),
          valueLine: line(FlangeCriterion.rotation),
          input: _numField(
            _rotation,
            context.tr(pl: 'Przesunięcie otworów', en: 'Bolt-hole offset'),
            key: const ValueKey('flange-rotation'),
            unit: _unitSuffix,
            onChanged: (v) => _updateMeasurements(
                _draft.measurements.copyWith(rotationMm: () => _mm(v))),
          ),
        ),
        const Divider(height: 20),
        Text(
          context.tr(
              pl: 'Szczelina między powierzchniami — punkty po obwodzie',
              en: 'Gap between the faces — points round the circumference'),
          style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: context.flangeColor(kText)),
        ),
        const SizedBox(height: 8),
        if (!m.knownLayout)
          Padding(
              key: _sections['gap'],
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                  _draft.unknownUnit
                      ? context.tr(
                          pl:
                              'Położenie punktów jest nieznane. Najpierw potwierdź jednostkę.',
                          en: 'Positions unknown. Confirm the unit first.')
                      : context.tr(
                          pl:
                              'Liczba pozycji w zapisie: ${m.gapPointCount}. Wybierz 4 lub 8 punktów i zmierz ponownie.',
                          en:
                              '${m.gapPointCount} positions saved. Select 4 or 8 points and measure again.'),
                  key: const ValueKey('flange-unknown-layout'),
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontWeight: FontWeight.w600))),
        if (_draft.unknownUnit)
          OutlinedButton.icon(
              key: const ValueKey('flange-recover-from-gap'),
              icon: const Icon(Icons.arrow_upward),
              label:
                  Text(context.tr(pl: 'Wybierz jednostkę', en: 'Select unit')),
              onPressed: () => _jump('measure'))
        else
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [
              for (final n in kGapPointCounts)
                ButtonSegment(
                    value: n,
                    label: Text(
                        context.tr(
                            pl: n == 4 ? '4 punkty' : '8 punktów',
                            en: '$n points'),
                        key: ValueKey('flange-points-$n'))),
            ],
            selected: m.knownLayout ? {m.gapPointCount} : <int>{},
            emptySelectionAllowed: !m.knownLayout,
            onSelectionChanged: (s) => unawaited(_setGapPoints(s.first)),
          ),
        if (!m.knownLayout)
          Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('${unplacedReadings(_draft, en: en)} ($_unitSuffix)',
                  key: const ValueKey('flange-unplaced-gaps')))
        else ...[
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              context.tr(
                  pl: '0° = góra (godz. 12), dalej zgodnie z zegarem. Dla DN ≥ '
                      '$kEightPointMinDn — 8 punktów (PCC-1 §11.3: przy '
                      'dokręcaniu ≥ 8 miejsc).',
                  en: '0° = top (12 o’clock), then clockwise. For DN ≥ '
                      '$kEightPointMinDn — 8 points (PCC-1 §11.3: ≥ 8 places '
                      'while tightening).'),
              style: TextStyle(
                  fontSize: 12,
                  color: context.flangeColor(kTextMut),
                  height: 1.35),
            ),
          ),
          Padding(
              key: _sections['gap'],
              padding: const EdgeInsets.only(top: 8),
              child: _gapGrid(m)),
        ],
        if (gapSummary(_draft, en: en) case final summary?)
          Container(
            margin: const EdgeInsets.only(top: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(summary,
                key: const ValueKey('flange-extremes'),
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.w700)),
          ),
        const SizedBox(height: 12),
        CriterionTile(
          result: e.of(FlangeCriterion.parallelism),
          valueLine: line(FlangeCriterion.parallelism),
        ),
        CriterionTile(
          result: e.of(FlangeCriterion.spacing),
          valueLine: line(FlangeCriterion.spacing),
        ),
        const Divider(height: 20),
        CriterionTile(
          result: e.of(FlangeCriterion.force),
          valueLine: line(FlangeCriterion.force),
          input: Column(
            children: [
              for (final f in AlignmentForce.values)
                ChoiceRow(
                  key: ValueKey('flange-force-${f.name}'),
                  selected: m.force == f,
                  color: f == AlignmentForce.light
                      ? context.flangeColor(kPass)
                      : context.flangeColor(kFail),
                  label: forceLabel(f, en: en),
                  onTap: () => _updateMeasurements(_draft.measurements.copyWith(
                      force: () => _draft.measurements.force == f ? null : f)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _gapGrid(FlangeMeasurements m) {
    final n = m.gapPointCount;
    return LayoutBuilder(builder: (context, c) {
      final minWidth = MediaQuery.textScalerOf(context).scale(108);
      final cols = c.maxWidth >= 4 * minWidth + 24
          ? 4
          : c.maxWidth >= 2 * minWidth + 8
              ? 2
              : 1;
      const gap = 8.0;
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: 10,
        children: [
          for (var i = 0; i < n; i++)
            SizedBox(
              width: w,
              child: _numField(
                _gaps[i],
                '${fmtNum(gapPointAngle(i, n), decimals: 0, en: _en)}°',
                key: ValueKey('flange-gap-$i'),
                unit: _unitSuffix,
                onChanged: (v) =>
                    _updateMeasurements(_draft.measurements.withGap(i, _mm(v))),
              ),
            ),
        ],
      );
    });
  }

  Widget _tolerancesSection(bool en) {
    final t = _draft.tolerances;
    final u = _draft.unit;
    void setLimit(String v, FlangeTolerances Function(DualLimit) apply) {
      final value = parseDecimal(v) ?? 0;
      _update(_draft.copyWith(tolerances: apply(DualLimit.entered(value, u))));
    }

    final maxText = u == LengthUnit.mm
        ? '${fmtNum(kMaxLimitMm, en: en)} mm'
        : '${fmtNum(kMaxLimitMm / kMmPerInch, en: en)}"';
    String? err(DualLimit l) => l.isValid
        ? null
        : context.tr(
            pl: 'Wpisz wartość większą od 0, najwyżej $maxText',
            en: 'Enter a value above 0, at most $maxText');
    String lim(DualLimit l) => l.isValid ? formatLimit(l, u, en: en) : '?';
    final looser = t.looserThanPcc1(u);
    final (titleText, titleColor) = t.isPcc1
        ? (
            context.tr(
                pl: '$kPcc1Edition zał. E', en: '$kPcc1Edition Appendix E'),
            context.flangeColor(kText)
          )
        : !t.isValid
            ? (
                context.tr(
                    pl: 'Nieważne — popraw albo przywróć PCC-1',
                    en: 'Invalid — correct or restore PCC-1'),
                context.flangeColor(kFail)
              )
            : looser.isNotEmpty
                ? (
                    context.tr(
                        pl: 'Własne — luźniejsze niż PCC-1',
                        en: 'Custom — looser than PCC-1'),
                    context.flangeColor(kFail)
                  )
                : (
                    context.tr(
                        pl: 'Własne (specyfikacja zakładu)',
                        en: 'Custom (plant specification)'),
                    context.flangeColor(kWarn)
                  );
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Tolerancje', en: 'Tolerances'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      children: [
        ExpansionTile(
          key: const ValueKey('flange-tol-tile'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: EdgeInsets.zero,
          title: Text(
            titleText,
            key: const ValueKey('flange-tol-title'),
            style: TextStyle(
                fontSize: 14.5, fontWeight: FontWeight.w700, color: titleColor),
          ),
          subtitle: Text(
            '${lim(t.centerline)} · ${lim(t.parallelism)} · '
            '${lim(t.rotation)} · '
            '${t.gapFactorValid ? fmtNum(t.gapFactor, decimals: 8, en: en) : '?'} × '
            '${context.tr(pl: 'uszczelka', en: 'gasket')}',
            style:
                TextStyle(fontSize: 12, color: context.flangeColor(kTextSec)),
          ),
          childrenPadding: const EdgeInsets.only(bottom: 12),
          children: [
            Text(
              context.tr(
                  pl: 'Domyślnie $kPcc1Edition zał. E. Wpisz wymagania zakładu w jednostce pomiaru. Granice w calach i mm różnią się po przeliczeniu.',
                  en: 'Defaults follow $kPcc1Edition Appendix E. Enter plant limits in the unit measured. Inch and metric limits differ after conversion.'),
              style: TextStyle(
                  fontSize: 12,
                  color: context.flangeColor(kTextMut),
                  height: 1.35),
            ),
            const SizedBox(height: 12),
            _numField(
              _tolCenter,
              context.tr(pl: 'Przesunięcie osi', en: 'Centerline offset'),
              key: const ValueKey('flange-tol-centerline'),
              unit: _unitSuffix,
              error: err(t.centerline),
              onChanged: (v) =>
                  setLimit(v, (l) => _draft.tolerances.copyWith(centerline: l)),
            ),
            const SizedBox(height: 10),
            _numField(
              _tolPar,
              context.tr(pl: 'Równoległość', en: 'Parallelism'),
              key: const ValueKey('flange-tol-parallelism'),
              unit: _unitSuffix,
              error: err(t.parallelism),
              onChanged: (v) => setLimit(
                  v, (l) => _draft.tolerances.copyWith(parallelism: l)),
            ),
            const SizedBox(height: 10),
            _numField(
              _tolRot,
              context.tr(pl: 'Przesunięcie otworów', en: 'Hole offset'),
              key: const ValueKey('flange-tol-rotation'),
              unit: _unitSuffix,
              error: err(t.rotation),
              onChanged: (v) =>
                  setLimit(v, (l) => _draft.tolerances.copyWith(rotation: l)),
            ),
            const SizedBox(height: 10),
            _numField(
              _tolFactor,
              context.tr(pl: 'Mnożnik szczeliny', en: 'Gap factor'),
              key: const ValueKey('flange-tol-factor'),
              helper: context.tr(
                  pl: 'Limit szczeliny = mnożnik × grubość uszczelki',
                  en: 'Gap limit = factor × gasket thickness'),
              unit: '×',
              error: t.gapFactorValid
                  ? null
                  : context.tr(
                      pl: 'Wpisz wartość większą od 0, najwyżej '
                          '${fmtNum(kMaxGapFactor, en: en)}',
                      en: 'Enter a value above 0, at most '
                          '${fmtNum(kMaxGapFactor, en: en)}'),
              onChanged: (v) => _update(_draft.copyWith(
                  tolerances: _draft.tolerances
                      .copyWith(gapFactor: parseDecimal(v) ?? 0))),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('flange-tol-reset'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(kMinTapTarget)),
              onPressed: t.isPcc1
                  ? null
                  : () => setState(() {
                        _draft =
                            _draft.copyWith(tolerances: FlangeTolerances.pcc1);
                        _dirty = true;
                        _bindTolerances();
                      }),
              icon: const Icon(Icons.restore),
              label:
                  Text(context.tr(pl: 'Przywróć PCC-1', en: 'Restore PCC-1')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _checklistSection(FlangeEvaluation e, bool en) {
    return QuoteSection(
      adaptToDark: true,
      title:
          context.tr(pl: 'Lista kontrolna montażu', en: 'Assembly checklist'),
      subtitle: context.tr(
          pl: 'Odhacz dopiero, gdy sprawdzone na obiekcie.',
          en: 'Tick only once checked on site.'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      children: [
        for (final i in FlangeChecklistItem.values)
          CheckboxListTile(
            key: ValueKey('flange-item-${i.name}'),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            value: _draft.checked.contains(i),
            activeColor: context.flangeColor(kPass),
            checkColor: Theme.of(context).brightness == Brightness.dark
                ? Colors.black
                : Colors.white,
            onChanged: (v) {
              final next = {..._draft.checked};
              if (v ?? false) {
                next.add(i);
              } else {
                next.remove(i);
              }
              _update(_draft.copyWith(checked: next));
            },
            title: Text(checklistTitle(i, en: en),
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
            subtitle: Text(checklistHint(i, en: en),
                style: TextStyle(
                    fontSize: 12,
                    color: context.flangeColor(kTextMut),
                    height: 1.35)),
          ),
        ExpansionTile(
          key: const ValueKey('flange-defects'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: EdgeInsets.zero,
          title: Text(
              context.tr(
                  pl: 'PCC-1 zał. D — dopuszczalne rysy i wżery',
                  en: 'PCC-1 Appendix D — allowable scratches and pits'),
              style: TextStyle(
                  fontSize: 13.5, color: context.flangeColor(kTextSec))),
          childrenPadding: const EdgeInsets.only(bottom: 12),
          children: const [DefectDepthTable()],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: OutlinedButton.icon(
            key: const ValueKey('flange-torque'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(kMinTapTarget)),
            onPressed: _openBoltTorque,
            icon: const Icon(Icons.build_outlined),
            label: Text(context.tr(
                pl: 'Moment śrub — kalkulator',
                en: 'Bolt torque — calculator')),
          ),
        ),
      ],
    );
  }

  Widget _actionsSection() {
    return QuoteSection(
      adaptToDark: true,
      title: context.tr(pl: 'Protokół', en: 'Protocol'),
      children: [
        FilledButton.icon(
          key: const ValueKey('flange-save'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            backgroundColor: kArc,
            foregroundColor: kOnArc,
          ),
          onPressed: _loading || _writing ? null : _save,
          icon: const Icon(Icons.save_outlined),
          label: Text(context.tr(pl: 'Zapisz protokół', en: 'Save protocol'),
              style: TextStyle(fontWeight: FontWeight.w800)),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('flange-share-text'),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(kMinTapTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
                onPressed: _sharing
                    ? null
                    : () => _share(_draft, FlangeShareFormat.text),
                icon: const Icon(Icons.share_outlined),
                label: Text(context.tr(pl: 'Tekst', en: 'Text')),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('flange-share-pdf'),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(kMinTapTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
                onPressed: _sharing
                    ? null
                    : () => _share(_draft, FlangeShareFormat.pdf),
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('PDF'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _historyTab() {
    if (_loading) {
      return Center(
          child: CircularProgressIndicator(color: context.flangeColor(kArc)));
    }
    final sorted = [..._history]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return ListView(
      key: const ValueKey('flange-history-list'),
      padding: _pagePadding,
      children: [
        if (_historyReadFailed)
          QuoteNotice(
            key: const ValueKey('flange-history-read-failed'),
            color: context.flangeColor(kFail),
            icon: Icons.report_problem_outlined,
            text: context.tr(
                pl: 'Nie udało się odczytać zapisanej historii. Przed zapisem '
                    'aplikacja zachowa jej kopię albo wstrzyma zapis.',
                en: 'Could not read saved history. Before saving, the app '
                    'will preserve a copy or pause the write.'),
          )
        else if (_historyDamaged)
          QuoteNotice(
            key: const ValueKey('flange-history-damaged'),
            color: context.flangeColor(kFail),
            icon: Icons.report_problem_outlined,
            text: context.tr(
                pl: 'Zapisana historia była częściowo nieczytelna — pokazano to, '
                    'co dało się odczytać. Przed następnym zapisem aplikacja '
                    'zachowa kopię surowych danych.',
                en: 'The saved history was partly unreadable — showing what '
                    'could be read. Before the next save the app keeps a copy '
                    'of the raw data.'),
          ),
        if (sorted.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Text(
              context.tr(
                  pl: 'Brak zapisanych protokołów. Wypełnij protokół i dotknij '
                      '„Zapisz protokół”.',
                  en: 'No saved protocols yet. Fill in the protocol and tap '
                      '“Save protocol”.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: context.flangeColor(kTextSec)),
            ),
          ),
        for (final c in sorted)
          FlangeHistoryCard(
            key: ValueKey('flange-h-${c.id}'),
            check: c,
            onOpen: () => unawaited(_openDraft(c)),
            onDuplicate: () => unawaited(_duplicate(c)),
            onShareText: () => unawaited(_share(c, FlangeShareFormat.text)),
            onSharePdf: () => unawaited(_share(c, FlangeShareFormat.pdf)),
            onDelete: () => unawaited(_delete(c)),
          ),
      ],
    );
  }
}
