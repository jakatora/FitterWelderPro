// Ściąga odbioru VT — lista kontrolna niezgodności spięta z dziennikiem spoin.
//
// Liczby limitów NIE są tu powtórzone. Każda pozycja liczbowa wskazuje
// wiersz tablicy 1 z `iso5817_table.dart` (EN ISO 5817:2014, ta sama treść
// co PN-EN ISO 5817:2014) i liczy go przez `iso5817_limits.dart`.
//
// Pozycje, których tablica 1 nie obejmuje liczbą, są orientacyjne
// ([VtRowKind.indicative]): widać je na liście, da się je odnotować, ale nie
// zmieniają werdyktu „zgodna / niezgodna” ani osiągniętego poziomu B/C/D.
//   • krzywizna — odchyłka kątowa, ISO 6520-1: 508; tablica 1 jej nie ma
//     (tolerancje kątowe są w specyfikacji, często ISO 13920 — tej liczby
//     tu nie podajemy);
//   • nierówne lico — brak osobnego limitu liczbowego; łagodne przejście
//     jest wymagane przy nadlewie (1.9 / 1.10) i podtopieniu (1.7).
//
// Zapis do dziennika używa istniejącego wpisu (numer W-001…): wynik VT
// (OK / NOK) i numer raportu `5817-B|C|D|poza-D`, a treść oceny ląduje
// w jednym bloku uwag. Drugi zapis tej samej oceny nic nie dopisuje.
// Numer już użyty w projekcie nie dostaje drugiej spoiny.
// NaN i Infinity nie przechodzą jako grubość ani jako pomiar.

import '../iso5817/iso5817_limits.dart';
import '../iso5817/iso5817_table.dart';
import '../weld_journal/weld_entry.dart';
import '../weld_journal/weld_ndt.dart';
import '../weld_journal/weld_numbering.dart';
import '../../utils/decimal_parse.dart';

/// Początek bloku oceny VT w uwagach spoiny.
const String kVtBlockStart = '[VT5817]';

/// Koniec bloku oceny VT w uwagach spoiny.
const String kVtBlockEnd = '[/VT5817]';

/// Co kontroler robi z pozycją listy.
enum VtRowKind {
  /// Wymiar w mm (albo „brak”).
  measured,

  /// Jest albo nie ma (pęknięcie).
  presence,

  /// Poza tablicą 1 — tylko odnotowanie, bez limitu.
  indicative,
}

/// Zaznaczenie pozycji liczbowej.
enum VtMark { unset, clear, found, notApplicable }

/// Dlaczego grubość nie wchodzi do oceny.
enum VtThicknessProblem { none, missing, notFinite, notPositive, belowScope }

/// Dlaczego pomiar nie wchodzi do oceny.
enum VtReadingProblem { none, missing, notFinite, negative }

enum VtRowStatus { notApplicable, indicative, incomplete, assessed }

enum VtVerdictKind { incomplete, conforming, nonConforming }

/// Jedno zaznaczenie na liście.
class VtReading {
  final VtMark mark;

  /// Surowa liczba z pola. NaN / Infinity zostają tu, a ocena je odrzuca.
  final double? measured;

  /// Niezgodność krótka (EN ISO 5817:2014, rozdz. 3.3 i 3.4).
  final bool isShort;

  /// Wiersz orientacyjny: kontroler coś zobaczył.
  final bool observed;

  const VtReading({
    this.mark = VtMark.unset,
    this.measured,
    this.isShort = false,
    this.observed = false,
  });
}

/// Jedna pozycja ściągi.
class VtRow {
  final String id;
  final VtRowKind kind;
  final String namePl;
  final String nameEn;
  final String hintPl;
  final String hintEn;
  final String indicativePl;
  final String indicativeEn;

  /// „Nie dotyczy” — tylko brak przetopu spoiny jednostronnej (poz. 1.6).
  final bool allowsNotApplicable;

  const VtRow({
    required this.id,
    required this.kind,
    required this.namePl,
    required this.nameEn,
    this.hintPl = '',
    this.hintEn = '',
    this.indicativePl = '',
    this.indicativeEn = '',
    this.allowsNotApplicable = false,
  });

  /// Pozycje tablicy 1, które ten wiersz ocenia. Puste = nie dotyczy
  /// tego rodzaju spoiny (albo wiersz jest orientacyjny).
  List<String> itemIds(Iso5817WeldKind kind, {required bool circumferential}) {
    switch (id) {
      case 'cracks':
        return const ['1.1', '1.2'];
      case 'undercut':
        return const ['1.7'];
      case 'lackOfPenetration':
        return kind == Iso5817WeldKind.butt ? const ['1.6'] : const [];
      case 'excess':
        return kind == Iso5817WeldKind.butt ? const ['1.9'] : const ['1.10'];
      case 'porosity':
        return kind == Iso5817WeldKind.butt
            ? const ['1.3-butt']
            : const ['1.3-fillet'];
      case 'misalignment':
        if (kind != Iso5817WeldKind.butt) return const [];
        return [circumferential ? '3.1-5072' : '3.1-5071'];
      default:
        return const [];
    }
  }

  bool appliesTo(Iso5817WeldKind kind) =>
      this.kind == VtRowKind.indicative ||
      itemIds(kind, circumferential: true).isNotEmpty;
}

/// Kolejność na ściądze — to, o co pyta kontroler VT przy spoinie.
const List<VtRow> kVtRows = [
  VtRow(
    id: 'cracks',
    kind: VtRowKind.presence,
    namePl: 'Pęknięcia',
    nameEn: 'Cracks',
    hintPl: 'Poz. 1.1 (100) i pęknięcie w kraterze 1.2 (104). '
        'Na B, C i D niedopuszczalne.',
    hintEn: 'Items 1.1 (100) and crater crack 1.2 (104). '
        'Not permitted at B, C or D.',
  ),
  VtRow(
    id: 'undercut',
    kind: VtRowKind.measured,
    namePl: 'Podtopienia',
    nameEn: 'Undercut',
    hintPl: 'Poz. 1.7 (5011, 5012). Głębokość h. Wymagane łagodne przejście.',
    hintEn: 'Item 1.7 (5011, 5012). Depth h. A smooth transition is required.',
  ),
  VtRow(
    id: 'lackOfPenetration',
    kind: VtRowKind.measured,
    namePl: 'Brak przetopu',
    nameEn: 'Incomplete root penetration',
    hintPl: 'Poz. 1.6 (4021), tylko spoina czołowa jednostronna. '
        'Wysokość braku przetopu.',
    hintEn: 'Item 1.6 (4021), single-side butt welds only. '
        'Height of the unpenetrated root.',
    allowsNotApplicable: true,
  ),
  VtRow(
    id: 'excess',
    kind: VtRowKind.measured,
    namePl: 'Nadlew',
    nameEn: 'Excess weld metal',
    hintPl: 'Czołowa: poz. 1.9 (502), wysokość nadlewu. '
        'Pachwinowa: poz. 1.10 (503), wypukłość lica. Potrzebna szerokość lica b.',
    hintEn: 'Butt: item 1.9 (502), cap height. '
        'Fillet: item 1.10 (503), face convexity. Face width b is required.',
  ),
  VtRow(
    id: 'porosity',
    kind: VtRowKind.measured,
    namePl: 'Porowatość',
    nameEn: 'Porosity',
    hintPl: 'Poz. 1.3 (2017), największy wymiar pora powierzchniowego. '
        'Czołowa: od s = t. Pachwinowa: od grubości a. '
        'Porowatość wewnętrzna (RT/UT) nie jest tu oceniana.',
    hintEn: 'Item 1.3 (2017), largest surface pore. '
        'Butt: from s = t. Fillet: from throat a. '
        'Internal porosity (RT/UT) is not assessed here.',
  ),
  VtRow(
    id: 'misalignment',
    kind: VtRowKind.measured,
    namePl: 'Przesunięcie liniowe',
    nameEn: 'Linear misalignment',
    hintPl: 'Poz. 3.1. Obwodowa rury: 5072. Blacha i spoina wzdłużna: 5071. '
        't — grubość cieńszego elementu.',
    hintEn: 'Item 3.1. Circumferential pipe weld: 5072. '
        'Plate and longitudinal weld: 5071. t is the smaller thickness.',
  ),
  VtRow(
    id: 'angular',
    kind: VtRowKind.indicative,
    namePl: 'Krzywizna',
    nameEn: 'Angular misalignment',
    indicativePl: 'Orientacyjne. PN-EN ISO 5817:2014, tablica 1 nie podaje '
        'limitu odchyłki kątowej (ISO 6520-1: 508). Klasę bierze się ze '
        'specyfikacji (często ISO 13920) — tej liczby tu nie ma i nie wchodzi '
        'do werdyktu zgodna/niezgodna.',
    indicativeEn: 'Indicative. EN ISO 5817:2014 Table 1 gives no limit for '
        'angular misalignment (ISO 6520-1: 508). The class comes from the '
        'specification (often ISO 13920) — that number is not here and does '
        'not change the conforms / does not conform verdict.',
  ),
  VtRow(
    id: 'unevenFace',
    kind: VtRowKind.indicative,
    namePl: 'Nierówne lico',
    nameEn: 'Uneven weld face',
    indicativePl: 'Orientacyjne. Tablica 1 nie podaje osobnego limitu '
        'liczbowego nierównego lica. Łagodne przejście jest wymagane przy '
        'nadlewie (1.9 / 1.10) i podtopieniu (1.7). Obserwacja nie zmienia '
        'werdyktu.',
    indicativeEn: 'Indicative. Table 1 has no separate numeric limit for an '
        'uneven face. A smooth transition is required for excess weld metal '
        '(1.9 / 1.10) and undercut (1.7). Noting it does not change the verdict.',
  ),
];

VtRow vtRowById(String id) => kVtRows.firstWhere((r) => r.id == id);

List<VtRow> vtRowsFor(Iso5817WeldKind kind) => [
      for (final row in kVtRows)
        if (row.appliesTo(kind)) row
    ];

/// Grubość, która może wejść do wzoru: skończona i > 0. Inaczej null.
double? vtFinitePositive(double? v) {
  if (v == null || !v.isFinite || v <= 0) return null;
  return v;
}

/// Pomiar w mm. NaN, ±Infinity i liczba ujemna odpadają. Zero zostaje.
double? vtFiniteMeasurement(double? v) {
  if (v == null || !v.isFinite || v < 0) return null;
  return v;
}

VtThicknessProblem vtThicknessProblem(double? t) {
  if (t == null) return VtThicknessProblem.missing;
  if (!t.isFinite) return VtThicknessProblem.notFinite;
  if (t <= 0) return VtThicknessProblem.notPositive;
  if (t < kIso5817MinThicknessMm) return VtThicknessProblem.belowScope;
  return VtThicknessProblem.none;
}

VtReadingProblem vtMeasurementProblem(double? raw) {
  if (raw == null) return VtReadingProblem.missing;
  if (!raw.isFinite) return VtReadingProblem.notFinite;
  if (raw < 0) return VtReadingProblem.negative;
  return VtReadingProblem.none;
}

/// Tekst grubości do pustego pola dziennika. Null dla NaN, Infinity i ≤ 0.
String? formatVtMm(double v) {
  if (!v.isFinite || v <= 0) return null;
  final s = v.toStringAsFixed(2);
  if (s == 'NaN' || s == 'Infinity' || s == '-Infinity') return null;
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}

class VtChecklistInput {
  final double? t;
  final double? faceWidth;
  final double? throat;
  final Iso5817Level required;
  final Iso5817WeldKind kind;
  final bool circumferential;
  final Map<String, VtReading> readings;

  const VtChecklistInput({
    this.t,
    this.faceWidth,
    this.throat,
    this.required = Iso5817Level.c,
    this.kind = Iso5817WeldKind.butt,
    this.circumferential = true,
    this.readings = const {},
  });

  VtReading readingOf(String id) => readings[id] ?? const VtReading();
}

class VtRowResult {
  final VtRow row;
  final VtRowStatus status;
  final VtMark mark;
  final Iso5817Item? item;
  final Map<Iso5817Level, Iso5817Limit> limits;
  final Iso5817Assessment? assessment;
  final Iso5817Level? achieved;
  final VtReadingProblem readingProblem;
  final bool indicativeObserved;

  const VtRowResult({
    required this.row,
    required this.status,
    required this.mark,
    required this.limits,
    this.item,
    this.assessment,
    this.achieved,
    this.readingProblem = VtReadingProblem.none,
    this.indicativeObserved = false,
  });

  bool get asksShort =>
      mark == VtMark.found &&
      limits.values.any((l) => l.shortOnly) &&
      readingProblem == VtReadingProblem.none;
}

class VtVerdict {
  final VtChecklistInput input;
  final VtThicknessProblem thicknessProblem;
  final List<VtRowResult> rows;
  final VtVerdictKind kind;
  final Iso5817Level? achieved;

  const VtVerdict({
    required this.input,
    required this.thicknessProblem,
    required this.rows,
    required this.kind,
    required this.achieved,
  });

  bool get canSave => kind != VtVerdictKind.incomplete;
  bool get conforming => kind == VtVerdictKind.conforming;

  VtRowResult row(String id) => rows.firstWhere((r) => r.row.id == id);

  List<VtRow> get indicativeObserved => [
        for (final r in rows)
          if (r.indicativeObserved) r.row,
      ];
}

VtVerdict evaluateVtChecklist(VtChecklistInput input) {
  final thickness = vtThicknessProblem(input.t);
  final rows = [
    for (final row in kVtRows) _evalRow(row, input, thickness),
  ];
  var incomplete = thickness != VtThicknessProblem.none;
  var anyFail = false;
  var saw = false;
  Iso5817Level? loosest;
  for (final r in rows) {
    if (r.status == VtRowStatus.incomplete) incomplete = true;
    if (r.status != VtRowStatus.assessed) continue;
    saw = true;
    final level = r.achieved;
    if (level == null) {
      anyFail = true;
    } else if (loosest == null || level.strictness > loosest.strictness) {
      loosest = level;
    }
  }
  VtVerdictKind kind;
  Iso5817Level? achieved;
  if (incomplete || !saw) {
    kind = VtVerdictKind.incomplete;
    achieved = null;
  } else if (anyFail) {
    kind = VtVerdictKind.nonConforming;
    achieved = null;
  } else {
    achieved = loosest;
    kind = loosest!.strictness <= input.required.strictness
        ? VtVerdictKind.conforming
        : VtVerdictKind.nonConforming;
  }
  return VtVerdict(
    input: input,
    thicknessProblem: thickness,
    rows: rows,
    kind: kind,
    achieved: achieved,
  );
}

VtRowResult _evalRow(
    VtRow row, VtChecklistInput input, VtThicknessProblem thickness) {
  if (row.kind == VtRowKind.indicative) {
    final observed = input.readingOf(row.id).observed;
    return VtRowResult(
      row: row,
      status: VtRowStatus.indicative,
      mark: VtMark.unset,
      limits: const {},
      indicativeObserved: observed,
    );
  }
  final ids = row.itemIds(input.kind, circumferential: input.circumferential);
  if (ids.isEmpty) {
    return VtRowResult(
      row: row,
      status: VtRowStatus.notApplicable,
      mark: VtMark.unset,
      limits: const {},
    );
  }
  final items = [
    _mustItem(ids.first),
    for (final id in ids.skip(1)) _mustItem(id)
  ];
  final limits = iso5817Limits(items.first, _isoInput(input));
  final reading = input.readingOf(row.id);
  if (reading.mark == VtMark.notApplicable) {
    if (!row.allowsNotApplicable) {
      return VtRowResult(
        row: row,
        status: VtRowStatus.incomplete,
        mark: VtMark.unset,
        item: items.first,
        limits: limits,
      );
    }
    return VtRowResult(
      row: row,
      status: VtRowStatus.notApplicable,
      mark: VtMark.notApplicable,
      item: items.first,
      limits: limits,
    );
  }
  if (thickness != VtThicknessProblem.none || reading.mark == VtMark.unset) {
    return VtRowResult(
      row: row,
      status: VtRowStatus.incomplete,
      mark: reading.mark,
      item: items.first,
      limits: limits,
    );
  }
  if (reading.mark == VtMark.clear ||
      (row.kind == VtRowKind.measured &&
          vtMeasurementProblem(reading.measured) == VtReadingProblem.none &&
          reading.measured == 0)) {
    return VtRowResult(
      row: row,
      status: VtRowStatus.assessed,
      mark: reading.mark == VtMark.clear ? VtMark.clear : VtMark.found,
      item: items.first,
      limits: limits,
      achieved: Iso5817Level.b,
    );
  }
  if (row.kind == VtRowKind.measured) {
    final problem = vtMeasurementProblem(reading.measured);
    if (problem != VtReadingProblem.none) {
      return VtRowResult(
        row: row,
        status: VtRowStatus.incomplete,
        mark: VtMark.found,
        item: items.first,
        limits: limits,
        readingProblem: problem,
      );
    }
  }

  final measured = row.kind == VtRowKind.presence
      ? null
      : vtFiniteMeasurement(reading.measured);
  Iso5817Assessment? worst;
  var rowIncomplete = false;
  var anyFail = false;
  Iso5817Level? loosest;
  for (final item in items) {
    final assessment = assessIso5817(
      item: item,
      required: input.required,
      input: _isoInput(input),
      measured: measured,
      isShort: reading.isShort,
    );
    worst = worst == null ? assessment : _worse(worst, assessment);
    if (assessment.outcome == Iso5817Outcome.incomplete ||
        assessment.outcome == Iso5817Outcome.conditional) {
      rowIncomplete = true;
      continue;
    }
    final level = assessment.strictestMet;
    if (level == null) {
      anyFail = true;
    } else if (loosest == null || level.strictness > loosest.strictness) {
      loosest = level;
    }
  }
  if (rowIncomplete) {
    return VtRowResult(
      row: row,
      status: VtRowStatus.incomplete,
      mark: reading.mark,
      item: items.first,
      limits: limits,
      assessment: worst,
      readingProblem: _dimensionProblem(input, worst),
    );
  }
  return VtRowResult(
    row: row,
    status: VtRowStatus.assessed,
    mark: reading.mark,
    item: items.first,
    limits: limits,
    assessment: worst,
    achieved: anyFail ? null : loosest,
  );
}

VtReadingProblem _dimensionProblem(
    VtChecklistInput input, Iso5817Assessment? a) {
  final missing = a?.requiredLimit.missingDim;
  if (missing == Iso5817Dim.b &&
      input.faceWidth != null &&
      !input.faceWidth!.isFinite) {
    return VtReadingProblem.notFinite;
  }
  if (missing == Iso5817Dim.a &&
      input.throat != null &&
      !input.throat!.isFinite) {
    return VtReadingProblem.notFinite;
  }
  return VtReadingProblem.none;
}

Iso5817Input _isoInput(VtChecklistInput input) => Iso5817Input(
      t: vtFinitePositive(input.t),
      b: input.faceWidth != null && !input.faceWidth!.isFinite
          ? null
          : vtFinitePositive(input.faceWidth),
      a: input.throat != null && !input.throat!.isFinite
          ? null
          : vtFinitePositive(input.throat),
    );

Iso5817Item _mustItem(String id) {
  final item = iso5817ItemById(id);
  if (item == null) {
    throw StateError('Brak pozycji EN ISO 5817: $id');
  }
  return item;
}

Iso5817Assessment _worse(Iso5817Assessment a, Iso5817Assessment b) {
  int rank(Iso5817Outcome o) => switch (o) {
        Iso5817Outcome.fail => 4,
        Iso5817Outcome.below => 3,
        Iso5817Outcome.conditional || Iso5817Outcome.incomplete => 2,
        Iso5817Outcome.pass => 1,
      };
  final byRank = rank(b.outcome).compareTo(rank(a.outcome));
  if (byRank != 0) return byRank > 0 ? b : a;
  final as = a.strictestMet?.strictness ?? 99;
  final bs = b.strictestMet?.strictness ?? 99;
  return bs >= as ? b : a;
}

String _tr(bool en, String pl, String enText) => en ? enText : pl;

String vtHeadline(VtVerdict v, {required bool en}) {
  switch (v.thicknessProblem) {
    case VtThicknessProblem.notFinite:
      return _tr(en, 'Grubość nie jest skończoną liczbą — brak oceny',
          'Thickness is not a finite number — no assessment');
    case VtThicknessProblem.notPositive:
      return _tr(en, 'Podaj grubość t większą od 0',
          'Enter a thickness t greater than 0');
    case VtThicknessProblem.missing:
      return _tr(en, 'Podaj grubość t', 'Enter thickness t');
    case VtThicknessProblem.belowScope:
      return _tr(en, 't < 0,5 mm — poza zakresem PN-EN ISO 5817',
          't < 0.5 mm — outside the scope of PN-EN ISO 5817');
    case VtThicknessProblem.none:
      break;
  }
  if (v.kind == VtVerdictKind.incomplete) {
    return _tr(en, 'Uzupełnij listę — brak pozycji nie jest zgodnością',
        'Complete the checklist — a missing item is not a pass');
  }
  final req = v.input.required.letter;
  if (v.conforming) {
    final ach = v.achieved!;
    if (ach == v.input.required) {
      return _tr(en, 'Zgodna z poziomem $req', 'Conforms to level $req');
    }
    return _tr(en, 'Zgodna z poziomem $req · osiągnięty ${ach.letter}',
        'Conforms to level $req · meets ${ach.letter}');
  }
  if (v.achieved == null) {
    return _tr(en, 'Niezgodna · poza poziomem D',
        'Does not conform · outside level D');
  }
  return _tr(
      en,
      'Niezgodna z poziomem $req · osiąga tylko ${v.achieved!.letter}',
      'Does not conform to level $req · meets only ${v.achieved!.letter}');
}

String vtIndicativeSubline(VtVerdict v, {required bool en}) {
  final rows = v.indicativeObserved;
  if (rows.isEmpty) return '';
  final names = rows.map((r) => en ? r.nameEn : r.namePl).join(', ');
  return _tr(en, 'Orientacyjne, poza werdyktem: $names',
      'Indicative, outside the verdict: $names');
}

String vtRowNote(VtRowResult r, {required bool en}) {
  if (r.row.kind == VtRowKind.indicative) {
    return en ? r.row.indicativeEn : r.row.indicativePl;
  }
  if (r.mark == VtMark.notApplicable) {
    return _tr(en, 'Nie dotyczy (nie jest spoiną czołową jednostronną)',
        'Not applicable (not a single-side butt weld)');
  }
  if (r.readingProblem == VtReadingProblem.notFinite) {
    return _tr(en, 'Wartość nie jest skończoną liczbą',
        'The value is not a finite number');
  }
  if (r.readingProblem == VtReadingProblem.negative) {
    return _tr(
        en, 'Pomiar nie może być ujemny', 'The measurement cannot be negative');
  }
  if (r.status == VtRowStatus.incomplete) {
    final a = r.assessment;
    if (a != null &&
        a.outcome == Iso5817Outcome.incomplete &&
        r.readingProblem == VtReadingProblem.none) {
      return iso5817Headline(a, en: en);
    }
    if (r.mark == VtMark.unset) {
      return _tr(en, 'Oznacz brak albo wpisz pomiar',
          'Mark absent or enter the measurement');
    }
    return _tr(en, 'Wpisz pomiar', 'Enter the measurement');
  }
  if (r.mark == VtMark.clear ||
      (r.assessment == null && r.achieved == Iso5817Level.b)) {
    return _tr(
        en, 'Brak niezgodności — mieści się w B', 'No imperfection — meets B');
  }
  final a = r.assessment;
  if (a != null) return iso5817Headline(a, en: en);
  if (r.achieved == null) {
    return _tr(en, 'Niedopuszczalne na każdym poziomie (B, C, D)',
        'Not permitted at any level (B, C, D)');
  }
  return _tr(
      en, 'Osiągnięty ${r.achieved!.letter}', 'Meets ${r.achieved!.letter}');
}

String _rowLine(VtRowResult r, {required bool en}) {
  final name = en ? r.row.nameEn : r.row.namePl;
  if (r.row.kind == VtRowKind.indicative) {
    final seen = r.indicativeObserved
        ? _tr(en, 'zaobserwowano', 'observed')
        : _tr(en, 'nie', 'no');
    return '$name: $seen · ${_tr(en, 'orientacyjne, poza werdyktem', 'indicative, outside the verdict')}';
  }
  if (r.mark == VtMark.notApplicable) {
    return '$name: ${vtRowNote(r, en: en)}';
  }
  if (r.assessment == null && r.achieved == Iso5817Level.b) {
    return '$name: ${_tr(en, 'brak', 'none')}';
  }
  if (r.row.kind == VtRowKind.presence) {
    return '$name: ${_tr(en, 'stwierdzono', 'found')} · ${vtRowNote(r, en: en)}';
  }
  final measured = r.assessment?.measured;
  final value = measured == null ? '—' : '${iso5817Num(measured, en: en)} mm';
  final length = r.asksShort
      ? (r.assessment?.isShort ?? false)
          ? _tr(en, ' · krótka', ' · short')
          : _tr(en, ' · długa', ' · long')
      : '';
  final level =
      r.achieved == null ? _tr(en, 'poza D', 'outside D') : r.achieved!.letter;
  return '$name: $value$length · $level';
}

String _contextLine(VtVerdict v, {required bool en, required String date}) {
  final kind = v.input.kind == Iso5817WeldKind.fillet
      ? _tr(en, 'pachwinowa', 'fillet')
      : _tr(en, 'czołowa', 'butt');
  final align = v.input.kind == Iso5817WeldKind.fillet
      ? ''
      : v.input.circumferential
          ? _tr(en, ' · obwodowa', ' · circumferential')
          : _tr(en, ' · wzdłużna', ' · longitudinal');
  final t = v.input.t;
  final tText = t != null && t.isFinite ? iso5817Num(t, en: en) : '—';
  return 't = $tText mm · $kind$align · $date';
}

/// Blok do uwag spoiny. Jeden na wpis — drugi zapis podmienia, nie dokleja.
String vtJournalBlock(VtVerdict v, {required bool en, required String date}) {
  final lines = <String>[
    kVtBlockStart,
    'VT $kIso5817Edition',
    vtHeadline(v, en: en),
    _contextLine(v, en: en, date: date),
  ];
  final extra = vtIndicativeSubline(v, en: en);
  if (extra.isNotEmpty) lines.add(extra);
  for (final r in v.rows) {
    if (r.status == VtRowStatus.notApplicable &&
        r.mark != VtMark.notApplicable) {
      continue;
    }
    if (!v.canSave && r.status == VtRowStatus.incomplete) continue;
    lines.add(_rowLine(r, en: en));
  }
  lines.add(kVtBlockEnd);
  return lines.join('\n');
}

String replaceVtBlock(String notes, String block) {
  final pattern = RegExp(
    '${RegExp.escape(kVtBlockStart)}[\\s\\S]*?${RegExp.escape(kVtBlockEnd)}',
  );
  if (pattern.hasMatch(notes)) {
    return notes.replaceFirst(pattern, block).trim();
  }
  final trimmed = notes.trim();
  if (trimmed.isEmpty) return block;
  return '$trimmed\n$block';
}

final RegExp _vtReportNo = RegExp(r'^5817-(B|C|D|poza-D)$');
final RegExp _vtDate = RegExp(r'^\d{4}-\d{2}-\d{2}$');

String vtReportNo(VtVerdict v) => '5817-${v.achieved?.letter ?? 'poza-D'}';

/// Wynik zapisu oceny na istniejącym wpisie.
class VtJournalWrite {
  final WeldEntry entry;
  final bool duplicate;
  final bool rejected;

  const VtJournalWrite(this.entry,
      {this.duplicate = false, this.rejected = false});
}

/// Nakłada ocenę na wpis. Nie rusza innych badań NDT, numeru spoiny ani
/// już wpisanej grubości i rodzaju złącza. Ta sama ocena drugi raz jest
/// [VtJournalWrite.duplicate] — nic się nie zmienia.
VtJournalWrite applyVtAssessment(
  WeldEntry entry,
  VtVerdict verdict, {
  required String date,
  required bool en,
}) {
  final t = verdict.input.t;
  if (!verdict.canSave || t == null || !_vtDate.hasMatch(date)) {
    return VtJournalWrite(entry, rejected: true);
  }
  final block = vtJournalBlock(verdict, en: en, date: date);
  final previous = entry.ndtOf(NdtMethod.vt);
  final ours = vtReportNo(verdict);
  final report = previous.reportNo.trim();
  final nextVt = WeldNdt(
    scope: previous.scope.isEmpty ? NdtScope.selected : previous.scope,
    result: verdict.conforming ? NdtResult.ok : NdtResult.nok,
    reportNo: report.isEmpty || _vtReportNo.hasMatch(report) ? ours : report,
    date: date,
  );
  final thickness = formatVtMm(t);
  final keepT = _usableThickness(entry.t) ? entry.t : (thickness ?? entry.t);
  final keepJoint = entry.jointType.trim().isNotEmpty
      ? entry.jointType
      : (verdict.input.kind == Iso5817WeldKind.fillet
          ? WeldJointType.fillet
          : WeldJointType.butt);
  final next = entry.copyWith(
    notes: replaceVtBlock(entry.notes, block),
    t: keepT,
    jointType: keepJoint,
    ndt: {...entry.ndt, NdtMethod.vt: nextVt},
  );
  if (_sameVt(entry, next)) {
    return VtJournalWrite(entry, duplicate: true);
  }
  return VtJournalWrite(next);
}

bool _usableThickness(String raw) {
  final v = parseDecimal(raw);
  return v != null && v.isFinite && v > 0;
}

bool _sameVt(WeldEntry a, WeldEntry b) =>
    a.notes == b.notes &&
    a.t == b.t &&
    a.jointType == b.jointType &&
    a.ndtOf(NdtMethod.vt) == b.ndtOf(NdtMethod.vt);

/// Plan nowej spoiny. Numer pusty → następny wolny w projekcie (W-001, gdy
/// projekt nie ma jeszcze spoin). Numer już żyjący w projekcie jest odrzucony.
class VtNewWeldPlan {
  final WeldEntry? entry;
  final String weldNo;
  final bool duplicateNumber;
  final bool rejected;

  const VtNewWeldPlan({
    this.entry,
    this.weldNo = '',
    this.duplicateNumber = false,
    this.rejected = false,
  });
}

VtNewWeldPlan planVtWeld({
  required List<WeldEntry> existing,
  required String projectName,
  required String id,
  required VtVerdict verdict,
  required String date,
  required bool en,
  String? weldNo,
}) {
  final project = projectName.trim();
  final t = verdict.input.t;
  if (!verdict.canSave ||
      t == null ||
      !_vtDate.hasMatch(date) ||
      project.isEmpty ||
      id.trim().isEmpty ||
      formatVtMm(t) == null) {
    return const VtNewWeldPlan(rejected: true);
  }
  final typed = weldNo?.trim() ?? '';
  final no =
      typed.isEmpty ? suggestNextWeldNo(existing, projectName: project) : typed;
  final draft = WeldEntry(
    id: id.trim(),
    weldNo: no,
    projectName: project,
    pipeName: '',
    material: '',
    od: '',
    t: '',
    method: '',
    welder: '',
    date: date,
    notes: '',
    status: WeldStatus.pending,
  );
  if (findDuplicateWeldNos(existing, draft).isNotEmpty) {
    return VtNewWeldPlan(weldNo: no, duplicateNumber: true);
  }
  final applied = applyVtAssessment(draft, verdict, date: date, en: en);
  if (applied.rejected || applied.entry.weldNo != no) {
    return VtNewWeldPlan(weldNo: no, rejected: true);
  }
  return VtNewWeldPlan(entry: applied.entry, weldNo: no);
}
