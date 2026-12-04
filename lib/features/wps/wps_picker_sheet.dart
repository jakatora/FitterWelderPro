/// Wybór WPS z Biblioteki WPS — wspólny dla dziennika spoin (pole WPS
/// spoiny) i ekranu energii liniowej (zakres min–max i konwencja z WPS).
///
/// Pusta biblioteka nie jest błędem: arkusz mówi, skąd wziąć WPS, i otwiera
/// bibliotekę; po powrocie lista się odświeża.
library;

import 'package:flutter/material.dart';

import '../../database/wps_dao.dart';
import '../../domain/welding/heat_input.dart';
import '../../domain/wps/wps_record.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../widgets/account_session_popup.dart';
import '../qualification/form_bits.dart' show formatDecimalField;
import 'wps_library_page.dart';

/// Źródło listy WPS (w testach — lista w pamięci).
typedef WpsLoader = Future<List<WpsRecord>> Function();

Future<WpsRecord?> showWpsPickerSheet(
  BuildContext context, {
  String? currentId,
  WpsLoader? load,
}) =>
    showOwnerBoundBottomSheet<WpsRecord>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kCard,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: SafeArea(
            child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
          child: WpsPickerList(
            currentId: currentId,
            load: load ?? () => WpsDao().listAll(),
          ),
        )),
      ),
    );

String _range(double? min, double? max, {required bool en}) {
  if (min == null && max == null) return '';
  final low = formatDecimalField(min, english: en);
  final high = formatDecimalField(max, english: en);
  if (min == null) return '≤ $high';
  if (max == null) return '≥ $low';
  return '$low–$high';
}

/// Jedna linia opisu WPS na liście: procesy, grupa, t, D, pozycje, energia.
String wpsSummaryLine(WpsRecord w, {required bool en}) {
  final t = _range(w.thicknessMinMm, w.thicknessMaxMm, en: en);
  final d = _range(w.diameterMinMm, w.diameterMaxMm, en: en);
  final hi = _range(w.heatInputMinKjMm, w.heatInputMaxKjMm, en: en);
  final method = switch (w.heatInputMethod) {
    HeatInputStandard.en1011 => 'EN',
    HeatInputStandard.asmeIx => 'ASME',
  };
  return [
    if (w.docStatus == WpsDocStatus.preliminary) 'pWPS',
    if (w.docStatus == WpsDocStatus.withdrawn) en ? 'WITHDRAWN' : 'WYCOFANA',
    if (w.processes.trim().isNotEmpty) w.processes.trim(),
    if (w.materialGroup.trim().isNotEmpty) 'gr. ${w.materialGroup.trim()}',
    if (t.isNotEmpty) 't $t mm',
    if (d.isNotEmpty) 'D $d mm',
    if (w.positions.trim().isNotEmpty) w.positions.trim(),
    if (hi.isNotEmpty) '$hi kJ/mm $method',
  ].join(' · ');
}

class WpsPickerList extends StatefulWidget {
  final String? currentId;
  final WpsLoader load;

  const WpsPickerList({super.key, this.currentId, required this.load});

  @override
  State<WpsPickerList> createState() => _WpsPickerListState();
}

class _WpsPickerListState extends State<WpsPickerList> {
  late Future<List<WpsRecord>> _future = widget.load();
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _openLibrary() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const WpsLibraryPage()),
    );
    if (mounted) setState(() => _future = widget.load());
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    return FutureBuilder<List<WpsRecord>>(
      future: _future,
      builder: (context, snap) {
        final records = snap.data ?? const <WpsRecord>[];
        final matches = filterWpsRecords(records, _query.text);
        return CustomScrollView(
          shrinkWrap: true,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              sliver: SliverToBoxAdapter(
                  child: Row(children: [
                Expanded(
                    child: Text(context.tr(pl: 'Wybierz WPS', en: 'Pick WPS'),
                        style: Theme.of(context).textTheme.titleMedium)),
                IconButton(
                    tooltip:
                        context.tr(pl: 'Biblioteka WPS', en: 'WPS library'),
                    onPressed: _openLibrary,
                    icon: const Icon(Icons.library_books_outlined)),
                CloseButton(onPressed: () => Navigator.pop(context)),
              ])),
            ),
            if (records.length > 1)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                sliver: SliverToBoxAdapter(
                    child: TextField(
                  key: const ValueKey('wps-picker-search'),
                  controller: _query,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: context.tr(
                        pl: 'Numer, proces lub pozycja',
                        en: 'Number, process or position'),
                    suffixIcon: _query.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
                            onPressed: () => setState(_query.clear),
                            icon: const Icon(Icons.clear)),
                  ),
                )),
              ),
            if (snap.hasError || !snap.hasData || matches.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                sliver: SliverToBoxAdapter(
                    child: snap.hasError
                        ? TextButton.icon(
                            onPressed: () =>
                                setState(() => _future = widget.load()),
                            icon: const Icon(Icons.refresh),
                            label: Text(context.tr(
                                pl: 'Nie udało się odczytać WPS. Ponów',
                                en: 'Could not load WPSs. Retry')))
                        : !snap.hasData
                            ? const Center(child: CircularProgressIndicator())
                            : Text(records.isEmpty
                                ? context.tr(
                                    pl:
                                        'Biblioteka WPS jest pusta. Otwórz bibliotekę, aby dodać instrukcję.',
                                    en:
                                        'Your WPS library is empty. Open the library to add a procedure.')
                                : context.tr(
                                    pl: 'Brak pasujących WPS',
                                    en: 'No matching WPS'))),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                sliver: SliverList.builder(
                    itemCount: matches.length,
                    itemBuilder: (_, i) {
                      final w = matches[i];
                      final selected = w.id == widget.currentId;
                      final summary = wpsSummaryLine(w, en: en);
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Semantics(
                            selected: selected,
                            button: true,
                            child: InkWell(
                              key: ValueKey('wps-pick-${w.id}'),
                              onTap: () => Navigator.pop(context, w),
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                constraints: const BoxConstraints(
                                    minHeight: kMinTapTarget),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? kArc.withValues(alpha: 0.12)
                                      : kBg,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: selected ? kArc : kBorder),
                                ),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(w.displayName,
                                          style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w800,
                                              color: kText)),
                                      if (summary.isNotEmpty)
                                        Text(summary,
                                            style: const TextStyle(
                                                fontSize: 12, color: kTextSec)),
                                    ]),
                              ),
                            )),
                      );
                    }),
              ),
          ],
        );
      },
    );
  }
}
