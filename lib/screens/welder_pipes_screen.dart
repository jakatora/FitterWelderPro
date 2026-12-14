import 'package:flutter/foundation.dart' show listEquals;
import '../widgets/workshop_app_bar.dart';
import '../widgets/workshop_form_dialog.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../data/heat_tint.dart';
import '../data/tungsten.dart';
import '../database/weld_param_dao.dart';
import '../services/account_service.dart';
import '../services/weld_timer_service.dart';
import 'welder_tools_screen.dart' show startPurgeCountdown;
import '../database/approved_weld_param_dao.dart';
import '../domain/welder_pipes/purge_estimate.dart';
import '../domain/welder_pipes/tig_start_params.dart';
import '../i18n/app_language.dart';
import '../models/weld_param.dart';
import '../models/approved_weld_param.dart';
import '../widgets/help_button.dart';
import '../widgets/number_field.dart';
import '../widgets/workspace_body.dart';
import '../widgets/field_pair.dart';
import '../widgets/empty_state.dart';
import '../widgets/field_caption.dart';

// The bundled font lacks oxygen subscripts and some arrows.
const _pipeFallback = ['Segoe UI', 'Noto Sans', 'Arial Unicode MS'];

enum WeldingMethod { tigWire, tigNoWire }

/// Etykieta metody z kolumny `weld_params.method`. Ekran zapisuje TIG
/// (`TIG_WIRE` / `TIG_AUTOGEN`), asystent także `MAG`, `MMA` i `OTHER`;
/// nieznana wartość jest pokazywana tak, jak leży w bazie.
String weldParamMethodLabel(String method, {required bool en}) =>
    switch (method) {
      'TIG_WIRE' => en ? 'TIG with filler' : 'TIG z drutem',
      'TIG_AUTOGEN' => en ? 'TIG without filler' : 'TIG bez drutu',
      'MAG' => 'MIG/MAG',
      'MMA' => en ? 'Stick / MMA' : 'MMA (elektroda otulona)',
      'OTHER' => en ? 'Other process' : 'Inny proces',
      _ => method,
    };

/// Liczba z „Moich parametrów" albo „—", gdy jej nie podano. Kolumny są
/// NOT NULL, więc brak (np. średnica niepodyktowana asystentowi, gaz przy
/// MMA) leży w bazie jako 0 — „Ø0.0" wyglądało jak zmierzona wartość.
String weldParamValue(double v, int digits, {String unit = ''}) =>
    v > 0 ? '${_editText(v, digits)}$unit' : '—';

/// Tekst pola edycji: pusty dla „nie podano" (0).
String _editText(double v, int digits) {
  if (!v.isFinite || v <= 0) return '';
  final fixed = v.toStringAsFixed(digits);
  return double.tryParse(fixed) == v ? fixed : v.toString();
}

// One physical pipe across AMP, purge and the new-record form. No automatic
// transfer of estimates into the welder's actual machine settings.
class _PipeDraft {
  final diameter = TextEditingController(text: '60.3');
  final wall = TextEditingController(text: '2.0');
  String material = 'SS';

  void dispose() {
    diameter.dispose();
    wall.dispose();
  }
}

final _pipeSizePattern = RegExp(r'^ø?\s*([0-9.]+)\s*[×x*]\s*t?\s*([0-9.]+)$');

/// Null means a text search, true/false a complete OD × wall query.
bool? _matchesDimensions(String query, double diameter, double wall) {
  final dims = _pipeSizePattern.firstMatch(query);
  if (dims == null) return null;
  return parseDecimal(dims[1]) == diameter && parseDecimal(dims[2]) == wall;
}

class WelderPipesScreen extends StatefulWidget {
  const WelderPipesScreen({super.key});

  @override
  State<WelderPipesScreen> createState() => _WelderPipesScreenState();
}

class _WelderPipesScreenState extends State<WelderPipesScreen> with SingleTickerProviderStateMixin {
  late final TabController _tab;

  final _pipe = _PipeDraft();
  WeldingMethod _method = WeldingMethod.tigWire;

  void _useStarter(ApprovedWeldParam item) {
    FocusScope.of(context).unfocus();
    _pipe.diameter.text = _editText(item.diameterMm, 1);
    _pipe.wall.text = _editText(item.wallThicknessMm, 2);
    _pipe.material = item.baseMaterial;
    _tab.animateTo(item.wallThicknessMm <= 3 ? 0 : 1);
  }

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 4, vsync: this);
    _tab.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _tab.dispose();
    _pipe.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: workshopAppBar(context,
          title: Text(_tr('Parametry rur', 'Pipe welding parameters')),
          actions: [HelpButton(help: kHelpWelderPipes)],
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            controller: _tab,
            tabs: [
              const Tab(text: 'AMP'),
              Tab(text: _tr('Gazy', 'Gases')),
              // Dane startowe dostarczone z aplikacją — nie zestawy WPS
              // zakładu (te są w Bibliotece WPS).
              Tab(text: _tr('Startowe', 'Starter')),
              Tab(text: _tr('Moje parametry', 'My parameters')),
            ],
          ),
        ),
      body: WorkspaceBody(child: Column(
          children: [
            if (_tab.index != 1 && _tab.index != 3)
              Padding(
                padding: EdgeInsets.fromLTRB(12, 12, 12, MediaQuery.viewPaddingOf(context).bottom),
                child: Row(
                  children: [
                    Text(_tr('Metoda:', 'Method:')),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<WeldingMethod>(
          isDense: !FieldCaption.expandedFor(context),
          itemHeight: FieldCaption.expandedFor(context) ? null : kMinInteractiveDimension,
                        isExpanded: true,
                        initialValue: _method,
                        items: [
                          DropdownMenuItem(value: WeldingMethod.tigWire, child: Text(_tr('TIG z drutem', 'TIG with filler'))),
                          DropdownMenuItem(value: WeldingMethod.tigNoWire, child: Text(_tr('TIG bez drutu', 'TIG without filler'))),
                        ],
                        onChanged: (v) => setState(() => _method = v ?? WeldingMethod.tigWire),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: TabBarView(
                controller: _tab,
                children: [
                  _AmpTab(methodGetter: () => _method, pipe: _pipe),
                  _GasTab(pipe: _pipe),
                  _ApprovedAmpTab(methodGetter: () => _method, pipe: _pipe, onUse: _useStarter),
                  _MyParamsTab(methodGetter: () => _method, pipe: _pipe),
                ],
              ),
            ),
          ],
        )),
    );
  }
}

class _MyParamsTab extends StatefulWidget {
  final WeldingMethod Function() methodGetter;
  final _PipeDraft pipe;
  const _MyParamsTab({required this.methodGetter, required this.pipe});

  @override
  State<_MyParamsTab> createState() => _MyParamsTabState();
}

class _MyParamsTabState extends State<_MyParamsTab> {
  final _dao = WeldParamDao();
  final _search = TextEditingController();
  final _account = AccountService.instance;
  final _privateDialogs = <Route<bool>>{};
  late int _sessionRevision;
  final _uuid = const Uuid();
  late Future<List<WeldParam>> _future;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _sessionRevision = _account.sessionRevision;
    _account.addListener(_accountChanged);
    _refresh();
  }

  void _accountChanged() {
    if (!mounted || _sessionRevision == _account.sessionRevision) return;
    _sessionRevision = _account.sessionRevision;
    for (final route in List.of(_privateDialogs)) {
      route.navigator?.removeRoute(route, false);
    }
    _privateDialogs.clear();
    _search.clear();
    setState(_refresh);
  }

  Future<bool?> _ownedDialog(
      {required BuildContext context, required WidgetBuilder builder}) async {
    final route = DialogRoute<bool>(context: context, builder: builder);
    _privateDialogs.add(route);
    try {
      return await Navigator.of(context, rootNavigator: true).push(route);
    } finally {
      _privateDialogs.remove(route);
    }
  }

  Future<bool> _confirmDiscard(BuildContext context) async {
    return await _ownedDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(_tr('Porzucić zmiany?', 'Discard changes?')),
            content: Text(_tr('Wpisane parametry zostaną utracone.',
                'The parameters you entered will be lost.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false),
                  child: Text(_tr('Wróć do edycji', 'Keep editing'))),
              TextButton(onPressed: () => Navigator.pop(ctx, true),
                  child: Text(_tr('Porzuć', 'Discard'))),
            ],
          ),
        ) ?? false;
  }

  @override
  void dispose() {
    _account.removeListener(_accountChanged);
    _search.dispose();
    super.dispose();
  }

  void _refresh() {
    _future = _dao.listAll();
  }

  Future<bool> _tryWrite(BuildContext feedbackContext, Future<void> Function() write,
      {bool showError = true}) async {
    if (!mounted || !feedbackContext.mounted) return false;
    final revision = _sessionRevision;
    try {
      await write();
      return mounted && revision == _account.sessionRevision;
    } catch (_) {
      if (showError && mounted && feedbackContext.mounted && revision == _account.sessionRevision) {
        ScaffoldMessenger.of(feedbackContext).showSnackBar(SnackBar(content: Text(
          _tr('Nie udało się zmienić zapisu. Spróbuj ponownie.', 'Could not change the saved record. Please try again.'))));
      }
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final created = await _showAddDialog(context);
          if (created == true && mounted) {
            _search.clear();
            setState(_refresh);
          }
        },
        icon: const Icon(Icons.add),
        label: Text(_tr('Dodaj', 'Add')),
      ),
      body: WorkspaceBody(child: FutureBuilder<List<WeldParam>>(
        future: _future,
        builder: (context, snap) {
          final items = snap.data ?? const <WeldParam>[];

          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }

          // Error UI: DB read can fail (locked file, schema migration, etc.).
          // Without this branch the welder would just see "No saved entries"
          // and lose their data with no recovery path on a noisy shop floor.
          if (snap.hasError) {
            return SingleChildScrollView(
              child: EmptyState(
                icon: Icons.sync_problem,
                title: _tr('Nie udało się wczytać zapisanych parametrów.', 'Could not load saved parameters.'),
                actionLabel: _tr('Spróbuj ponownie', 'Retry'),
                actionIcon: Icons.refresh,
                onAction: () => setState(_refresh),
              ),
            );
          }

          if (items.isEmpty) {
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 100),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(Icons.bookmark_border, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 10),
                    Text(_tr('Zachowaj swoje ustawienia', 'Keep your settings'),
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Text(_tr('Wybierz „Dodaj”. Wymiary rury, materiał i metoda są już wpisane. Uzupełnij rzeczywisty prąd i opcjonalnie pozostałe ustawienia.',
                        'Select Add. Pipe dimensions, material and method are filled in. Enter your actual current and any other settings.')),
                    if (_account.localOwnerId != null) ...[
                      const SizedBox(height: 12),
                      Text(_tr('Wpisy utworzone bez logowania pozostają w trybie gościa.',
                          'Entries created without signing in remain in guest mode.')),
                    ],
                  ]),
                ),
              ),
            );
          }

          final query = _search.text.trim().toLowerCase().replaceAll(',', '.');
          final filtered = items.where((p) {
            if (query.isEmpty) return true;
            if (_matchesDimensions(query, p.diameterMm, p.wallThicknessMm) case final match?) {
              return match;
            }
            final text = [
              _methodLabelDb(p.method), p.baseMaterial, p.welderModel, p.diameterMm,
              p.wallThicknessMm, p.amps, p.nozzleType, p.nozzleSize, p.note,
            ].whereType<Object>().join(' ').toLowerCase().replaceAll(',', '.');
            return query.split(RegExp(r'\s+')).every(text.contains);
          }).toList();
          return ListView.separated(
            padding: EdgeInsets.fromLTRB(12, 12, 12, 100 + MediaQuery.viewPaddingOf(context).bottom),
            itemCount: filtered.length + 1,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, i) {
              if (i == 0) {
                return TextField(
                  key: const ValueKey('pipe-search'),
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: FieldCaption.expandedFor(context)
                        ? _tr('Szukaj', 'Search')
                        : _tr('Wymiar, spawarka, notatka', 'Size, welder, note'),
                    suffixIcon: _search.text.isEmpty ? null : IconButton(
                      tooltip: _tr('Wyczyść', 'Clear'),
                      onPressed: () => setState(_search.clear),
                      icon: const Icon(Icons.clear)),
                    helperText: filtered.isEmpty ? _tr('Brak pasujących parametrów.', 'No matching settings.') : null,
                    helperMaxLines: 2,
                  ),
                  onChanged: (_) => setState(() {}),
                );
              }
              final p = filtered[i - 1];
              return Card(
                child: ListTile(
                  title: Text(
                    '${_methodLabelDb(p.method)} | ${p.baseMaterial} | Ø${weldParamValue(p.diameterMm, 1)} × t${weldParamValue(p.wallThicknessMm, 2)}',
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(weldParamValue(p.amps, 0, unit: ' A'),
                        style: TextStyle(color: Theme.of(context).colorScheme.primary,
                            fontSize: 18, fontWeight: FontWeight.w700)),
                      if (p.welderModel?.trim().isNotEmpty == true)
                        Text('${_tr('Spawarka', 'Welder')}: ${p.welderModel}'),
                      if (p.electrodeMm > 0 || p.torchGasLpm > 0 || p.purgeLpm > 0 ||
                          p.diameterMm <= 0)
                        Text('${_tr('Elektroda', 'Electrode')}: ${weldParamValue(p.electrodeMm, 1)}  |  '
                            '${_tr('Palnik', 'Torch')}: ${weldParamValue(p.torchGasLpm, 1, unit: ' L/min')}  |  '
                            'Purge: ${weldParamValue(p.purgeLpm, 1, unit: ' L/min')}'),
                      if (_nozzleText(p).isNotEmpty)
                        Text('${_tr('Dysza', 'Nozzle')}: ${_nozzleText(p)}'),
                      if (p.note?.trim().isNotEmpty == true)
                        Text('${_tr('Notatka', 'Note')}: ${p.note}'),
                    ],
                  ),
                  onTap: () async {
                    final changed = await _showViewEditDialog(context, p);
                    if (changed == true && mounted) {
                      _search.clear();
                      setState(_refresh);
                    }
                  },
                  trailing: IconButton(
                    tooltip: _tr('Usuń', 'Delete'),
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      final confirm = await _ownedDialog(
                        context: context,
                        builder: (dctx) => AlertDialog(
                          title: Text(_tr('Usunąć zapisane parametry?', 'Delete saved parameters?')),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dctx, false),
                              child: Text(_tr('Anuluj', 'Cancel')),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(dctx, true),
                              child: Text(_tr('Usuń', 'Delete')),
                            ),
                          ],
                        ),
                      );
                      if (confirm != true || !mounted || !context.mounted) return;
                      if (await _tryWrite(context, () => _dao.deleteById(p.id)) && mounted) {
                        setState(() => _refresh());
                      }
                    },
                  ),
                ),
              );
            },
          );
        },
      )),
    );
  }

  String _nozzleText(WeldParam p) {
    final t = (p.nozzleType ?? '').trim();
    final s = (p.nozzleSize ?? '').trim();
    if (t.isEmpty && s.isEmpty) return '';
    if (t.isEmpty) return s;
    if (s.isEmpty) return t;
    return '$t $s';
  }

  String _methodLabelDb(String method) =>
      weldParamMethodLabel(method, en: AppLanguageController.isEnglish);

  String _methodToDb(WeldingMethod m) {
    switch (m) {
      case WeldingMethod.tigWire:
        return 'TIG_WIRE';
      case WeldingMethod.tigNoWire:
        return 'TIG_AUTOGEN';
    }
  }

  String? _checkWall(String? wall, String diameter) {
    final t = parseDecimal(wall);
    final od = parseDecimal(diameter);
    if (t == null || t <= 0) return _tr('Wpisz liczbę > 0', 'Enter a number > 0');
    if (od != null && od > 0 && 2 * t >= od) {
      return _tr('Ścianka musi być cieńsza niż połowa OD.',
          'Wall must be less than half the OD.');
    }
    return null;
  }

  Future<bool?> _showAddDialog(BuildContext context) async {
    final formKey = GlobalKey<FormState>();

    String baseMaterial = widget.pipe.material;
    WeldingMethod method = widget.methodGetter();
    double electrode = 0;

    final diameterCtrl = TextEditingController(text: widget.pipe.diameter.text);
    final wallCtrl = TextEditingController(text: widget.pipe.wall.text);
    final welderModelCtrl = TextEditingController(text: '');
    final torchGasCtrl = TextEditingController();
    final nozzleTypeCtrl = TextEditingController(text: '');
    final nozzleSizeCtrl = TextEditingController(text: '');
    final purgeCtrl = TextEditingController();
    final ampsCtrl = TextEditingController();
    final noteCtrl = TextEditingController(text: '');
    final outletHolesCtrl = TextEditingController();
    String tempo = 'NORMAL';

    String? reqInt0(String? v) {
      if ((v ?? '').trim().isEmpty) return null;
      final x = int.tryParse((v ?? '').trim());
      if (x == null || x < 0) return _tr('Wpisz liczbę całkowitą ≥ 0', 'Enter an integer ≥ 0');
      return null;
    }

    String? reqNum(String? v) {
      final x = parseDecimal(v);
      if (x == null || x <= 0) return _tr('Wpisz liczbę > 0', 'Enter a number > 0');
      return null;
    }

    // Gazy opcjonalne — te same reguły co w edycji wpisu.
    String? optNum(String? v) => (v ?? '').trim().isEmpty ? null : reqNum(v);

    final controllers = [
      diameterCtrl, wallCtrl, welderModelCtrl, torchGasCtrl, nozzleTypeCtrl,
      nozzleSizeCtrl, purgeCtrl, ampsCtrl, noteCtrl, outletHolesCtrl,
    ];
    List<Object> values() => [
      baseMaterial, method, electrode, tempo, ...controllers.map((c) => c.text),
    ];
    final initial = values();
    return _ownedDialog(
      context: context,
      builder: (ctx) {
        return _PipeParamDialog(
          title: _tr('Nowe parametry rury', 'New pipe parameters'),
          cancelLabel: _tr('Anuluj', 'Cancel'),
          saveLabel: _tr('Zapisz', 'Save'),
          formKey: formKey,
          controllers: controllers,
          isDirty: () => !listEquals(initial, values()),
          confirmDiscard: _confirmDiscard,
          content: SizedBox(
            width: 520,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Materiał spawany', 'Welded material'),
                        builder: (fieldLabel, _) => DropdownButtonFormField<String>(
                          isDense: !FieldCaption.expandedFor(context),
                          itemHeight: FieldCaption.expandedFor(context)
                              ? null
                              : kMinInteractiveDimension,
                          isExpanded: true,
                          initialValue: baseMaterial,
                          decoration: InputDecoration(labelText: fieldLabel),
                          items: [
                            DropdownMenuItem(
                              value: 'SS',
                              child: Text(_tr('SS (nierdzewna)', 'SS (stainless)')),
                            ),
                            DropdownMenuItem(
                              value: 'CS',
                              child: Text(_tr('CS (czarna)', 'CS (carbon steel)')),
                            ),
                            const DropdownMenuItem(value: 'DUPLEX', child: Text('Duplex')),
                            DropdownMenuItem(value: 'AL', child: Text(_tr('Aluminium', 'Aluminum'))),
                          ],
                          onChanged: (v) => baseMaterial = v ?? 'SS',
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Metoda', 'Method'),
                        builder: (fieldLabel, _) => DropdownButtonFormField<WeldingMethod>(
                          isDense: !FieldCaption.expandedFor(context),
                          itemHeight: FieldCaption.expandedFor(context)
                              ? null
                              : kMinInteractiveDimension,
                          isExpanded: true,
                          initialValue: method,
                          decoration: InputDecoration(labelText: fieldLabel),
                          items: [
                            DropdownMenuItem(
                              value: WeldingMethod.tigWire,
                              child: Text(_tr('TIG z drutem', 'TIG with filler')),
                            ),
                            DropdownMenuItem(
                              value: WeldingMethod.tigNoWire,
                              child: Text(_tr('TIG bez drutu', 'TIG without filler')),
                            ),
                          ],
                          onChanged: (v) => method = v ?? widget.methodGetter(),
                        ),
                      ),
                    ),
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Średnica rury OD [mm]', 'Pipe OD [mm]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: diameterCtrl,
                          validator: reqNum,
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Grubość ścianki t [mm]', 'Wall thickness t [mm]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: wallCtrl,
                          validator: (v) => _checkWall(v, diameterCtrl.text),
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Ampery [A]', 'Amps [A]'),
                      builder: (fieldLabel, _) => TextFormField(
                        controller: ampsCtrl,
                        validator: reqNum,
                        keyboardType: numberKeyboard(),
                        inputFormatters: numberInputFormatters(),
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Rozmiar elektrody [mm]', 'Electrode size [mm]'),
                      builder: (fieldLabel, _) => DropdownButtonFormField<double>(
                        isDense: !FieldCaption.expandedFor(context),
                        itemHeight: FieldCaption.expandedFor(context)
                            ? null
                            : kMinInteractiveDimension,
                        isExpanded: true,
                        initialValue: electrode,
                        decoration: InputDecoration(labelText: fieldLabel),
                        items: const [
                          DropdownMenuItem(value: 0.0, child: Text('—')),
                          DropdownMenuItem(value: 1.0, child: Text('1.0')),
                          DropdownMenuItem(value: 1.6, child: Text('1.6')),
                          DropdownMenuItem(value: 2.4, child: Text('2.4')),
                          DropdownMenuItem(value: 3.2, child: Text('3.2')),
                          DropdownMenuItem(value: 4.0, child: Text('4.0')),
                        ],
                        onChanged: (v) => electrode = v ?? 0,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Gaz na palnik [L/min]', 'Torch gas [L/min]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: torchGasCtrl,
                          validator: optNum,
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Gaz do środka (purge) [L/min]', 'Internal gas (purge) [L/min]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: purgeCtrl,
                          validator: optNum,
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Model spawarki (opcjonalnie)', 'Welder model (optional)'),
                      builder: (fieldLabel, _) => TextFormField(
                        controller: welderModelCtrl,
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Rodzaj dyszy', 'Nozzle type'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: nozzleTypeCtrl,
                          decoration: InputDecoration(
                            labelText: fieldLabel,
                            hintText: _tr(
                              'Np. gas lens',
                              'E.g. gas lens',
                            ),
                          ),
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Rozmiar dyszy', 'Nozzle size'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: nozzleSizeCtrl,
                          decoration: InputDecoration(
                            labelText: fieldLabel,
                            hintText: _tr('Np. #8', 'E.g. #8'),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Ilość otworów wylotowych', 'Number of outlet holes'),
                      helper: _tr(
                        'Opcjonalnie (np. dla purge)',
                        'Optional (for example for purge)',
                      ),
                      builder: (fieldLabel, fieldHelper) => TextFormField(
                        controller: outletHolesCtrl,
                        validator: reqInt0,
                        keyboardType: numberKeyboard(decimal: false),
                        inputFormatters: numberInputFormatters(decimal: false),
                        decoration: InputDecoration(
                          labelText: fieldLabel,
                          helperText: fieldHelper,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Tempo spawania', 'Welding pace'),
                      builder: (fieldLabel, _) => DropdownButtonFormField<String>(
                        isDense: !FieldCaption.expandedFor(context),
                        itemHeight: FieldCaption.expandedFor(context)
                            ? null
                            : kMinInteractiveDimension,
                        isExpanded: true,
                        initialValue: tempo,
                        items: [
                          DropdownMenuItem(
                            value: 'SLOW',
                            child: Text(_tr('Tempo: wolne', 'Pace: slow')),
                          ),
                          DropdownMenuItem(
                            value: 'NORMAL',
                            child: Text(_tr('Tempo: normalne', 'Pace: normal')),
                          ),
                          DropdownMenuItem(
                            value: 'FAST',
                            child: Text(_tr('Tempo: szybkie', 'Pace: fast')),
                          ),
                        ],
                        onChanged: (v) => tempo = v ?? 'NORMAL',
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Notatka (opcjonalnie)', 'Note (optional)'),
                      builder: (fieldLabel, _) => TextFormField(
                        controller: noteCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          save: () async {
            final now = DateTime.now().millisecondsSinceEpoch;
            final p = WeldParam(
              id: _uuid.v4(),
              method: _methodToDb(method),
              baseMaterial: baseMaterial,
              welderModel: welderModelCtrl.text.trim().isEmpty ? null : welderModelCtrl.text.trim(),
              diameterMm: parseDecimal(diameterCtrl.text)!,
              wallThicknessMm: parseDecimal(wallCtrl.text)!,
              electrodeMm: electrode,
              // Puste = nie podano (0), jak w edycji — CS bez formowania
              // nie wymaga wpisywania „0”.
              torchGasLpm: parseDecimal(torchGasCtrl.text) ?? 0,
              nozzleType: nozzleTypeCtrl.text.trim().isEmpty ? null : nozzleTypeCtrl.text.trim(),
              nozzleSize: nozzleSizeCtrl.text.trim().isEmpty ? null : nozzleSizeCtrl.text.trim(),
              purgeLpm: parseDecimal(purgeCtrl.text) ?? 0,
              amps: parseDecimal(ampsCtrl.text)!,
              outletHoles: int.tryParse(outletHolesCtrl.text.trim()) ?? 0,
              tempo: tempo,
              note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
              createdAt: now,
              updatedAt: now,
            );

            return _tryWrite(ctx, () => _dao.insert(p), showError: false);
          },
        );
      },
    );

  }

  Future<bool?> _showViewEditDialog(BuildContext context, WeldParam existing) async {
    final formKey = GlobalKey<FormState>();

    String baseMaterial = existing.baseMaterial;
    // The stored method, kept as it is: a MAG / MMA / OTHER entry (from the
    // assistant) must not turn into TIG just because it was opened here.
    String methodDb = existing.method;
    double electrode = existing.electrodeMm;
    const tigMethods = ['TIG_WIRE', 'TIG_AUTOGEN'];
    const materials = ['SS', 'CS', 'AL', 'DUPLEX'];
    const electrodes = [1.0, 1.6, 2.4, 3.2, 4.0];

    final diameterCtrl = TextEditingController(text: _editText(existing.diameterMm, 1));
    final wallCtrl = TextEditingController(text: _editText(existing.wallThicknessMm, 2));
    final welderModelCtrl = TextEditingController(text: existing.welderModel ?? '');
    final torchGasCtrl = TextEditingController(text: _editText(existing.torchGasLpm, 1));
    final nozzleTypeCtrl = TextEditingController(text: existing.nozzleType ?? '');
    final nozzleSizeCtrl = TextEditingController(text: existing.nozzleSize ?? '');
    final purgeCtrl = TextEditingController(text: _editText(existing.purgeLpm, 1));
    final ampsCtrl = TextEditingController(text: _editText(existing.amps, 0));
    final outletHolesCtrl = TextEditingController(text: (existing.outletHoles ?? 0).toString());
    String tempo = existing.tempo ?? 'NORMAL';
    final noteCtrl = TextEditingController(text: existing.note ?? '');

    String? reqInt0(String? v) {
      if ((v ?? '').trim().isEmpty) return null;
      final x = int.tryParse((v ?? '').trim());
      if (x == null || x < 0) return _tr('Wpisz liczbę całkowitą ≥ 0', 'Enter an integer ≥ 0');
      return null;
    }

    String? reqNum(String? v) {
      final x = parseDecimal(v);
      if (x == null || x <= 0) return _tr('Wpisz liczbę > 0', 'Enter a number > 0');
      return null;
    }

    // Gas flows may be "not given" (e.g. MMA has none): empty = 0 = „—".
    String? optNum(String? v) => (v ?? '').trim().isEmpty ? null : reqNum(v);
    double optValue(String text) =>
        text.trim().isEmpty ? 0 : (parseDecimal(text) ?? 0);

    final controllers = [
      diameterCtrl, wallCtrl, welderModelCtrl, torchGasCtrl, nozzleTypeCtrl,
      nozzleSizeCtrl, purgeCtrl, ampsCtrl, noteCtrl, outletHolesCtrl,
    ];
    List<Object> values() => [
      baseMaterial, methodDb, electrode, tempo, ...controllers.map((c) => c.text),
    ];
    final initial = values();
    return _ownedDialog(
      context: context,
      builder: (ctx) {
        return _PipeParamDialog(
          title: _tr('Edytuj parametry rury', 'Edit pipe parameters'),
          cancelLabel: _tr('Zamknij', 'Close'),
          saveLabel: _tr('Zapisz zmiany', 'Save changes'),
          formKey: formKey,
          controllers: controllers,
          isDirty: () => !listEquals(initial, values()),
          confirmDiscard: _confirmDiscard,
          content: SizedBox(
            width: 520,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Materiał spawany', 'Welded material'),
                        builder: (fieldLabel, _) => DropdownButtonFormField<String>(
                          isDense: !FieldCaption.expandedFor(context),
                          itemHeight: FieldCaption.expandedFor(context)
                              ? null
                              : kMinInteractiveDimension,
                          isExpanded: true,
                          initialValue: baseMaterial,
                          decoration: InputDecoration(labelText: fieldLabel),
                          items: [
                            DropdownMenuItem(
                              value: 'SS',
                              child: Text(_tr('SS (nierdzewna)', 'SS (stainless)')),
                            ),
                            DropdownMenuItem(
                              value: 'CS',
                              child: Text(_tr('CS (czarna)', 'CS (carbon steel)')),
                            ),
                            const DropdownMenuItem(value: 'DUPLEX', child: Text('Duplex')),
                            DropdownMenuItem(value: 'AL', child: Text(_tr('Aluminium', 'Aluminum'))),
                            // Other materials from existing entries.
                            if (!materials.contains(existing.baseMaterial))
                              DropdownMenuItem(
                                value: existing.baseMaterial,
                                child: Text(existing.baseMaterial),
                              ),
                          ],
                          onChanged: (v) => baseMaterial = v ?? existing.baseMaterial,
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Metoda', 'Method'),
                        builder: (fieldLabel, _) => DropdownButtonFormField<String>(
                          isDense: !FieldCaption.expandedFor(context),
                          itemHeight: FieldCaption.expandedFor(context)
                              ? null
                              : kMinInteractiveDimension,
                          isExpanded: true,
                          initialValue: methodDb,
                          decoration: InputDecoration(labelText: fieldLabel),
                          items: [
                            for (final m in [
                              ...tigMethods,
                              if (!tigMethods.contains(existing.method)) existing.method,
                            ])
                              DropdownMenuItem(
                                value: m,
                                child: Text(_methodLabelDb(m), overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: (v) => methodDb = v ?? existing.method,
                        ),
                      ),
                    ),
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Średnica rury OD [mm]', 'Pipe OD [mm]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: diameterCtrl,
                          validator: reqNum,
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Grubość ścianki t [mm]', 'Wall thickness t [mm]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: wallCtrl,
                          validator: (v) => _checkWall(v, diameterCtrl.text),
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Ampery [A]', 'Amps [A]'),
                      builder: (fieldLabel, _) => TextFormField(
                        controller: ampsCtrl,
                        validator: reqNum,
                        keyboardType: numberKeyboard(),
                        inputFormatters: numberInputFormatters(),
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Rozmiar elektrody [mm]', 'Electrode size [mm]'),
                      builder: (fieldLabel, _) => DropdownButtonFormField<double>(
                        isDense: !FieldCaption.expandedFor(context),
                        itemHeight: FieldCaption.expandedFor(context)
                            ? null
                            : kMinInteractiveDimension,
                        isExpanded: true,
                        initialValue: electrode,
                        decoration: InputDecoration(labelText: fieldLabel),
                        items: [
                          // A value outside the list (0 = not given) stays
                          // selectable instead of failing the dropdown.
                          if (!electrodes.contains(existing.electrodeMm))
                            DropdownMenuItem(
                              value: existing.electrodeMm,
                              child: Text(weldParamValue(existing.electrodeMm, 1)),
                            ),
                          for (final e in electrodes)
                            DropdownMenuItem(value: e, child: Text(e.toStringAsFixed(1))),
                        ],
                        onChanged: (v) => electrode = v ?? existing.electrodeMm,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Gaz na palnik [L/min]', 'Torch gas [L/min]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: torchGasCtrl,
                          validator: optNum,
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Gaz do środka (purge) [L/min]', 'Internal gas (purge) [L/min]'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: purgeCtrl,
                          validator: optNum,
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(labelText: fieldLabel),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Model spawarki (opcjonalnie)', 'Welder model (optional)'),
                      builder: (fieldLabel, _) => TextFormField(
                        controller: welderModelCtrl,
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldPair(
                      left: FieldCaption(
                        label: _tr('Rodzaj dyszy', 'Nozzle type'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: nozzleTypeCtrl,
                          decoration: InputDecoration(
                            labelText: fieldLabel,
                            hintText: _tr(
                              'Np. gas lens',
                              'E.g. gas lens',
                            ),
                          ),
                        ),
                      ),
                      right: FieldCaption(
                        label: _tr('Rozmiar dyszy', 'Nozzle size'),
                        builder: (fieldLabel, _) => TextFormField(
                          controller: nozzleSizeCtrl,
                          decoration: InputDecoration(
                            labelText: fieldLabel,
                            hintText: _tr('Np. #8', 'E.g. #8'),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Ilość otworów wylotowych', 'Number of outlet holes'),
                      helper: _tr(
                        'Opcjonalnie (np. dla purge)',
                        'Optional (for example for purge)',
                      ),
                      builder: (fieldLabel, fieldHelper) => TextFormField(
                        controller: outletHolesCtrl,
                        validator: reqInt0,
                        keyboardType: numberKeyboard(decimal: false),
                        inputFormatters: numberInputFormatters(decimal: false),
                        decoration: InputDecoration(
                          labelText: fieldLabel,
                          helperText: fieldHelper,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Tempo spawania', 'Welding pace'),
                      builder: (fieldLabel, _) => DropdownButtonFormField<String>(
                        isDense: !FieldCaption.expandedFor(context),
                        itemHeight: FieldCaption.expandedFor(context)
                            ? null
                            : kMinInteractiveDimension,
                        isExpanded: true,
                        initialValue: tempo,
                        items: [
                          DropdownMenuItem(
                            value: 'SLOW',
                            child: Text(_tr('Tempo: wolne', 'Pace: slow')),
                          ),
                          DropdownMenuItem(
                            value: 'NORMAL',
                            child: Text(_tr('Tempo: normalne', 'Pace: normal')),
                          ),
                          DropdownMenuItem(
                            value: 'FAST',
                            child: Text(_tr('Tempo: szybkie', 'Pace: fast')),
                          ),
                        ],
                        onChanged: (v) => tempo = v ?? 'NORMAL',
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FieldCaption(
                      label: _tr('Notatka (opcjonalnie)', 'Note (optional)'),
                      builder: (fieldLabel, _) => TextFormField(
                        controller: noteCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(labelText: fieldLabel),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          save: () async {
            final now = DateTime.now().millisecondsSinceEpoch;
            final updated = WeldParam(
              id: existing.id,
              method: methodDb,
              baseMaterial: baseMaterial,
              welderModel: welderModelCtrl.text.trim().isEmpty ? null : welderModelCtrl.text.trim(),
              diameterMm: parseDecimal(diameterCtrl.text)!,
              wallThicknessMm: parseDecimal(wallCtrl.text)!,
              electrodeMm: electrode,
              torchGasLpm: optValue(torchGasCtrl.text),
              nozzleType: nozzleTypeCtrl.text.trim().isEmpty ? null : nozzleTypeCtrl.text.trim(),
              nozzleSize: nozzleSizeCtrl.text.trim().isEmpty ? null : nozzleSizeCtrl.text.trim(),
              purgeLpm: optValue(purgeCtrl.text),
              amps: parseDecimal(ampsCtrl.text)!,
              outletHoles: int.tryParse(outletHolesCtrl.text.trim()) ?? 0,
              tempo: tempo,
              note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
              createdAt: existing.createdAt,
              updatedAt: now,
            );

            return _tryWrite(ctx, () => _dao.update(updated), showError: false);
          },
        );
      },
    );
  }
}

class _AmpTab extends StatefulWidget {
  final WeldingMethod Function() methodGetter;
  final _PipeDraft pipe;
  const _AmpTab({required this.methodGetter, required this.pipe});

  @override
  State<_AmpTab> createState() => _AmpTabState();
}

class _AmpTabState extends State<_AmpTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;


  TextEditingController get _diamCtrl => widget.pipe.diameter;
  TextEditingController get _tCtrl => widget.pipe.wall;
  String get _material => widget.pipe.material;

  /// Punkty startowe (lista „Startowe”) — jedyne źródło prądu kalkulatora.
  List<PipeStartPoint>? _points;
  bool _pointsFailed = false;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _loadPoints();
  }

  Future<void> _loadPoints() async {
    try {
      final points = await loadPipeStartPoints();
      if (mounted) setState(() => _points = points);
    } catch (error) {
      debugPrint('[welder_pipes] start points load failed: $error');
      if (mounted) setState(() => _pointsFailed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final d = parseDecimal(_diamCtrl.text) ?? 0;
    final t = parseDecimal(_tCtrl.text) ?? 0;
    final method = widget.methodGetter();

    // The calculator is for single-pass manual TIG. Above t = 3 mm the joint
    // needs a bevel and multi-pass technique, which lives in its own tools.
    final overThick = t > 3.0;
    final current = _points == null
        ? null
        : pipeStartCurrent(
            points: _points!,
            material: _material,
            method: _methodToDb(method),
            odMm: d,
            wallMm: t,
          );
    final calc = current == null || !current.hasResult
        ? null
        : _AmpCalcResult.from(method: method, startA: current.amps!, t: t);

    return ListView(
      padding: EdgeInsets.fromLTRB(
          12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        Text(_tr('Kalkulator AMP — TIG ręczny, jednoprzejściowy',
            'AMP calculator — manual TIG, single-pass')),
        const SizedBox(height: 8),
        FieldCaption(
          label: _tr('Materiał spawany', 'Welded material'),
          builder: (fieldLabel, _) => DropdownButtonFormField<String>(
            isDense: !FieldCaption.expandedFor(context),
            itemHeight: FieldCaption.expandedFor(context)
                ? null
                : kMinInteractiveDimension,
            isExpanded: true,
            key: ValueKey(_material),
            initialValue: _material,
            decoration: InputDecoration(labelText: fieldLabel),
            items: [
              DropdownMenuItem(
                value: 'SS',
                child: Text(_tr('SS (nierdzewna)', 'SS (stainless)')),
              ),
              DropdownMenuItem(
                value: 'CS',
                child: Text(_tr('CS (czarna)', 'CS (carbon steel)')),
              ),
              const DropdownMenuItem(value: 'DUPLEX', child: Text('Duplex')),
              DropdownMenuItem(
                value: 'AL',
                child: Text(_tr('Aluminium', 'Aluminum')),
              ),
            ],
            onChanged: (v) => setState(() => widget.pipe.material = v ?? 'SS'),
          ),
        ),
        const SizedBox(height: 10),
        FieldCaption(
          label: _tr('Średnica zewnętrzna rury OD [mm]', 'Pipe OD [mm]'),
          builder: (fieldLabel, _) => TextField(
            controller: _diamCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: InputDecoration(labelText: fieldLabel),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 10),
        FieldCaption(
          label: _tr('Grubość ścianki t [mm]', 'Wall thickness t [mm]'),
          helper: _tr(
            'Maks. 3 mm — powyżej fazowanie + multi-pass',
            'Max. 3 mm — beyond that, bevel + multi-pass',
          ),
          builder: (fieldLabel, fieldHelper) => TextField(
            controller: _tCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: InputDecoration(
              labelText: fieldLabel,
              helperText: fieldHelper,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 14),

        if (d > 0 && t > 0 && 2 * t >= d)
          Text(_tr('Średnica zewnętrzna musi być większa niż dwie grubości ścianki.',
              'The outside diameter must exceed twice the wall thickness.'),
              style: TextStyle(color: Theme.of(context).colorScheme.error))
        else if (overThick)
          Card(
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_rounded,
                      color: Theme.of(context).colorScheme.onErrorContainer),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _tr(
                          'Ścianka > 3 mm: ten kalkulator jest dla pojedynczego '
                          'przejścia. Dla grubszej ścianki sfazuj rurę i spawaj '
                          'wielowarstwowo (root + fill + cap). Zobacz: Fitter → Fazowanie.',
                          'Wall > 3 mm: this calculator is for a single pass. '
                          'For thicker walls bevel the pipe and weld multi-pass '
                          '(root + fill + cap). See: Fitter → Bevel.'),
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.onErrorContainer,
                          fontSize: 13,
                          height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (t <= 0 || d <= 0)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                _tr('Wpisz OD rury i grubość ścianki, żeby zobaczyć parametry.',
                    'Enter pipe OD and wall thickness to see the parameters.'),
                style: const TextStyle(fontSize: 13),
              ),
            ),
          )
        else if (_pointsFailed)
          EmptyState(
            icon: Icons.sync_problem,
            title: _tr('Nie udało się odczytać punktów startowych.', 'Could not load the starting points.'),
            actionLabel: _tr('Spróbuj ponownie', 'Retry'),
            actionIcon: Icons.refresh,
            onAction: () {
              setState(() => _pointsFailed = false);
              _loadPoints();
            },
          )
        else if (_points == null)
          const Center(
              child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator()))
        else if (calc == null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                _tr(
                    'Brak danych startowych dla $_material, ${_methodLabel(method)}, '
                        'Ø${d.toStringAsFixed(1)} × ${t.toStringAsFixed(2)} mm. Aplikacja '
                        'nie zgaduje prądu poza danymi — ustal go na próbce; wiąże WPS.',
                    'No starting data for $_material, ${_methodLabel(method)}, '
                        'Ø${d.toStringAsFixed(1)} × ${t.toStringAsFixed(2)} mm. The app '
                        'does not guess the current outside the data — set it on a test '
                        'piece; the WPS is binding.'),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${_tr('Metoda', 'Method')}: ${_methodLabel(method)}',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('OD: ${_editText(d, 1)} mm · '
                      't: ${_editText(t, 2)} mm · '
                      '$_material'),
                  const Divider(height: 22),

                  _ParamLine(
                    label: _tr('Zakres prądu', 'Current range'),
                    value: '${calc.minA.toStringAsFixed(0)}–'
                        '${calc.maxA.toStringAsFixed(0)} A',
                    primary: true,
                  ),
                  _ParamLine(
                    label: _tr('Punkt startowy', 'Starting point'),
                    value: '${calc.centerA.toStringAsFixed(0)} A',
                  ),
                  Text(_currentSourceNote(current!),
                      style: const TextStyle(fontFamilyFallback: _pipeFallback, fontSize: 11)),
                  _ParamLine(
                    label: _tr('Elektroda wolframowa', 'Tungsten electrode'),
                    value: 'Ø ${calc.electrodeMm.toStringAsFixed(1)} mm  '
                        '(WL20 / WC20)',
                  ),
                  if (method == WeldingMethod.tigWire)
                    _ParamLine(
                      label: _tr('Drut wypełniający', 'Filler wire'),
                      value: 'Ø ${calc.fillerMm.toStringAsFixed(1)} mm  '
                          '(${_material == "SS" ? "ER316L / ER308L" : _material == "CS" ? "ER70S-2" : _material == "DUPLEX" ? "ER2209" : "ER4043"})',
                    ),
                  _ParamLine(
                    label: _tr('Gaz osłonowy (palnik)', 'Shielding gas (torch)'),
                    value: '${calc.torchGas.min}–${calc.torchGas.max} L/min  (Ar)',
                  ),
                  _ParamLine(
                    label: _tr('Gaz formujący — przedmuch',
                        'Backing gas — pre-purge'),
                    value: '${_fmtLpm(kPrePurgeFlowLpmMin)}–'
                        '${_fmtLpm(kPrePurgeFlowLpmMax)} L/min',
                  ),
                  _ParamLine(
                    label: _tr('Gaz formujący — podczas spawania',
                        'Backing gas — while welding'),
                    value: '≤ ${_fmtLpm(kWeldingPurgeFlowLpmMax)} L/min',
                  ),
                  const SizedBox(height: 8),
                  Text(_ampNote(method), style: const TextStyle(fontSize: 12)),
                  const SizedBox(height: 8),
                  Text(_purgeFlowAdvice(context),
                      style: const TextStyle(fontFamilyFallback: _pipeFallback, fontSize: 12)),
                  if (_material == 'AL') ...[
                    const SizedBox(height: 8),
                    Text(
                      _aluminiumNote(),
                      style: const TextStyle(
                          fontSize: 12, fontStyle: FontStyle.italic),
                    ),
                  ],
                ],
              ),
            ),
          ),
        const SizedBox(height: 10),
        Text(
          _tr('Wynik pomocniczy — wiąże WPS / specyfikacja projektu.',
              'Guidance only — the WPS / project specification is binding.'),
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  /// Aluminium (AC) electrode note. Codes and tip colours come from
  /// kTungstenTypes (ISO 6848: WP green, WZ8 white), so this text cannot
  /// drift from the Tungsten screen.
  String _aluminiumNote() {
    final english = context.language == AppLanguage.en;
    String colour(String code) {
      final t = tungstenTypeByCode(code);
      return t == null ? '' : tungstenTipColor(t, english: english);
    }

    return _tr(
        '⚠ Aluminium: TIG na prądzie zmiennym (AC), elektroda WP — czysty '
            'wolfram (kolor: ${colour('WP')}) lub WZ8 — cyrkonowa (kolor: '
            '${colour('WZ8')}). Średnica elektrody powyżej pochodzi z tabeli '
            'DC− — dla AC sprawdź tabelę producenta elektrod. Wartości to punkt '
            'wyjścia — kalkulator zoptymalizowany pod stal.',
        '⚠ Aluminium: TIG on AC, WP pure tungsten (${colour('WP')}) or WZ8 '
            'zirconiated (${colour('WZ8')}) electrode. The electrode size above '
            'comes from the DC− table — for AC check the electrode maker\'s '
            'table. The numbers are a starting point — the calculator is tuned '
            'for steel.');
  }

  String _methodLabel(WeldingMethod m) {
    switch (m) {
      case WeldingMethod.tigWire:
        return AppLanguageController.isEnglish ? 'TIG with filler' : 'TIG z drutem';
      case WeldingMethod.tigNoWire:
        return AppLanguageController.isEnglish ? 'TIG without filler' : 'TIG bez drutu';
    }
  }

  String _methodToDb(WeldingMethod m) => pipeMethodDb(m);

  /// Skąd prąd — ta sama liczba co na liście „Startowe” dla tej rury.
  String _currentSourceNote(PipeCurrent c) {
    switch (c.source) {
      case PipeCurrentSource.exact:
        final p = c.point!;
        return _tr(
            'Z listy „Startowe”: Ø${p.odMm.toStringAsFixed(1)} × ${p.wallMm.toStringAsFixed(2)} mm → ${p.amps.toStringAsFixed(0)} A.',
            'From “Starter”: Ø${p.odMm.toStringAsFixed(1)} × ${p.wallMm.toStringAsFixed(2)} mm → ${p.amps.toStringAsFixed(0)} A.');
      case PipeCurrentSource.interpolated:
        return _tr('Interpolacja między punktami z listy „Startowe”.',
            'Interpolated between points of the “Starter” list.');
      case PipeCurrentSource.scaledByWall:
        return _tr(
            'Z najbliższej ścianki na liście „Startowe”, proporcjonalnie do grubości — sprawdź na próbce.',
            'From the nearest wall on the “Starter” list, scaled by thickness — check on a test piece.');
      case PipeCurrentSource.fromStainless:
        return _tr(
            'Brak punktów dla stali węglowej — prąd nierdzewnej tej rury / 0,9 (nierdzewna ≈ 10 % mniej prądu).',
            'No carbon-steel points — the stainless current of this pipe / 0.9 (stainless ≈ 10 % less current).');
      case PipeCurrentSource.none:
        return '';
    }
  }

  String _ampNote(WeldingMethod method) => method == WeldingMethod.tigNoWire
      ? _tr(
          'TIG bez drutu: pilnuj prędkości i dopasowania (fit-up). Jeśli robi „zapadniętą” grań – sprawdź purge i ujście (went). Niższa wartość zakresu = grań, wyższa = lico.',
          'TIG without filler: watch travel speed and fit-up. If the root sinks, check purge and venting. Lower end of the range = root, upper = cap.')
      : _tr(
          'TIG z drutem: niższa wartość zakresu = grań, wyższa = wypełnienie / lico. Jeśli „zimno” – podnieś A lub zwolnij; jeśli przegrzewasz – zmniejsz A lub przyspiesz.',
          'TIG with filler: lower end of the range = root pass, upper end = fill / cap. If it feels cold raise A or slow down; if you overheat reduce A or speed up.');
}

/// `weld_params` / `approved_weld_params` method code.
String pipeMethodDb(WeldingMethod m) =>
    m == WeldingMethod.tigWire ? 'TIG_WIRE' : 'TIG_AUTOGEN';

/// Punkty startowe z bazy (lista „Startowe”) jako dane domeny.
Future<List<PipeStartPoint>> loadPipeStartPoints() async => [
      for (final p in await ApprovedWeldParamDao().listAll())
        PipeStartPoint(
          material: p.baseMaterial,
          method: p.method,
          odMm: p.diameterMm,
          wallMm: p.wallThicknessMm,
          amps: p.amps,
        ),
    ];

/// Single-row "calculator output". The start current comes from the
/// starting points (lib/domain/welder_pipes/tig_start_params.dart); the
/// electrode and torch gas come from the same tables as the Tungsten screen.
class _AmpCalcResult {
  final double centerA, minA, maxA;
  final double electrodeMm;
  final double fillerMm; // 0 when no filler is used
  final ({int min, int max}) torchGas;
  const _AmpCalcResult({
    required this.centerA,
    required this.minA,
    required this.maxA,
    required this.electrodeMm,
    required this.fillerMm,
    required this.torchGas,
  });

  factory _AmpCalcResult.from({
    required WeldingMethod method,
    required double startA,
    required double t,
  }) {
    // Range a welder slides between for root vs cap.
    final spread = (method == WeldingMethod.tigNoWire) ? 0.18 : 0.15;
    final electrode = pipeElectrodeMm(startA);

    // Filler rod sized to wall thickness; only meaningful for TIG-with-wire.
    final filler = (method == WeldingMethod.tigWire)
        ? (t <= 2.0 ? 1.6 : t <= 3.0 ? 2.0 : 2.4)
        : 0.0;

    return _AmpCalcResult(
      centerA: startA,
      minA: startA * (1 - spread),
      maxA: startA * (1 + spread),
      electrodeMm: electrode,
      fillerMm: filler,
      torchGas: pipeTorchGasLpm(electrode),
    );
  }
}

class _ParamLine extends StatelessWidget {
  final String label;
  final String value;
  final bool primary;
  const _ParamLine({
    required this.label,
    required this.value,
    this.primary = false,
  });
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: LayoutBuilder(builder: (context, box) {
        final stacked = box.maxWidth < 300 * MediaQuery.textScalerOf(context).scale(14) / 14;
        final name = Text(label, style: TextStyle(
            fontSize: 13, color: cs.onSurfaceVariant));
        final reading = Text(value,
          textAlign: stacked ? TextAlign.start : TextAlign.end,
          style: TextStyle(
            fontSize: primary ? 18 : 14,
            fontWeight: primary ? FontWeight.w800 : FontWeight.w700,
            color: primary ? cs.primary : cs.onSurface,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [name, reading],
          );
        }
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(flex: 2, child: name),
            const SizedBox(width: 10),
            Flexible(flex: 3, child: reading),
          ],
        );
      }),
    );
  }
}

String _fmtLpm(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

/// ppm for display: one decimal below 100 ppm, whole numbers above.
String _fmtPpm(double v) =>
    v < 0.05 ? '<0.05' : v < 100 ? v.toStringAsFixed(1) : v.toStringAsFixed(0);

/// 210000 → "210 000".
String _groupThousands(double v) => v
    .toStringAsFixed(0)
    .replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ' ');

/// Backing-gas flow advice — one text for both the AMP and the Gases tab so
/// they can never disagree. Figures: HFT WP-269 (see purge_estimate.dart).
String _purgeFlowAdvice(BuildContext context) {
  final pre = '${_fmtLpm(kPrePurgeFlowLpmMin)}–'
      '${_fmtLpm(kPrePurgeFlowLpmMax)} L/min';
  final weld = '${_fmtLpm(kWeldingPurgeFlowLpmMax)} L/min';
  return context.tr(
    pl: 'Gaz formujący (purge): przedmuch przed spawaniem większym przepływem '
        '(typowo $pre, ok. 5 wymian objętości), aż analizator O₂ pokaże '
        'wymagany poziom. Na czas spawania zmniejsz do ok. $weld lub mniej — '
        'gaz ma być ledwo wyczuwalny na wylocie (lekkie nadciśnienie). Za duży '
        'przepływ → wklęsła grań; za mały → utlenienie.',
    en: 'Backing gas (purge): pre-purge with the higher flow (typically $pre, '
        'about 5 volume changes) until the O₂ analyser shows the required '
        'level. For welding reduce to about $weld or less — the gas should be '
        'barely perceptible at the outlet (slight positive pressure). Too much '
        'flow → concave root; too little → oxidation.',
  );
}

class _GasTab extends StatefulWidget {
  final _PipeDraft pipe;
  const _GasTab({required this.pipe});

  @override
  State<_GasTab> createState() => _GasTabState();
}

class _GasTabState extends State<_GasTab> with AutomaticKeepAliveClientMixin {
  String _duration(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds ~/ 60) % 60;
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return '${hours == 0 ? '' : '$hours h '}$minutes min $rest s';
  }

  @override
  bool get wantKeepAlive => true;

  TextEditingController get _odCtrl => widget.pipe.diameter;
  TextEditingController get _tCtrl => widget.pipe.wall;
  final _lenCtrl = TextEditingController(text: '300'); // mm
  final _flowInCtrl = TextEditingController(text: '2'); // L/min
  final _ventsCtrl = TextEditingController(text: '2'); // holes count
  final _ventDiaCtrl = TextEditingController(text: '2.4'); // mm (domyślnie: elektroda 2.4)

  // How many "volume changes" during pre-purge
  final _nChangesCtrl = TextEditingController(text: '6');
  bool _pharmaMode = false;
  String _beforePharma = '6';

  /// Odliczanie purge żyje w WeldTimerService (alarm: wibracja, dźwięk,
  /// pełny ekran, powiadomienie w tle) — nie ginie przy zmianie zakładki
  /// ani wyjściu z ekranu (dawniej lokalny Timer + SnackBar).
  final WeldTimerService _weldTimer = WeldTimerService.instance;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void dispose() {
    _lenCtrl.dispose();
    _flowInCtrl.dispose();
    _ventsCtrl.dispose();
    _ventDiaCtrl.dispose();
    _nChangesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final od = parseDecimal(_odCtrl.text) ?? 0;
    final t = parseDecimal(_tCtrl.text) ?? 0;
    final len = parseDecimal(_lenCtrl.text) ?? 0;
    final qIn = parseDecimal(_flowInCtrl.text) ?? 0; // L/min
    final nVents = int.tryParse(_ventsCtrl.text) ?? 0;
    final ventDiaMm = parseDecimal(_ventDiaCtrl.text) ?? 0;
    final nChanges = int.tryParse(_nChangesCtrl.text) ?? 0;

    final id = od - 2 * t;
    final validGeometry = od > 0 && t > 0 && id > 0 && len > 0;
    // Vent hole model (indicator): user drills vent holes (default: Ø2.4 mm).
    final area = ventAreaMm2(holes: nVents, holeDiaMm: ventDiaMm);
    final validVents = area.isFinite && area > 0;
    final ventVelocity =
        ventVelocityMs(flowLpm: qIn, holes: nVents, holeDiaMm: ventDiaMm);

    final purge = !validVents || !ventVelocity.isFinite ? null : estimatePipePurge(
      odMm: od, wallMm: t, lengthMm: len, changes: nChanges, flowLpm: qIn,
    );
    final seconds = purge == null ? null : purge.minutes * 60;
    final timerSeconds = seconds != null && seconds <= WeldTimerService.maxPurgeSeconds
        ? seconds.ceil() : null;
    final colors = Theme.of(context).colorScheme;

    // O₂ left after N volume changes — same exponential model as the O₂ tab
    // in Welder tools (C = C₀·e^(−N)), compared with the AWS D18.2 samples.
    final estPpm = purge != null
        ? residualO2PpmAfterVolumeChanges(nChanges.toDouble())
        : null;
    final estLevel = estPpm == null ? null : heatTintLevelForO2Ppm(estPpm);

    // Złoty środek: Q dające docelową prędkość na wylotach w środku pasma
    // „rozsądnego” — te same progi co ostrzeżenie niżej, więc przycisk nigdy
    // nie ustawia Q, przed którym ten sam ekran ostrzega.
    final qRec = flowForVentVelocityLpm(
        velocityMs: kVentVelocityTargetMs, holes: nVents, holeDiaMm: ventDiaMm);
    final qRecMin = flowForVentVelocityLpm(
        velocityMs: 1.0, holes: nVents, holeDiaMm: ventDiaMm);
    final qRecMax = flowForVentVelocityLpm(
        velocityMs: kVentVelocityComfortMs, holes: nVents, holeDiaMm: ventDiaMm);

    final canSetFlow = validVents && qRecMax.isFinite && qRec > 0;
    String flowText(double flow) => flow >= .1
        ? flow.toStringAsFixed(1)
        : flow.toStringAsPrecision(2);
    final ventHint = _ventHint(qIn: qIn, nVents: nVents, vMs: ventVelocity);
    final pharmaHint = _pharmaMode
      ? _tr('10 wymian to założenie do obliczeń. Kryterium odbioru odczytaj z WPS lub specyfikacji.', '10 changes is a calculation preset. Check the WPS or specification for acceptance criteria.')
        : null;

    return ListView(
      padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        Text(_tr('Przedmuch wnętrza rury', 'Pipe purge (removing air from inside)')),
        const SizedBox(height: 8),
        FieldCaption(
          label: _tr('Średnica zewnętrzna rury OD [mm]', 'Pipe OD [mm]'),
          builder: (fieldLabel, _) => TextField(
            controller: _odCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: InputDecoration(labelText: fieldLabel),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 10),
        FieldCaption(
          label: _tr('Grubość ścianki t [mm]', 'Wall thickness t [mm]'),
          builder: (fieldLabel, _) => TextField(
            controller: _tCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: InputDecoration(labelText: fieldLabel),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 10),
        FieldCaption(
          label: _tr(
            'Długość przedmuchiwanego odcinka L [mm]',
            'Section length to purge L [mm]',
          ),
          builder: (fieldLabel, _) => TextField(
            controller: _lenCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: InputDecoration(labelText: fieldLabel),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 10),
        FieldCaption(
          label: _tr(
            'Przepływ gazu formującego Q [L/min]',
            'Internal gas flow Q [L/min]',
          ),
          helper: _tr(
            'Czas przedmuchu liczony dla tego Q',
            'Pre-purge time is calculated for this Q',
          ),
          builder: (fieldLabel, fieldHelper) => TextField(
            controller: _flowInCtrl,
            keyboardType: numberKeyboard(),
            inputFormatters: numberInputFormatters(),
            decoration: InputDecoration(
              labelText: fieldLabel,
              helperText: fieldHelper,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 10),
        FieldPair(
          minColumnWidth: 225,
          left: FieldCaption(
            label: _tr('Średnica otworu wylotowego [mm]', 'Outlet hole diameter [mm]'),
            builder: (fieldLabel, _) => TextField(
              controller: _ventDiaCtrl,
              keyboardType: numberKeyboard(),
              inputFormatters: numberInputFormatters(),
              decoration: InputDecoration(labelText: fieldLabel),
              onChanged: (_) => setState(() {}),
            ),
          ),
          right: FieldCaption(
            label: _tr('Liczba otworów (szt.)', 'Number of holes (pcs)'),
            builder: (fieldLabel, _) => TextField(
              controller: _ventsCtrl,
              keyboardType: numberKeyboard(decimal: false),
              inputFormatters: numberInputFormatters(decimal: false),
              decoration: InputDecoration(labelText: fieldLabel),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: canSetFlow
                    ? () {
                        _flowInCtrl.text = flowText(qRec);
                        setState(() {});
                      }
                    : null,
                icon: const Icon(Icons.auto_fix_high),
                label: Text(_tr('Ustaw obliczony przepływ', 'Use calculated flow')),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          canSetFlow
              ? _tr('Dla prędkości wylotowej ~${kVentVelocityTargetMs.toStringAsFixed(0)} m/s na $nVents×Ø${_editText(ventDiaMm, 1)} → Q ≈ ${flowText(qRec)} L/min (1–${kVentVelocityComfortMs.toStringAsFixed(0)} m/s: ${flowText(qRecMin)}–${flowText(qRecMax)} L/min). Heurystyka, nie norma. Większy przepływ przedmuchu wymaga więcej lub większych otworów.',
                  'At an outlet velocity of ~${kVentVelocityTargetMs.toStringAsFixed(0)} m/s through $nVents×Ø${_editText(ventDiaMm, 1)} → Q ≈ ${flowText(qRec)} L/min (1–${kVentVelocityComfortMs.toStringAsFixed(0)} m/s: ${flowText(qRecMin)}–${flowText(qRecMax)} L/min). A heuristic, not a code. A higher pre-purge flow needs more or larger holes.')
              : _tr('Podaj średnicę i liczbę otworów wylotowych, aby obliczyć przepływ.', 'Enter the outlet diameter and number of holes to calculate the flow.'),
          style: const TextStyle(fontFamilyFallback: _pipeFallback, fontSize: 12),
        ),
        const SizedBox(height: 10),
        FieldPair(
          minColumnWidth: 225,
          left: FieldCaption(
            label: _tr('Wymiany objętości N', 'Volume changes N'),
            builder: (fieldLabel, _) => TextField(
              controller: _nChangesCtrl,
              keyboardType: numberKeyboard(decimal: false),
              inputFormatters: numberInputFormatters(decimal: false),
              decoration: InputDecoration(labelText: fieldLabel),
              onChanged: (_) => setState(() => _pharmaMode = false),
            ),
          ),
          right: SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(_tr('Pharma · 10 wymian', 'Pharma · 10 changes')),
            value: _pharmaMode,
            onChanged: (v) {
              setState(() {
                if (v) _beforePharma = _nChangesCtrl.text;
                _pharmaMode = v;
                _nChangesCtrl.text = v ? '10' : _beforePharma;
              });
            },
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!validGeometry)
                  Text(_tr('Sprawdź OD, ściankę i długość. Średnica wewnętrzna musi być większa od zera.',
                      'Check OD, wall and length. The inside diameter must be positive.'),
                      style: TextStyle(color: colors.error))
                else if (!validVents || !ventVelocity.isFinite)
                  Text(_tr('Sprawdź wyloty. Podaj dodatnią średnicę i liczbę otworów.',
                      'Check the outlets. Enter a positive diameter and hole count.'),
                      style: TextStyle(color: colors.error, fontWeight: FontWeight.w600))
                else if (purge == null)
                  Text(_tr('Sprawdź wymiary, przepływ i liczbę wymian. Użyj dodatnich wartości.',
                      'Check dimensions, flow and volume changes. Use positive values.'),
                      style: TextStyle(color: colors.error))
                else ...[
                  Text(_tr('Przedmuch · N = $nChanges', 'Pre-purge · N = $nChanges'),
                    style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(timerSeconds == null
                      ? '${purge.minutes.toStringAsFixed(2)} min'
                      : _duration(timerSeconds),
                    style: TextStyle(fontWeight: FontWeight.w700,
                        fontSize: 24, color: colors.primary)),
                  Text(_tr('Gaz przed spawaniem ≈ ${_liters(purge.demandL)}',
                      'Gas before welding ≈ ${_liters(purge.demandL)}'),
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const Divider(height: 20),
                  Wrap(spacing: 16, runSpacing: 4, children: [
                    Text('ID ${_editText(double.parse(id.toStringAsPrecision(12)), 1)} mm'),
                    Text('${_tr('Długość', 'Length')} ${_editText(len, 0)} mm'),
                    Text('${_tr('Objętość', 'Volume')} ${_liters(purge.volumeL)}'),
                    Text('Q ${_editText(qIn, 0)} L/min'),
                  ]),
                  const SizedBox(height: 6),
                ],
                if (estPpm != null && estLevel != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _tr(
                        'Szac. O₂ po N = $nChanges wymianach: ≈ ${_fmtPpm(estPpm)} ppm '
                            '(model pełnego wymieszania, C₀·e^(−N), C₀ = ${_groupThousands(kPurgeAirO2Ppm)} ppm) — '
                            'najbliższy wzorzec AWS D18.2: poziom ${estLevel.level} '
                            '(${estLevel.o2Ppm.toStringAsFixed(0)} ppm).',
                        'Est. O₂ after N = $nChanges volume changes: ≈ ${_fmtPpm(estPpm)} ppm '
                            '(perfect-mixing model, C₀·e^(−N), C₀ = ${_groupThousands(kPurgeAirO2Ppm)} ppm) — '
                            'nearest AWS D18.2 sample: level ${estLevel.level} '
                            '(${estLevel.o2Ppm.toStringAsFixed(0)} ppm).'),
                    style: const TextStyle(fontFamilyFallback: _pipeFallback, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  _tr('Czas orientacyjny — zweryfikuj analizatorem O₂.',
                      'Time is indicative — verify with an O₂ analyser.'),
                  style: const TextStyle(fontFamilyFallback: _pipeFallback,
                      fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                if (validVents && ventVelocity.isFinite) Text('${_tr('Wyloty', 'Outlets')}: $nVents×Ø${_editText(ventDiaMm, 1)} mm | ${_tr('prędkość na wylotach (wskaźnik)', 'outlet velocity (indicator)')}: ${ventVelocity.isFinite ? ventVelocity.toStringAsFixed(2) : '-'} m/s'),
                const SizedBox(height: 8),
                if (validVents && ventVelocity.isFinite)
                  Text(ventHint, style: const TextStyle(fontSize: 12)),
                if (pharmaHint != null) ...[
                  const SizedBox(height: 8),
                  Text(pharmaHint, style: const TextStyle(fontSize: 12)),
                ],
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(minimumSize: const Size(0, 56)),
                    onPressed: timerSeconds != null
                        ? () => startPurgeCountdown(
                              context,
                              Duration(seconds: timerSeconds),
                              service: _weldTimer,
                            )
                        : null,
                    icon: const Icon(Icons.timer),
                    label: Text(_tr('Start minutnika (pre-purge)', 'Start timer (pre-purge)')),
                  ),
                ),
                if (seconds != null && timerSeconds == null)
                  Text(_tr('Minutnik obsługuje czas do 24 h.', 'The timer supports durations up to 24 h.')),
                const SizedBox(height: 8),
                ListenableBuilder(
                  listenable: _weldTimer,
                  builder: (context, _) {
                    if (_weldTimer.mode != WeldTimerMode.purge ||
                        !(_weldTimer.running || _weldTimer.hasProgress || _weldTimer.finished)) {
                      return const SizedBox.shrink();
                    }
                    final left = _weldTimer.remaining ?? Duration.zero;
                    final mm = left.inMinutes.toString().padLeft(2, '0');
                    final ss = (left.inSeconds % 60).toString().padLeft(2, '0');
                    return Text(
                      _weldTimer.finished
                          ? _tr('Purge: czas minął.', 'Purge: time is up.')
                          : '${_tr('Minutnik purge', 'Purge timer')}: $mm:$ss'
                              '${_weldTimer.running ? '' : _tr(' (pauza — zakładka Timer)', ' (paused — Timer tab)')}',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                    );
                  },
                ),
                const SizedBox(height: 10),
                Text(
                  _purgeFlowAdvice(context),
                  style: const TextStyle(fontFamilyFallback: _pipeFallback, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _tr('Wynik pomocniczy — wiąże WPS / specyfikacja projektu.',
              'Guidance only — the WPS / project specification is binding.'),
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  String _liters(double v) => v < .001
      ? '${(v * 1000).toStringAsPrecision(3)} mL'
      : '${v.toStringAsFixed(3)} L';

  String _ventHint({required double qIn, required int nVents, required double vMs}) {
    if (qIn <= 0) return _tr('Wpisz przepływ Q > 0.', 'Enter flow Q > 0.');
    if (nVents <= 0) return _tr('Brak wylotu -> rośnie ciśnienie. Dodaj otwór(y) wylotowe.', 'No outlet -> pressure rises. Add outlet hole(s).');

    // Heurystyka (nie norma): bardzo duża prędkość na małych otworach zwykle
    // oznacza dławienie wylotu. Progi wspólne ze „złotym środkiem”.
    if (!vMs.isFinite) return _tr('Sprawdź dane (otwory/flow).', 'Check the data (holes/flow).');

    if (vMs > kVentVelocityBackPressureMs) {
      return _tr('Uwaga: duże obciążenie wylotu (wysoka prędkość na otworach). Ryzyko back-pressure -> dodaj więcej otworów lub zmniejsz Q.', 'Warning: high outlet load (high hole velocity). Risk of back-pressure -> add more holes or reduce Q.');
    }
    if (vMs > kVentVelocityComfortMs) {
      return _tr('OK, ale blisko granicy komfortu. Jeśli widzisz zapadniętą grań / "dmuchanie", dodaj otwory albo zmniejsz Q.', 'OK, but close to the comfort limit. If you see a sunken root or blowing, add holes or reduce Q.');
    }
    if (vMs < kVentVelocityLowMs) {
      return _tr('Wylot bardzo "luźny" (dużo otworów lub mały Q). Ciśnienie będzie małe; jeśli pojawiają się "krzaki", zwiększ Q lub liczbę wymian N.', 'The outlet is very open (many holes or low Q). Pressure will be low; if oxidation appears, increase Q or the number of volume changes N.');
    }
    return _tr('Wylot wygląda rozsądnie (lekkie nadciśnienie powinno się dać utrzymać).', 'The outlet looks reasonable (slight positive pressure should be maintainable).');
  }
}

// ------------------------------
// Zatwierdzone AMP (read-only)
// ------------------------------
class _ApprovedAmpTab extends StatefulWidget {
  final WeldingMethod Function() methodGetter;
  final _PipeDraft pipe;
  final ValueChanged<ApprovedWeldParam> onUse;
  const _ApprovedAmpTab({required this.methodGetter, required this.pipe, required this.onUse});

  @override
  State<_ApprovedAmpTab> createState() => _ApprovedAmpTabState();
}

class _ApprovedAmpTabState extends State<_ApprovedAmpTab> {
  final _dao = ApprovedWeldParamDao();
  final _q = TextEditingController();
  String _material = 'SS';
  String? _futureKey;
  Future<List<ApprovedWeldParam>>? _future;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  String _methodToDb(WeldingMethod m) => pipeMethodDb(m);

  String _methodLabelDb(String method) =>
      weldParamMethodLabel(method, en: AppLanguageController.isEnglish);

  /// Elektroda i gaz palnika z prądu wpisu — te same funkcje co kalkulator
  /// AMP i ekran Wolfram (kolumny elektrody/gazu z seedu bywały sprzeczne
  /// z tabelą wolframu, np. Ø2,4 przy 55 A). Formowanie — ta sama porada
  /// dwufazowa co w AMP i Gazach (HFT WP-269), nie 10–18 L/min z seedu.
  String _rowDetails(ApprovedWeldParam p) {
    final e = pipeElectrodeMm(p.amps);
    final g = pipeTorchGasLpm(e);
    final pre = '${_fmtLpm(kPrePurgeFlowLpmMin)}–${_fmtLpm(kPrePurgeFlowLpmMax)}';
    final weld = _fmtLpm(kWeldingPurgeFlowLpmMax);
    return '${_tr('Ampery', 'Amps')}: ${p.amps.toStringAsFixed(0)} A\n'
        '${_tr('Elektroda', 'Electrode')}: Ø${e.toStringAsFixed(1)} | '
        '${_tr('Palnik', 'Torch')}: ${g.min}–${g.max} L/min\n'
        '${_tr('Formowanie: przedmuch $pre, w trakcie ≤ $weld L/min', 'Backing gas: pre-purge $pre, while welding ≤ $weld L/min')}'
        '${p.wallThicknessMm > 3.0 ? '\n${_tr('Ścianka > 3 mm: złącze wieloprzejściowe — prąd ściegu wg WPS.', 'Wall > 3 mm: multi-pass joint — the pass current per WPS.')}' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final dbMethod = _methodToDb(widget.methodGetter());
    // Jedno zapytanie na (metoda, materiał) — nie przy każdym znaku
    // w wyszukiwarce (future tworzony w build kręcił się bez końca).
    final key = '$dbMethod|$_material';
    if (key != _futureKey) {
      _futureKey = key;
      _future = _dao.listAll(method: dbMethod, material: _material);
    }

    return FutureBuilder<List<ApprovedWeldParam>>(
      future: _future,
      builder: (context, snap) {
        final items = snap.connectionState == ConnectionState.done
            ? snap.data ?? const <ApprovedWeldParam>[]
            : const <ApprovedWeldParam>[];
        final query = _q.text.trim().toLowerCase().replaceAll(',', '.');
        final filtered = items.where((p) {
          if (query.isEmpty) return true;
          if (_matchesDimensions(query, p.diameterMm, p.wallThicknessMm) case final match?) {
            return match;
          }
          final hay = '${_methodLabelDb(p.method)} ${p.baseMaterial} ${p.method} ${p.diameterMm} ${p.wallThicknessMm} ${_rowDetails(p)} ${p.note ?? ''}'.toLowerCase();
          return hay.replaceAll(',', '.').contains(query);
        }).toList();

        return ListView(
          padding: EdgeInsets.fromLTRB(12, 12, 12, 12 + MediaQuery.viewPaddingOf(context).bottom),
          children: [
            FieldCaption(
              label: _tr('Materiał', 'Material'),
              builder: (fieldLabel, _) => DropdownButtonFormField<String>(
                isDense: !FieldCaption.expandedFor(context),
                itemHeight: FieldCaption.expandedFor(context)
                    ? null
                    : kMinInteractiveDimension,
                isExpanded: true,
                initialValue: _material,
                decoration: InputDecoration(labelText: fieldLabel),
                items: [
                  DropdownMenuItem(
                    value: 'SS',
                    child: Text(_tr('SS (nierdzewna)', 'SS (stainless)')),
                  ),
                  DropdownMenuItem(
                    value: 'CS',
                    child: Text(_tr('CS (czarna)', 'CS (carbon steel)')),
                  ),
                  const DropdownMenuItem(value: 'DUPLEX', child: Text('Duplex')),
                  DropdownMenuItem(
                    value: 'AL',
                    child: Text(_tr('Aluminium', 'Aluminum')),
                  ),
                ],
                onChanged: (v) => setState(() => _material = v ?? 'SS'),
              ),
            ),
            const SizedBox(height: 12),
            FieldCaption(
              label: _tr('Szukaj w startowych AMP', 'Search starter AMP'),
              builder: (fieldLabel, _) => TextField(
                controller: _q,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: _tr('Np. 60,3 × 2', 'E.g. 60.3 × 2'),
                  suffixIcon: _q.text.isEmpty ? null : IconButton(
                    tooltip: _tr('Wyczyść', 'Clear'),
                    icon: const Icon(Icons.clear), onPressed: () => setState(_q.clear)),
                  labelText: fieldLabel,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _tr('Wartości startowe dostarczone z aplikacją, nie WPS — wiąże WPS / specyfikacja projektu.',
                  'Starting values shipped with the app, not a WPS — the WPS / project specification is binding.'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            if (snap.connectionState != ConnectionState.done)
              const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
            else if (snap.hasError)
              EmptyState(
                icon: Icons.sync_problem,
                title: _tr('Nie udało się odczytać punktów startowych.', 'Could not load the starting points.'),
                actionLabel: _tr('Spróbuj ponownie', 'Retry'),
                actionIcon: Icons.refresh,
                onAction: () => setState(() => _futureKey = null),
              )
            else if (filtered.isEmpty)
              EmptyState(
                icon: query.isEmpty ? Icons.list_alt_outlined : Icons.search_off,
                title: query.isEmpty
                    ? _tr('Brak parametrów startowych dla tej metody.', 'No starter parameters for this method.')
                    : _tr('Brak wyników dla „${_q.text.trim()}”.', 'No results for “${_q.text.trim()}”.'),
                actionLabel: query.isEmpty ? null : _tr('Wyczyść wyszukiwanie', 'Clear search'),
                actionIcon: Icons.clear,
                onAction: query.isEmpty ? null : () => setState(_q.clear),
              ),
            if (filtered.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(_tr('Wybierz rurę do AMP i gazów. Powyżej 3 mm dostępne są tylko gazy.',
                    'Select a pipe for AMP and gases. Above 3 mm only gases are available.')),
              ),
            for (final p in filtered)
              Card(
                child: ListTile(
                  onTap: () => widget.onUse(p),
                  trailing: const Icon(Icons.chevron_right),
                  title: Text('${_methodLabelDb(p.method)} | ${p.baseMaterial} | Ø${p.diameterMm.toStringAsFixed(1)} × t${p.wallThicknessMm.toStringAsFixed(2)}'),
                  subtitle: Text(
                    '${_rowDetails(p)}'
                    '${(p.note ?? '').trim().isNotEmpty ? "\n${_tr('Notatka', 'Note')}: ${p.note}" : ""}',
                  ),
                  isThreeLine: true,
                ),
              ),
          ],
        );
      },
    );
  }
}


/// Reserves one save per draft and checks the current values on every exit.
class _PipeParamDialog extends StatefulWidget {
  final String title;
  final String cancelLabel;
  final String saveLabel;
  final Widget content;
  final GlobalKey<FormState> formKey;
  final List<TextEditingController> controllers;
  final bool Function() isDirty;
  final Future<bool> Function(BuildContext context) confirmDiscard;
  final Future<bool> Function() save;

  const _PipeParamDialog({
    required this.title, required this.cancelLabel, required this.saveLabel,
    required this.content, required this.formKey, required this.controllers,
    required this.isDirty, required this.confirmDiscard,
    required this.save,
  });

  @override
  State<_PipeParamDialog> createState() => _PipeParamDialogState();
}

class _PipeParamDialogState extends State<_PipeParamDialog> {
  bool _saving = false;
  bool _confirming = false;
  bool _saveFailed = false;

  @override
  void dispose() {
    for (final controller in widget.controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _close() async {
    if (_saving || _confirming) return;
    if (widget.isDirty()) {
      _confirming = true;
      final discard = await widget.confirmDiscard(context);
      _confirming = false;
      if (!mounted || !discard) return;
    }
    Navigator.pop(context, false);
  }

  Future<void> _save() async {
    if (_saving || _confirming) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final form = widget.formKey.currentState;
    if (form == null) return;
    final invalid = form.validateGranularly();
    if (invalid.isNotEmpty) {
      final first = invalid.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (first.mounted) {
          Scrollable.ensureVisible(first.context,
              alignment: .15, duration: const Duration(milliseconds: 200));
        }
      });
      if (_saveFailed) setState(() => _saveFailed = false);
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    final saved = await widget.save();
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _saveFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: WorkshopFormDialog(
        key: const ValueKey('pipe-param-dialog'),
        title: widget.title,
        cancelLabel: widget.cancelLabel,
        submitLabel: widget.saveLabel,
        onClose: _close,
        onSubmit: _save,
        saving: _saving,
        error: _saveFailed ? context.tr(
          pl: 'Zapis się nie udał. Spróbuj ponownie.',
          en: 'Could not save. Try again.',
        ) : null,
        child: widget.content,
      ),
    );
  }
}
