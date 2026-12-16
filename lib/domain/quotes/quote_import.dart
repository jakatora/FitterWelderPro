/// Import spoin do wyceny: spoiny, które monter ma już w aplikacji (mapa
/// spoin zapisanego odczytu skanera izometryku, dziennik spoin, trasa
/// projektu CUT), zamieniane na pozycje wyceny — zgrupowane po rodzaju
/// złącza, wymiarze i pozycji („12 × doczołowa DN100 Sch 40 (Ø114,3 ×
/// 6,02), PF / 5G").
///
/// Zasady:
///  * wymiarów NIE zgadujemy — spoina bez OD albo ścianki nie trafia do
///    żadnej grupy, tylko do [QuoteImportPlan.skipped] (powód
///    [ImportSkipReason.noSize]); wymiar, z którym pozycja wyceny byłaby
///    błędna (ścianka ≥ promień, literówka „114300"), też — z powodem
///    [ImportSkipReason.badSize];
///  * rodzaj złącza ([quoteKindForJointType]): BW → doczołowa rury,
///    SW (mufa) i FW (pachwina) → pachwina na rurze z a =
///    [socketWeldThroatMm] ścianki (ta sama reguła co w oknie pozycji),
///    BR → króciec nasadzany (OD/ścianka odgałęzienia, OD rury głównej gdy
///    znane); brak oznaczenia → doczołowa — najczęstsza spoina rurociągu,
///    pokazywana w podglądzie jako założenie;
///  * pozycja ([quotePositionForCode]): kod ISO 6947 / ASME IX z danych →
///    [WeldPosition]; brak albo kod nieznany → domyślna pozycja wyceny
///    ([defaultImportPosition]: warsztat PA, obiekt PF) — też jako założenie;
///  * warsztat / obiekt nie dzieli grup — to informacja przy grupie;
///  * spoina, o której źródło wie, ale nie mówi, jaka jest (projekt CUT:
///    kołnierz bez typu, wolny koniec kształtki…), przychodzi z
///    [ImportWeld.skip] i idzie prosto do pominiętych „do sprawdzenia"
///    z tym powodem — grupowanie jej nie widzi.
///
/// Czysty Dart (bez bazy i widżetów) — źródła podają [ImportWeld]:
/// dziennik przez [importWeldFromJournal], skan przez
/// `services/scan_quote_import.dart`, projekt CUT przez
/// `services/cut_quote_import.dart`.
library;

import '../../data/pipe_schedules.dart';
import '../weld_journal/weld_dimensions.dart';
export '../weld_journal/weld_dimensions.dart' show parseJournalDimensionMm;
import '../weld_journal/weld_entry.dart';
import 'weld_geometry.dart';
import 'journal_ref.dart';
import '../../models/scan_sheet.dart';
import 'iso_issue.dart';
import 'weld_quote.dart';

/// Warsztat (prefabrykacja) / obiekt (montaż) — informacja przy grupie.
enum ImportLocation { shop, field, unknown }

/// Jedna spoina ze źródła, w postaci niezależnej od źródła.
class ImportWeld {
  /// Numer spoiny ze źródła (do podglądu).
  final String ref;

  /// Kod rodzaju złącza jak w źródle (`BW`, `SW`, `BR`, `FW`) albo pusty.
  final String jointType;

  /// Średnica zewnętrzna rury (dla BR — odgałęzienia), mm; null = brak.
  final double? odMm;

  /// Ścianka rury (dla BR — odgałęzienia), mm; null = brak.
  final double? wallMm;

  /// Średnica rury głównej przy odgałęzieniu (BR), mm; null = nieznana.
  final double? headerOdMm;

  /// Kod pozycji jak w źródle (`PA`, `5G`, `H-L045`…) albo pusty.
  final String position;

  final ImportLocation location;

  /// Źródło wie o tej spoinie, ale nie wie, jaka jest (albo czy w ogóle
  /// jest) — idzie do pominiętych z tym powodem, bez grupowania. Null =
  /// zwykła spoina.
  final ImportSkipReason? skip;

  final String? cutSlot;
  final JournalRef? journalRow;
  // Preview only. A free-text grade never changes the quote's material.
  final String journalMaterial;

  /// Null keeps legacy label inference. An empty value means the source
  /// does not specify a unique schedule, so display only DN and dimensions.
  final String? sourceSchedule;

  const ImportWeld({
    this.cutSlot,
    this.journalRow,
    this.journalMaterial = '',
    this.sourceSchedule,
    this.ref = '',
    this.jointType = '',
    this.odMm,
    this.wallMm,
    this.headerOdMm,
    this.position = '',
    this.location = ImportLocation.unknown,
    this.skip,
  });
}

/// Dlaczego spoina nie weszła do wyceny.
enum ImportSkipReason {
  /// One sheet may contain two readings of the same physical joint.
  repeatedNumber,

  /// More than one plausible combination of branch and header sizes.
  ambiguousBranch,

  /// Brak OD albo ścianki (dla BR: rozmiaru odgałęzienia) — nie zgadujemy.
  noSize,

  /// Wymiar jest, ale pozycja wyceny byłaby błędna (ścianka ≥ promień,
  /// wartość daleko poza zakresem — literówka?).
  badSize,

  /// Projekt CUT: kołnierz bez typu — WN to doczołowa, SO / SW pachwinowa,
  /// luźny / gwintowany bez spoiny; CUT typu nie zapisuje.
  flangeType,

  /// Projekt CUT: zawór — CUT nie zapisuje, czy jest do wspawania (BW),
  /// mufowy (SW), czy kołnierzowy / gwintowany (bez spoiny).
  valveEnds,

  /// Projekt CUT: kształtka bez typu z korpusem (projekt ze skanu / szkicu,
  /// wpis usunięty z biblioteki) — kołnierz, zawór czy redukcja, nie wiadomo.
  fittingType,

  /// Projekt CUT: koniec kształtki bez odcinka rury w projekcie (spoina
  /// kształtka–kształtka albo poza zakresem projektu) — co jest po drugiej
  /// stronie, nie wiadomo.
  openPort,
}

class ImportSkipped {
  final ImportWeld weld;
  final ImportSkipReason reason;
  const ImportSkipped(this.weld, this.reason);
}

/// Rodzaj złącza wyceny dla kodu ze źródła; `assumed` — kod pusty albo
/// nieznany, przyjęto doczołową.
({JointKind kind, bool assumed}) quoteKindForJointType(String code) =>
    switch (code.trim().toUpperCase()) {
      WeldJointType.butt => (kind: JointKind.pipeButt, assumed: false),
      WeldJointType.socket ||
      WeldJointType.fillet =>
        (kind: JointKind.pipeFillet, assumed: false),
      WeldJointType.branch => (kind: JointKind.branch, assumed: false),
      _ => (kind: JointKind.pipeButt, assumed: true),
    };

/// Pozycja wyceny dla kodu ISO 6947 / ASME IX ze źródła albo null (brak,
/// kod nieznany). Pozycje, których wycena nie ma osobno, idą do najbliższej
/// wolniejszej: PB/2F → PC, PG/PH/3G → PF, PD/4F → PE, J-L045 → H-L045.
WeldPosition? quotePositionForCode(String code) {
  final c = code.toUpperCase().replaceAll(RegExp(r'[\s_]'), '');
  return switch (c) {
    'PA' || '1G' || '1F' => WeldPosition.pa,
    'PB' || '2F' || 'PC' || '2G' => WeldPosition.pc,
    'PF' || 'PG' || 'PH' || '5G' || '5F' || '3G' || '3F' => WeldPosition.pf,
    'H-L045' || 'HL045' || 'J-L045' || 'JL045' || '6G' || '6GR' =>
      WeldPosition.hl045,
    'PE' || 'PD' || '4G' || '4F' => WeldPosition.pe,
    _ => null,
  };
}

/// Pozycja dla spoiny bez pozycji w danych — jak nowa pozycja wyceny:
/// warsztat PA (rura obracana), obiekt / trudny dostęp PF (rura stała).
WeldPosition defaultImportPosition(QuoteSite site) =>
    site == QuoteSite.shop ? WeldPosition.pa : WeldPosition.pf;

/// Kolejność szukania schedule do etykiety (wiele schedule ma tę samą
/// ściankę — 40 = STD = 40S do DN250): najpierw typowe dla materiału.
const List<String> _kCarbonLabelOrder = [
  '40', '80', '160', 'STD', 'XS', 'XXS', '10S', '5S', '40S', '80S',
];
const List<String> _kStainlessLabelOrder = [
  '10S', '40S', '80S', '5S', '40', '80', '160', 'STD', 'XS', 'XXS',
];

/// Etykieta rozmiaru jak w oknie pozycji: „DN100 Sch 40", „DN100" (OD
/// z tabeli, ścianka spoza niej) albo pusta (OD spoza tabeli).
String pipeSizeLabel(double odMm, double wallMm,
    {bool stainless = false, String? sourceSchedule}) {
  PipeRow? row;
  for (final r in kPipeWalls) {
    if ((r.od - odMm).abs() <= 0.05) {
      row = r;
      break;
    }
  }
  if (row == null) return '';
  if (sourceSchedule != null) {
    final thickness = row.walls[sourceSchedule];
    if (thickness != null && (thickness - wallMm).abs() < 0.005) {
      return 'DN${row.dn} Sch $sourceSchedule';
    }
    return 'DN${row.dn}';
  }
  for (final s in stainless ? _kStainlessLabelOrder : _kCarbonLabelOrder) {
    final w = row.walls[s];
    if (w != null && (w - wallMm).abs() < 0.005) return 'DN${row.dn} Sch $s';
  }
  return 'DN${row.dn}';
}

/// Grupa takich samych spoin — jedna przyszła pozycja wyceny.
class QuoteImportGroup {
  /// Klucz grupy (rodzaj, OD, ścianka, rura główna, pozycja).
  final String key;
  final JointKind kind;
  final double odMm;
  final double wallMm;

  /// Grubość a pachwiny (SW/FW), mm; 0 dla doczołowych i króćców.
  final double throatMm;

  /// Rura główna przy króćcu, mm; 0 = nieznana.
  final double headerOdMm;
  final String sizeLabel;
  final WeldPosition position;

  final int count;
  final int shopCount;
  final int fieldCount;

  /// Ile spoin grupy nie miało rodzaju w danych (przyjęto doczołową).
  final int kindAssumedCount;

  /// Ile spoin grupy nie miało (znanej) pozycji w danych.
  final int positionAssumedCount;

  /// Numery spoin ze źródła, w kolejności źródła.
  final List<String> refs;

  final List<String> cutSlots;
  final List<JournalRef> journalRows;
  final Set<String> journalMaterials;

  const QuoteImportGroup({
    this.cutSlots = const [],
    this.journalRows = const [],
    this.journalMaterials = const {},
    required this.key,
    required this.kind,
    required this.odMm,
    required this.wallMm,
    required this.throatMm,
    required this.headerOdMm,
    required this.sizeLabel,
    required this.position,
    required this.count,
    required this.shopCount,
    required this.fieldCount,
    required this.kindAssumedCount,
    required this.positionAssumedCount,
    required this.refs,
  });

  int get unknownLocationCount => count - shopCount - fieldCount;

  /// Pozycja wyceny z tej grupy. [position] — zmiana pozycji w podglądzie.
  QuoteJoint toJoint({
    required String id,
    String label = '',
    WeldPosition? position,
  }) =>
      _joint(
        id: id,
        kind: kind,
        od: odMm,
        wall: wallMm,
        throat: throatMm,
        header: headerOdMm,
        sizeLabel: sizeLabel,
        label: label,
        count: count,
        position: position ?? this.position,
      );
}

/// Domyślny rowek jak w oknie pozycji: rura — faza 30° (α = 60°), króciec —
/// faza 45°; próg 1,5, szczelina 2,5.
QuoteJoint _joint({
  required String id,
  required JointKind kind,
  required double od,
  required double wall,
  required double throat,
  required double header,
  String sizeLabel = '',
  String label = '',
  int count = 1,
  WeldPosition position = WeldPosition.pa,
}) =>
    QuoteJoint(
      id: id,
      kind: kind,
      label: label,
      sizeLabel: sizeLabel,
      odMm: od,
      wallMm: wall,
      throatMm: throat,
      count: count,
      angleDeg: kind == JointKind.branch ? 45 : 60,
      rootFaceMm: 1.5,
      gapMm: 2.5,
      headerOdMm: header,
      position: position,
    );

/// Podgląd importu: grupy i spoiny pominięte.
class QuoteImportPlan {
  final List<QuoteImportGroup> groups;
  final List<ImportSkipped> skipped;

  const QuoteImportPlan({required this.groups, required this.skipped});

  /// Spoiny w grupach.
  int get weldCount => groups.fold(0, (a, g) => a + g.count);

  int get skippedCount => skipped.length;

  /// Wszystkie spoiny źródła.
  int get totalCount => weldCount + skippedCount;

  int skippedFor(ImportSkipReason r) =>
      skipped.where((s) => s.reason == r).length;

  bool get isEmpty => totalCount == 0;
}

/// The grade is exactly the trimmed journal value. An empty grade or an
/// unknown location is its own choice, never shorthand for all rows.
typedef JournalBatch = ({ImportLocation site, String grade});

/// Only use after checking duplicate marks and removing already priced rows.
/// Regroup the chosen rows from scratch so refs, counts, assumed positions
/// and scan origins all describe the same work.
class JournalImportBatches {
  final WeldPosition defaultPosition;
  final bool stainless;
  final QuoteImportPlan all;
  final _rows = <JournalBatch, List<ImportWeld>>{};

  JournalImportBatches(List<ImportWeld> rows,
      {required this.defaultPosition, required this.stainless})
      : all = planQuoteImport(rows,
            defaultPosition: defaultPosition, stainless: stainless) {
    final skipped = {for (final item in all.skipped) item.weld};
    for (final row in rows) {
      if (skipped.contains(row) || row.journalRow == null) continue;
      final key = (site: row.location, grade: row.journalMaterial.trim());
      (_rows[key] ??= []).add(row);
    }
  }

  late final choices = List<JournalBatch>.unmodifiable(_rows.keys.toList()
    ..sort((a, b) {
      final order = a.site.index.compareTo(b.site.index);
      if (order != 0) return order;
      if (a.grade.isEmpty != b.grade.isEmpty) return a.grade.isEmpty ? 1 : -1;
      return a.grade.compareTo(b.grade);
    }));

  int count(JournalBatch batch) => _rows[batch]?.length ?? 0;

  QuoteImportPlan planFor(JournalBatch? batch) {
    if (batch == null) return all;
    final plan = planQuoteImport(_rows[batch] ?? const [],
        defaultPosition: defaultPosition, stainless: stainless);
    // Keep source-wide warnings even if a duplicate is in another batch.
    return QuoteImportPlan(groups: plan.groups, skipped: all.skipped);
  }
}

double? _positive(double? v) => v != null && v.isFinite && v > 0 ? v : null;

String _k(double v) => v.toStringAsFixed(2);

class _GroupBuilder {
  final JointKind kind;
  final double od;
  final double wall;
  final double throat;
  final double header;
  final WeldPosition position;
  final String key;
  int count = 0, shop = 0, field = 0, kindAssumed = 0, positionAssumed = 0;
  final List<String> refs = [];
  final List<String> cutSlots = [];
  final journalRows = <JournalRef>[];
  final journalMaterials = <String>{};
  final schedules = <String?>{};

  _GroupBuilder(this.key, this.kind, this.od, this.wall, this.throat,
      this.header, this.position);
}

/// Grupuje spoiny [welds] w pozycje wyceny. [defaultPosition] — dla spoin
/// bez pozycji w danych ([defaultImportPosition] wyceny); [stainless] tylko
/// wybiera schedule w etykiecie rozmiaru (10S/40S zamiast 40/STD).
QuoteImportPlan planQuoteImport(
  Iterable<ImportWeld> welds, {
  required WeldPosition defaultPosition,
  bool stainless = false,
}) {
  final groups = <String, _GroupBuilder>{};
  final skipped = <ImportSkipped>[];
  for (final w in welds) {
    final skip = w.skip;
    if (skip != null) {
      skipped.add(ImportSkipped(w, skip));
      continue;
    }
    final (:kind, :assumed) = quoteKindForJointType(w.jointType);
    final od = _positive(w.odMm);
    final wall = _positive(w.wallMm);
    if (od == null || wall == null) {
      skipped.add(ImportSkipped(w, ImportSkipReason.noSize));
      continue;
    }
    final header =
        kind == JointKind.branch ? (_positive(w.headerOdMm) ?? 0.0) : 0.0;
    final throat = kind.isFillet ? socketWeldThroatMm(wall) : 0.0;
    // Ta sama kontrola co przy zapisie pozycji — import nie może wnieść
    // pozycji, której wycena nie policzy.
    final probe = _joint(
        id: '', kind: kind, od: od, wall: wall, throat: throat, header: header);
    if (!probe.isValid || (header > 0 && header < od)) {
      skipped.add(ImportSkipped(w, ImportSkipReason.badSize));
      continue;
    }
    final mapped = quotePositionForCode(w.position);
    final position = mapped ?? defaultPosition;
    final key = [
      kind.code,
      _k(od),
      _k(wall),
      _k(header),
      position.code,
    ].join('|');
    final g = groups[key] ??=
        _GroupBuilder(key, kind, od, wall, throat, header, position);
    g.count++;
    g.schedules.add(w.sourceSchedule);
    if (w.cutSlot != null) g.cutSlots.add(w.cutSlot!);
    if (w.location == ImportLocation.shop) g.shop++;
    if (w.location == ImportLocation.field) g.field++;
    if (assumed) g.kindAssumed++;
    if (mapped == null) g.positionAssumed++;
    final ref = w.ref.trim();
    if (ref.isNotEmpty) g.refs.add(ref);
    if (w.journalRow case final row?) {
      g.journalRows.add(row);
      g.journalMaterials.add(w.journalMaterial.trim());
    }
  }
  final list = groups.values.toList()
    ..sort((a, b) {
      var c = a.kind.index.compareTo(b.kind.index);
      if (c != 0) return c;
      c = a.od.compareTo(b.od);
      if (c != 0) return c;
      c = a.wall.compareTo(b.wall);
      if (c != 0) return c;
      c = a.header.compareTo(b.header);
      if (c != 0) return c;
      return a.position.index.compareTo(b.position.index);
    });
  return QuoteImportPlan(
    groups: [
      for (final g in list)
        QuoteImportGroup(
          key: g.key,
          kind: g.kind,
          odMm: g.od,
          wallMm: g.wall,
          throatMm: g.throat,
          headerOdMm: g.header,
          sizeLabel: pipeSizeLabel(g.od, g.wall, stainless: stainless,
              sourceSchedule: g.schedules.length == 1 ? g.schedules.single : ''),
          position: g.position,
          count: g.count,
          shopCount: g.shop,
          fieldCount: g.field,
          kindAssumedCount: g.kindAssumed,
          positionAssumedCount: g.positionAssumed,
          refs: List.unmodifiable(g.refs),
          cutSlots: List.unmodifiable(g.cutSlots),
          journalRows: List.unmodifiable(g.journalRows),
          journalMaterials: Set.unmodifiable(g.journalMaterials),
        ),
    ],
    skipped: List.unmodifiable(skipped),
  );
}

/// Review hints, never a mapping between physical welds. A newer scan can
/// reorder the pipes and renumber every weld, or be a different package.
enum IsoQuoteKind { scan, journal, cut }

typedef IsoComparison = ({
  String drawing,
  String before,
  String after,
  ScanSheetSnapshot? beforePage,
  ScanSheetSnapshot? afterPage,
  IsoQuoteKind priorKind,
  IsoQuoteKind nextKind,
});

Map<IsoComparison, Set<String>> compareIsoImports(
  WeldQuote quote,
  Iterable<QuoteImportGroup> selected, {
  String? sheet,
  String? cutProject,
  IsoIssue? issue,
  Map<String, IsoIssue> archived = const {},
  ScanSheetSnapshot? page,
}) =>
    reviewIsoImports(quote, selected, sheet: sheet, cutProject: cutProject,
        issue: issue, archived: archived, page: page)
    .map((key, marks) => MapEntry(key, marks.repeated));

/// A common ISO number warrants review even if the weld numbers changed.
/// Store the two sets separately so the user can check them on the sheet.
class IsoReviewMarks {
  final before = <String>{};
  final repeated = <String>{};
  final Set<String> after;

  IsoReviewMarks(Iterable<String> next) : after = next.toSet();
}

Map<IsoComparison, IsoReviewMarks> reviewIsoImports(
  WeldQuote quote,
  Iterable<QuoteImportGroup> selected, {
  String? sheet,
  String? cutProject,
  IsoIssue? issue,
  Map<String, IsoIssue> archived = const {},
  ScanSheetSnapshot? page,
}) {
  final warnings = <IsoComparison, IsoReviewMarks>{};
  if (quote.joints.isEmpty) return warnings;

  // Aggregate only the selected welds. Journal groups may span drawings.
  final incoming = <(String?, String?), (IsoIssue?, Map<String, String>)>{};
  void add(IsoIssue? current, Iterable<String> marks) {
    final key = (current?.key, current?.revision);
    final refs = (incoming[key] ??= (current, <String, String>{})).$2;
    for (final mark in marks) {
      final clean = mark.trim();
      if (clean.isNotEmpty) refs[clean.toUpperCase()] = clean;
    }
  }

  var nextKind = cutProject == null ? IsoQuoteKind.scan : IsoQuoteKind.cut;
  for (final group in selected) {
    if (group.journalRows.isNotEmpty) {
      nextKind = IsoQuoteKind.journal;
      for (final row in group.journalRows) {
        add(row.issue ?? issue, [if (row.weldMark case final mark?) mark]);
      }
    } else {
      add(issue, cutProject == null ? group.refs : const []);
    }
  }
  if (incoming.isEmpty) return warnings;
  final byNumber = <String, List<(IsoIssue?, Map<String, String>)>>{};
  for (final pair in incoming.values) {
    final current = pair.$1;
    if (current != null) (byNumber[current.key] ??= []).add(pair);
  }

  for (final joint in quote.joints) {
    final scan = joint.scanOrigin, cut = joint.cutOrigin;
    if (cutProject != null && cut?.projectId == cutProject) continue;
    final previousSheet = scan?.sheet ?? cut?.scanSheet;
    final sameSheet = sheet != null && previousSheet == sheet;
    // The scan picker already excludes used marks and blocks mixing
    // incompatible reviews of one scan. CUT uses separate physical slots.
    if (sameSheet && cut == null && cutProject == null) continue;
    final priorKind = cut != null
        ? IsoQuoteKind.cut
        : joint.journalRows.isNotEmpty
            ? IsoQuoteKind.journal
            : IsoQuoteKind.scan;
    final persisted = cut?.issue ??
        scan?.issue ??
        (scan != null && !scan.revision.startsWith('journal-')
            ? archived[scan.sheet]
            : null);

    void check(IsoIssue? previous, Iterable<String> marks) {
      final candidates = sameSheet ? incoming.values : byNumber[previous?.key];
      if (candidates == null) return;
      for (final (current, refs) in candidates) {
        final common = <String>{
          for (final mark in marks)
            if (refs[mark.trim().toUpperCase()] case final value?) value,
        };
        // Different packages of one manual journal are routine. Only
        // signal a repeated mark or another revision in that case.
        if (previousSheet == null &&
            sheet == null &&
            common.isEmpty &&
            priorKind == IsoQuoteKind.journal &&
            nextKind == IsoQuoteKind.journal &&
            previous?.revision == current?.revision) {
          continue;
        }
        final match = (
          drawing:
              previous != null && current != null && previous.key != current.key
                  ? '${previous.number} → ${current.number}'
                  : previous?.number ?? current?.number ?? '',
          before: previous?.revision ?? '',
          after: current?.revision ?? '',
          beforePage: cut?.page ?? scan?.page,
          afterPage: page,
          priorKind: priorKind,
          nextKind: nextKind,
        );
        final review = warnings[match] ??= IsoReviewMarks(refs.values);
        review.before.addAll(marks.map((s) => s.trim()).where((s) => s.isNotEmpty));
        review.repeated.addAll(common);
      }
    }

    if (joint.journalRows.isNotEmpty) {
      for (final row in joint.journalRows) {
        check(
            row.issue ?? persisted, [if (row.weldMark case final mark?) mark]);
      }
    } else if (scan != null || cut != null) {
      check(persisted, scan?.marks ?? const []);
    }
  }
  return warnings;
}

/// Najdłuższy opis pozycji (jak pole „Opis" w oknie pozycji).
const int kImportLabelMaxLength = 80;

/// Pozycje wyceny z zaznaczonych grup ([selected] — klucze), w kolejności
/// podglądu. [positions] — pozycje zmienione w podglądzie (klucz grupy →
/// pozycja); [label] — źródło („ISO 12-345 rev B", „TP-03").
List<QuoteJoint> quoteJointsFromImport(
  QuoteImportPlan plan, {
  required Set<String> selected,
  Map<String, WeldPosition> positions = const {},
  String label = '',
  required String Function() newId,
  ({String project, String revision, double gap})? cut,
  ({String sheet, String revision})? scan,
  IsoIssue? issue,
  String? cutSheet,
  ScanSheetSnapshot? page,
}) {
  var l = label.trim();
  if (l.length > kImportLabelMaxLength) {
    l = l.substring(0, kImportLabelMaxLength).trimRight();
  }
  return [
    for (final g in plan.groups)
      if (selected.contains(g.key))
        g.toJoint(id: newId(), label: l, position: positions[g.key]).copyWith(
          journalRows: g.journalRows,
          scanOrigin: () => scan == null ? null : ScanOrigin(scan.sheet, scan.revision, [
            for (final ref in g.refs) ref.trim(),
            if (g.refs.length < g.count) '',
          ], issue: issue, page: page),
          cutOrigin: () => cut == null || g.cutSlots.isEmpty ? null :
              CutOrigin(cut.project, cut.revision, g.cutSlots, issue: issue, scanSheet: cutSheet, page: page),
          gapMm: g.kind == JointKind.pipeButt ? cut?.gap : null,
        ),
  ];
}

// ─── Dziennik spoin ─────────────────────────────────────────────────────────

/// BR stores branch OD and wall separately from header OD since v41.
/// Legacy rows with no header keep the existing manual review warning.
ImportWeld importWeldFromJournal(WeldEntry e, {bool linkedScan = false,
    bool repeated = false}) {
  final row = JournalRef.fromEntry(e);
  final ref = linkedScan ? e.weldNo : row.label;
  if (repeated) {
    return ImportWeld(ref: ref, skip: ImportSkipReason.repeatedNumber);
  }
  return ImportWeld(
      journalRow: row,
      journalMaterial: e.material,
      sourceSchedule: linkedScan ? '' : null,
      ref: ref,
      jointType: e.jointType,
      odMm: parseJournalDimensionMm(e.od),
      headerOdMm: e.jointType == WeldJointType.branch
          ? parseJournalDimensionMm(e.headerOd) : null,
      skip: e.jointType == WeldJointType.branch && e.headerOd.trim().isNotEmpty &&
              parseJournalDimensionMm(e.headerOd) == null
          ? ImportSkipReason.badSize : null,
      wallMm: parseJournalDimensionMm(e.t),
      position: e.position,
      location: switch (e.shopField.trim().toUpperCase()) {
        WeldLocation.shop => ImportLocation.shop,
        WeldLocation.field => ImportLocation.field,
        _ => ImportLocation.unknown,
      },
    );
}

/// Spoina jeszcze niewykonana: bez daty spawania i bez stempla spawacza
/// (np. wpis zaplanowany z mapy spoin skanu).
bool isJournalWeldOpen(WeldEntry e) =>
    e.date.trim().isEmpty && e.stamps.isEmpty;

/// Zakres dziennika do importu.
class JournalImportFilter {
  /// Projekt (nazwa jak w dzienniku, przycięta; '' = wpisy bez projektu);
  /// null = wszystkie.
  final String? project;

  /// Pakiet testowy ('' = bez pakietu); null = wszystkie.
  final String? testPackage;

  /// Tylko spoiny niewykonane ([isJournalWeldOpen]).
  final bool onlyOpen;

  const JournalImportFilter({
    this.project,
    this.testPackage,
    this.onlyOpen = false,
  });
}

/// Nieusunięte wpisy dziennika w zakresie [f], w kolejności dziennika.
List<WeldEntry> journalEntriesForImport(
        Iterable<WeldEntry> entries, JournalImportFilter f) =>
    [
      for (final e in entries)
        if (!e.isDeleted &&
            (f.project == null || e.projectName.trim() == f.project) &&
            (f.testPackage == null || e.testPackage.trim() == f.testPackage) &&
            (!f.onlyOpen || isJournalWeldOpen(e)))
          e,
    ];

List<String> _distinctSorted(Iterable<String> values) {
  final set = values.toSet();
  final named = set.where((v) => v.isNotEmpty).toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return [...named, if (set.contains('')) ''];
}

/// Projekty nieusuniętych wpisów ('' — wpisy bez projektu — na końcu).
List<String> journalImportProjects(Iterable<WeldEntry> entries) =>
    _distinctSorted([
      for (final e in entries)
        if (!e.isDeleted) e.projectName.trim(),
    ]);

/// Pakiety testowe nieusuniętych wpisów projektu [project] (null = każdego);
/// '' — wpisy bez pakietu — na końcu.
List<String> journalImportPackages(Iterable<WeldEntry> entries,
        {String? project}) =>
    _distinctSorted([
      for (final e in entries)
        if (!e.isDeleted && (project == null || e.projectName.trim() == project))
          e.testPackage.trim(),
    ]);

/// Etykieta pozycji z dziennika: pakiet („TP-03"), inaczej projekt; pusta,
/// gdy żadnego nie ma.
String journalImportLabel(JournalImportFilter f) {
  final pkg = f.testPackage?.trim() ?? '';
  if (pkg.isNotEmpty) return pkg;
  return f.project?.trim() ?? '';
}
