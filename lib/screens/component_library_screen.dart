import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/workspace_body.dart';
import 'package:uuid/uuid.dart';

import '../database/component_library_dao.dart';
import '../i18n/app_language.dart';
import '../models/library_component.dart';
import '../services/help_search.dart' show normalizeForSearch;
import '../utils/clipboard_helper.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/empty_state.dart';
import '../widgets/field_caption.dart';
import '../utils/decimal_input_text.dart';
import '../widgets/help_button.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/number_field.dart';
import '../widgets/reducer_spec_dialog.dart' show suggestedReducerLength;

String _reference(LibraryComponent c) => c.isAxial
    ? 'A'
    : c.type == 'REDUCER'
        ? 'H'
        : 'L';

/// Parse once per list. A marked dimension must match its own field,
/// e.g. H=60.3 cannot match a reducer by its smaller OD.
bool Function(LibraryComponent) _libraryFilter(String query) {
  final q = query.trim().toLowerCase().replaceAll(',', '.');
  if (q.isEmpty) return (_) => true;
  final tests = <bool Function(LibraryComponent)>[];
  final words = q
      .replaceAllMapped(RegExp(r'(\d)\s*mm\b'), (m) => m[1]!)
      .replaceAllMapped(
          RegExp(
              r'(?:[ø⌀]|od)?\s*(\d+(?:\.\d+)?)\s*/\s*[ø⌀]?\s*(\d+(?:\.\d+)?)'),
          (m) {
        final first = double.tryParse(m[1]!);
        final second = double.tryParse(m[2]!);
        tests.add((c) =>
            c.type == 'REDUCER' &&
            c.diameterOutMm != null &&
            ((c.diameterMm == first && c.diameterOutMm == second) ||
                (c.diameterMm == second && c.diameterOutMm == first)));
        return ' ';
      })
      .replaceAllMapped(
          RegExp(r'(?:[ø⌀]|od)?\s*(\d+(?:\.\d+)?)\s*[x×*]\s*(?=\d)'),
          (m) => ' od:${m[1]} wall:')
      .replaceAllMapped(RegExp(r'(^|\s)[x×*]\s*(?=\d)'), (_) => ' wall:')
      .replaceAllMapped(
          RegExp(r'(?:\b(wall|ścianka|scianka|od|[ahl])|([ø⌀]))\s*=?\s*(?=\d)'),
          (m) => '${m[1] ?? m[2]}:')
      .trim()
      .split(RegExp(r'\s+'))
      .where((s) => s.isNotEmpty);
  for (final word in words) {
    if (word == 'cs' || word == 'ss') {
      tests.add((c) => c.materialGroup.toLowerCase() == word);
      continue;
    }
    final match = RegExp(r'^(?:([^:]+):)?(\d+(?:\.\d*)?)$').firstMatch(word);
    if (match != null) {
      final number = match[2]!;
      final value = double.tryParse(number);
      bool fits(double? mm) =>
          mm != null &&
          (mm == value ||
              (match[1] == null &&
                  !number.contains('.') &&
                  decimalInputText(mm).startsWith(number)));
      tests.add((c) {
        final od = fits(c.diameterMm) ||
            (c.type == 'REDUCER' && fits(c.diameterOutMm));
        final size = fits(c.isAxial ? c.axisMm : c.lengthMm);
        return switch (match[1]) {
          'ø' || '⌀' || 'od' => od,
          'ścianka' || 'scianka' || 'wall' => fits(c.wallThicknessMm),
          'a' || 'h' || 'l' => _reference(c).toLowerCase() == match[1] && size,
          _ => od ||
              fits(c.wallThicknessMm) ||
              size ||
              (c.type == 'ELB90' && number == '90') ||
              (c.type == 'ELB45' && number == '45'),
        };
      });
      continue;
    }
    final folded = normalizeForSearch(word);
    tests.add((c) {
      final names = libraryComponentNames[c.type];
      final material = switch (c.materialGroup) {
        'SS' => 'stal nierdzewna stainless steel inox',
        'CS' => 'stal węglowa carbon steel',
        _ => '',
      };
      return folded.isNotEmpty &&
          normalizeForSearch(
                  '${c.type} ${names?.$1 ?? ''} ${names?.$2 ?? ''} $material '
                  '${c.measurementMode ?? ''} ${_reference(c)} ścianka wall mm')
              .contains(folded);
    });
  }
  return (c) => tests.every((test) => test(c));
}

bool libraryEntryMatches(LibraryComponent c, String query) =>
    _libraryFilter(query)(c);

(String, String) _libraryLabel(BuildContext context, LibraryComponent c) {
  final names = libraryComponentNames[c.type];
  final name = names == null ? c.type : context.tr(pl: names.$1, en: names.$2);
  String dimension(double? value) {
    if (value == null) return '—';
    final text = decimalInputText(value).replaceFirst(RegExp(r'\.0$'), '');
    return context.language == AppLanguage.pl
        ? text.replaceAll('.', ',')
        : text;
  }

  final ends = c.type == 'REDUCER'
      ? 'Ø${dimension(c.diameterMm)} / Ø${dimension(c.diameterOutMm)}'
      : 'Ø${dimension(c.diameterMm)}';
  final title = '$name $ends\u00a0mm';
  final wall = context.tr(pl: 'ścianka', en: 'wall');
  final reference = _reference(c);
  final detail =
      '${c.materialGroup} · $wall ${dimension(c.wallThicknessMm)} mm · $reference\u00a0${dimension(c.isAxial ? c.axisMm : c.lengthMm)}\u00a0mm';
  return (title, detail);
}

/// "Rack 7 S03, Rack 7 S05, …" — where a library entry is used.
String describeLibraryUsages(List<LibraryUsage> usages, {int max = 6}) {
  final parts = [
    for (final u in usages.take(max))
      '${(u.projectName?.trim().isNotEmpty ?? false) ? u.projectName!.trim() : '—'} '
          'S${u.seqNo.toString().padLeft(2, '0')}',
  ];
  final more = usages.length - parts.length;
  return more > 0 ? '${parts.join(', ')} (+$more)' : parts.join(', ');
}

/// Biblioteka bieżącego konta; po zmianie konta lista startuje od nowa.
class ComponentLibraryScreen extends StatelessWidget {
  const ComponentLibraryScreen({super.key});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
      builder: (_, session) => _ComponentLibrary(
          session: session,
          dao: ComponentLibraryDao(captureOwner: session.captureOwner)));
}

class _ComponentLibrary extends StatefulWidget {
  const _ComponentLibrary({required this.dao, required this.session});
  final LocalRecordSession session;
  final ComponentLibraryDao dao;

  @override
  State<_ComponentLibrary> createState() => _ComponentLibraryScreenState();
}

class _ComponentLibraryScreenState extends State<_ComponentLibrary> {
  ComponentLibraryDao get _dao => widget.dao;
  final _search = TextEditingController();
  List<LibraryComponent> _items = [];
  bool _loading = true;
  bool _loadFailed = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // First load only: a reload after an edit keeps the list (and its scroll
    // position) on screen instead of flashing a spinner.
    if (_items.isEmpty) setState(() => _loading = true);
    try {
      final list = await _dao.listAll();
      if (!mounted) return;
      setState(() {
        _items = list;
        if (list.isEmpty) _search.clear();
        _loadFailed = false;
        _loading = false;
      });
    } catch (e) {
      debugPrint('ComponentLibrary load failed: $e');
      if (!mounted) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _openDialog({LibraryComponent? existing}) async {
    final session = widget.session;
    final dao = widget.dao;
    final result = await showDialog<_SaveResult>(
      context: context,
      builder: (_) => LocalRecordScope(
        originSession: session,
        restartOnAccountChange: false,
        builder: (_, __) => ComponentEditDialog(existing: existing, dao: dao),
      ),
    );
    if (!mounted || !session.isCurrent || result == null) return;
    if (!libraryEntryMatches(result.entry, _search.text)) _search.clear();
    await _load();
    if (!mounted || !session.isCurrent || result.usages.isEmpty) return;
    // A corrected take-off does not rewrite cuts that are already saved: each
    // segment keeps what was cut from it until it is reopened. Say which ones.
    await showOwnerBoundDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title:
            Text(ctx.tr(pl: 'Zapisano w bibliotece', en: 'Saved to library')),
        content: Text(ctx.tr(
          pl: 'Zapisane długości cięcia pozostają bez zmian. Aby je przeliczyć, otwórz i zapisz te segmenty.\n\n${describeLibraryUsages(result.usages, max: result.usages.length)}',
          en: 'Saved cut lengths are unchanged. Open and save these segments to recalculate them.\n\n${describeLibraryUsages(result.usages, max: result.usages.length)}',
        )),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('OK'))
        ],
      ),
    );
  }

  Future<void> _delete(LibraryComponent c) async {
    final session = widget.session;
    if (!session.isCurrent) return;
    final (title, detail) = _libraryLabel(context, c);
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(context.tr(pl: 'Usunąć wpis?', en: 'Delete entry?')),
        content: Text('$title\n$detail'),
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
    );
    if (ok != true || !mounted || !session.isCurrent) return;
    final List<LibraryUsage> blocked;
    try {
      blocked = await _dao.deleteIfUnused(c.id);
    } catch (_) {
      if (!mounted || !session.isCurrent) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
        pl: 'Nie udało się usunąć wpisu. Spróbuj ponownie.',
        en: 'Could not delete the entry. Try again.',
      ))));
      return;
    }
    if (!mounted || !session.isCurrent) return;
    if (blocked.isNotEmpty) {
      await showOwnerBoundDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
              context.tr(pl: 'Wpis jest używany', en: 'The entry is in use')),
          content: Text(context.tr(
            pl: 'Użyty w ${blocked.length} segm.: '
                '${describeLibraryUsages(blocked)}.\n\nZ niego liczono ich CUT, '
                'więc nie można go usunąć. Możesz poprawić jego wymiary.',
            en: 'Used in ${blocked.length} segment(s): '
                '${describeLibraryUsages(blocked)}.\n\nTheir CUT was computed '
                'from it, so it cannot be deleted. You can correct its values.',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text;
    final visible = _items.where(_libraryFilter(query)).toList();
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(
            context.tr(pl: 'Biblioteka komponentów', en: 'Component library')),
        actions: [
          HelpButton(help: kHelpComponentLibrary),
          IconButton(
            tooltip: context.tr(pl: 'Dodaj komponent', en: 'Add component'),
            onPressed: () => _openDialog(),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: WorkspaceBody(
          maxWidth: 900,
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadFailed
                  ? EmptyState(
                      icon: Icons.refresh,
                      title: context.tr(
                          pl: 'Nie udało się wczytać biblioteki.',
                          en: 'Could not load the library.'),
                      onAction: _load,
                      actionIcon: Icons.refresh,
                      actionLabel:
                          context.tr(pl: 'Spróbuj ponownie', en: 'Try again'),
                    )
                  : _items.isEmpty
                      ? EmptyState(
                          icon: Icons.inventory_2_outlined,
                          title: context.tr(
                              pl: 'Biblioteka pusta', en: 'Library is empty'),
                          subtitle: context.tr(
                            pl: 'Dodaj pierwszy komponent, by uniknąć ponownego wpisywania średnic i grubości.',
                            en: 'Add your first component so you stop re-typing diameters and wall thicknesses.',
                          ),
                          actionLabel: context.tr(
                              pl: 'Dodaj komponent', en: 'Add component'),
                          onAction: () => _openDialog(),
                        )
                      : Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                              child: TextField(
                                key: const ValueKey('library-search'),
                                controller: _search,
                                maxLength: 120,
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  counterText: '',
                                  floatingLabelBehavior:
                                      FloatingLabelBehavior.always,
                                  prefixIcon: const Icon(Icons.search),
                                  hintText: context.tr(
                                      pl: 'Np. SS 114,3 × 3,05',
                                      en: 'E.g. SS 114.3 × 3.05'),
                                  labelText:
                                      context.tr(pl: 'Szukaj', en: 'Search'),
                                  suffixIcon: query.isEmpty
                                      ? null
                                      : IconButton(
                                          tooltip: context.tr(
                                              pl: 'Wyczyść',
                                              en: 'Clear search'),
                                          icon: const Icon(Icons.close),
                                          onPressed: () =>
                                              setState(_search.clear),
                                        ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: visible.isEmpty
                                  ? EmptyState(
                                      icon: Icons.search_off,
                                      title: context.tr(
                                          pl: 'Brak pasujących komponentów',
                                          en: 'No matching components'),
                                      onAction: () => setState(_search.clear),
                                      actionIcon: Icons.close,
                                      actionLabel: context.tr(
                                          pl: 'Wyczyść filtr',
                                          en: 'Clear filter'),
                                    )
                                  : ListView.separated(
                                      itemCount: visible.length,
                                      separatorBuilder: (_, __) =>
                                          const Divider(height: 0),
                                      itemBuilder: (context, i) {
                                        final c = visible[i];
                                        final (title, detail) =
                                            _libraryLabel(context, c);
                                        return ListTile(
                                          key: ValueKey('library-${c.id}'),
                                          title: Text(title,
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w600)),
                                          subtitle: Padding(
                                              padding:
                                                  const EdgeInsets.only(top: 3),
                                              child: Text(detail)),
                                          onTap: () => _openDialog(existing: c),
                                          onLongPress: () => copyToClipboard(
                                              context,
                                              [title, detail].join('\n'),
                                              label: context.tr(
                                                  pl: 'Komponent',
                                                  en: 'Component')),
                                          trailing: IconButton(
                                            tooltip: context.tr(
                                                pl: 'Usuń', en: 'Delete'),
                                            icon: const Icon(
                                                Icons.delete_outline),
                                            onPressed: () => _delete(c),
                                          ),
                                        );
                                      },
                                    ),
                            ),
                          ],
                        )),
    );
  }
}

/// What a save in [ComponentEditDialog] leaves behind: the segments that use
/// the saved entry (their stored CUT did not follow the change).
class _SaveResult {
  const _SaveResult(this.entry, this.usages);
  final LibraryComponent entry;
  final List<LibraryUsage> usages;
}

/// Add ([existing] null) or correct a library entry.
class ComponentEditDialog extends StatefulWidget {
  const ComponentEditDialog({super.key, this.existing, required this.dao});
  final ComponentLibraryDao dao;

  final LibraryComponent? existing;

  @override
  State<ComponentEditDialog> createState() => _ComponentEditDialogState();
}

class _ComponentEditDialogState extends State<ComponentEditDialog> {
  ComponentLibraryDao get _dao => widget.dao;

  late final LibraryComponent? _e = widget.existing;
  late final _diameter = TextEditingController(text: _num(_e?.diameterMm));
  late final _wall = TextEditingController(text: _num(_e?.wallThicknessMm));
  late final _axis = TextEditingController(text: _num(_e?.axisMm));
  late final _len = TextEditingController(text: _num(_e?.lengthMm));
  late final _diamOut = TextEditingController(text: _num(_e?.diameterOutMm));

  late String _type = _e?.type ?? 'ELB90';
  late String _materialGroup = _e?.materialGroup ?? 'SS';
  String? _error;
  final _message = GlobalKey();

  void _showMessage() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _message.currentContext;
      if (anchor != null) Scrollable.ensureVisible(anchor, alignment: 1);
    });
  }

  bool _saving = false;

  /// An entry with the same key found on save — offered for overwrite.
  LibraryComponent? _duplicate;

  static String _num(double? v) {
    if (v == null) return '';
    return decimalInputText(v).replaceFirst(RegExp(r'\.0$'), '');
  }

  bool get _isAxial => _type == 'ELB90' || _type == 'ELB45' || _type == 'TEE';
  bool get _isReducer => _type == 'REDUCER';

  @override
  void dispose() {
    for (final c in [_diameter, _wall, _axis, _len, _diamOut]) {
      c.dispose();
    }
    super.dispose();
  }

  void _fail(String pl, String en) {
    if (!mounted) return;
    setState(() {
      _error = context.tr(pl: pl, en: en);
      _showMessage();
      _saving = false;
    });
  }

  /// The entry as typed, or null (with [_error] set) when it is not valid.
  LibraryComponent? _read({required String id}) {
    final d = parseDecimal(_diameter.text);
    final w = parseDecimal(_wall.text);
    if (d == null || d <= 0) {
      _fail('Podaj średnicę', 'Enter diameter');
      return null;
    }
    if (w == null || w <= 0 || (!_isReducer && w >= d / 2)) {
      _fail('Podaj grubość ścianki (mniejszą niż połowa średnicy)',
          'Enter a wall thickness (below half the diameter)');
      return null;
    }
    double? axis;
    double? len;
    double? out;
    var large = d;
    if (_isAxial) {
      axis = parseDecimal(_axis.text);
      if (axis == null || axis <= 0) {
        _fail('Podaj wymiar do osi', 'Enter axis dimension');
        return null;
      }
    } else {
      len = parseDecimal(_len.text);
      // L = 0 is exactly the reducer defect this screen exists to correct:
      // "to the far face" would subtract nothing.
      if (len == null || len <= 0) {
        final ref = _isReducer ? 'H' : 'L';
        _fail(
            'Podaj długość $ref (większą od 0)', 'Enter length $ref (above 0)');
        return null;
      }
      if (_isReducer) {
        out = parseDecimal(_diamOut.text);
        if (out == null || out <= 0 || (out - d).abs() <= 0.05) {
          _fail('Podaj średnicę drugiego końca (inną niż pierwszego)',
              'Enter the other end diameter (different from the first)');
          return null;
        }
        // Stored large end → small end, whichever order was typed.
        if (out > d) {
          large = out;
          out = d;
        }
        if (w >= out / 2) {
          _fail('Podaj ściankę poniżej połowy mniejszej średnicy.',
              'Wall thickness must be below half the smaller diameter.');
          return null;
        }
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    return LibraryComponent(
      id: id,
      materialGroup: _materialGroup,
      type: _type,
      diameterMm: large,
      wallThicknessMm: w,
      axisMm: axis,
      lengthMm: len,
      measurementMode: _isAxial || _isReducer
          ? null
          : (_e?.type == _type
                  ? _e?.measurementMode
                  : _duplicate?.measurementMode) ??
              'FACE',
      diameterOutMm: out,
      createdAt: _e?.createdAt ?? now,
      updatedAt: now,
    );
  }

  Future<void> _save({bool overwriteDuplicate = false}) async {
    if (_saving) return;
    setState(() {
      _error = null;
      _saving = true;
    });
    final dup = _duplicate;
    final target = overwriteDuplicate && dup != null
        ? dup.id
        : (_e?.id ?? const Uuid().v4());
    final c = _read(id: target);
    if (c == null) return;

    try {
      if (!overwriteDuplicate) {
        final same = await _dao.findSameKind(c);
        if (!mounted) return;
        if (same != null) {
          setState(() {
            _duplicate = same;
            _showMessage();
            final (title, detail) = _libraryLabel(context, same);
            _saving = false;
            _error = context.tr(
              pl: 'Ten komponent jest już w bibliotece.\n$title\n$detail',
              en: 'This component is already in your library.\n$title\n$detail',
            );
          });
          return;
        }
      }
      if (_e != null || overwriteDuplicate) {
        if (await _dao.update(c) == 0) {
          _fail('Wpis już nie istnieje. Otwórz bibliotekę ponownie.',
              'This entry no longer exists. Reopen the library.');
          return;
        }
      } else {
        await _dao.insert(c);
      }
      final usages = await _dao.usages(c.id);
      if (mounted) Navigator.pop(context, _SaveResult(c, usages));
    } catch (e) {
      debugPrint('ComponentEditDialog save failed: $e');
      _fail('Nie udało się zapisać wpisu.', 'Could not save the entry.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final d1 = parseDecimal(_diameter.text);
    final d2 = parseDecimal(_diamOut.text);
    final hHint = _isReducer && d1 != null && d2 != null
        ? suggestedReducerLength(d1, d2)
        : null;
    final dup = _duplicate;
    Widget number(String key, TextEditingController input, String caption) =>
        Padding(
          padding: const EdgeInsets.only(top: 14),
          child: FieldCaption(
            label: caption,
            builder: (label, _) => TextField(
              key: ValueKey(key),
              controller: input,
              keyboardType: numberKeyboard(),
              inputFormatters: numberInputFormatters(),
              onChanged: (_) => setState(() {
                _duplicate = null;
                _error = null;
              }),
              decoration: InputDecoration(labelText: label),
            ),
          ),
        );
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      title: Text(_e == null
          ? context.tr(pl: 'Dodaj komponent', en: 'Add component')
          : context.tr(pl: 'Popraw komponent', en: 'Edit component')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              isExpanded: true,
              itemHeight: null,
              initialValue: _materialGroup,
              items: const [
                DropdownMenuItem(value: 'SS', child: Text('SS')),
                DropdownMenuItem(value: 'CS', child: Text('CS')),
              ],
              onChanged: (v) => setState(() {
                _materialGroup = v ?? 'SS';
                _error = null;
                _duplicate = null;
              }),
              decoration: InputDecoration(
                  labelText: context.tr(pl: 'Materiał', en: 'Material')),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              isExpanded: true,
              itemHeight: null,
              initialValue: _type,
              items: [
                for (final entry in libraryComponentNames.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(
                        context.tr(pl: entry.value.$1, en: entry.value.$2)),
                  ),
              ],
              onChanged: (v) => setState(() {
                _type = v ?? 'ELB90';
                _error = null;
                _duplicate = null;
              }),
              decoration:
                  InputDecoration(labelText: context.tr(pl: 'Typ', en: 'Type')),
            ),
            number(
                'lib-diameter',
                _diameter,
                _isReducer
                    ? context.tr(
                        pl: 'Średnica jednego końca (mm)',
                        en: 'Diameter of one end (mm)')
                    : context.tr(pl: 'Średnica (mm)', en: 'Diameter (mm)')),
            if (_isReducer)
              number(
                  'lib-diameter-out',
                  _diamOut,
                  context.tr(
                      pl: 'Średnica drugiego końca (mm)',
                      en: 'Diameter of the other end (mm)')),
            number(
                'lib-wall',
                _wall,
                context.tr(
                    pl: 'Grubość ścianki (mm)', en: 'Wall thickness (mm)')),
            if (_isAxial)
              number(
                  'lib-axis',
                  _axis,
                  context.tr(
                      pl: 'Wymiar do osi A (mm)',
                      en: 'A dimension to axis (mm)'))
            else
              number(
                  'lib-length',
                  _len,
                  _isReducer
                      ? context.tr(
                          pl: 'Długość H czoło–czoło (mm)',
                          en: 'Length H face to face (mm)')
                      : context.tr(pl: 'Długość L (mm)', en: 'Length L (mm)')),
            if (hHint != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.menu_book_outlined, size: 18),
                    label: Text(context.tr(
                      pl: 'Wstaw H = ${hHint.h.toStringAsFixed(0)} mm (ASME B16.9, DN${hHint.dn})',
                      en: 'Use H = ${hHint.h.toStringAsFixed(0)} mm (ASME B16.9, DN${hHint.dn})',
                    )),
                    onPressed: () => setState(() {
                      _len.text = hHint.h.toStringAsFixed(0);
                      _error = null;
                      _duplicate = null;
                    }),
                  ),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                key: _message,
                child: Text(_error!,
                    key: const ValueKey('lib-error'),
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            // Only when ADDING: correcting entry A into a copy of entry B
            // would leave two of the same — there the fitter edits B instead.
            if (dup != null && _e == null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('lib-overwrite'),
                  icon: const Icon(Icons.edit_note),
                  label: Text(context.tr(
                      pl: 'Popraw istniejący tymi wartościami',
                      en: 'Correct the existing one with these values')),
                  onPressed:
                      _saving ? null : () => _save(overwriteDuplicate: true),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
        ElevatedButton(
            onPressed: _saving ? null : () => _save(),
            child: Text(_saving
                ? context.tr(pl: 'Zapisywanie...', en: 'Saving...')
                : context.tr(pl: 'Zapisz', en: 'Save'))),
      ],
    );
  }
}
