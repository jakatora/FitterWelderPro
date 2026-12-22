// Ściąga VT: limity z tablicy EN ISO 5817:2014, werdykt B/C/D,
// odrzucenie NaN/Infinity i ochrona wpisu dziennika przed duplikatem.

import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/domain/iso5817/iso5817_limits.dart';
import 'package:cut_list_app/domain/iso5817/iso5817_table.dart';
import 'package:cut_list_app/domain/vt_acceptance/vt_checklist.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/domain/weld_journal/weld_ndt.dart';

import '../../support/weld_fixtures.dart';

const _date = '2026-12-21';

VtReading _found(double value, {bool isShort = false}) =>
    VtReading(mark: VtMark.found, measured: value, isShort: isShort);

VtChecklistInput _input({
  double? t = 10,
  double? faceWidth,
  double? throat,
  Iso5817Level required = Iso5817Level.c,
  Iso5817WeldKind kind = Iso5817WeldKind.butt,
  bool circumferential = true,
  Map<String, VtReading> rows = const {},
  bool fillClear = true,
}) {
  final readings = <String, VtReading>{};
  if (fillClear) {
    for (final row in kVtRows) {
      if (row.kind == VtRowKind.indicative) continue;
      readings[row.id] = const VtReading(mark: VtMark.clear);
    }
  }
  readings.addAll(rows);
  return VtChecklistInput(
    t: t,
    faceWidth: faceWidth,
    throat: throat,
    required: required,
    kind: kind,
    circumferential: circumferential,
    readings: readings,
  );
}

VtVerdict _eval({
  double? t = 10,
  double? faceWidth,
  double? throat,
  Iso5817Level required = Iso5817Level.c,
  Iso5817WeldKind kind = Iso5817WeldKind.butt,
  bool circumferential = true,
  Map<String, VtReading> rows = const {},
  bool fillClear = true,
}) =>
    evaluateVtChecklist(_input(
      t: t,
      faceWidth: faceWidth,
      throat: throat,
      required: required,
      kind: kind,
      circumferential: circumferential,
      rows: rows,
      fillClear: fillClear,
    ));

void main() {
  group('limity z tablicy, bez drugiej kopii liczb', () {
    test('podtopienie t = 10 mm pokazuje te same B/C/D co poz. 1.7', () {
      final v = _eval();
      final row = v.row('undercut');
      expect(row.item!.id, '1.7');
      final input = const Iso5817Input(t: 10);
      for (final level in Iso5817Level.values) {
        final fromTable = iso5817Limit(row.item!, level, input);
        expect(row.limits[level]!.value, fromTable.value, reason: level.letter);
        expect(row.limits[level]!.status, fromTable.status);
      }
      expect(iso5817LimitValueText(row.limits[Iso5817Level.b]!, en: false),
          '≤ 0,5 mm');
      expect(iso5817LimitValueText(row.limits[Iso5817Level.d]!, en: false),
          '≤ 1 mm');
    });

    test('pęknięcia oceniają 1.1 i 1.2, obie niedopuszczalne', () {
      final ids = vtRowById('cracks')
          .itemIds(Iso5817WeldKind.butt, circumferential: true);
      expect(ids, ['1.1', '1.2']);
      for (final id in ids) {
        for (final level in Iso5817Level.values) {
          expect(
            iso5817Limit(iso5817ItemById(id)!, level, const Iso5817Input(t: 8))
                .status,
            Iso5817LimitStatus.notPermitted,
          );
        }
      }
    });

    test('nadlew czołowy to 1.9, pachwinowy to wypukłość 1.10', () {
      expect(_eval().row('excess').item!.id, '1.9');
      expect(
          _eval(kind: Iso5817WeldKind.fillet).row('excess').item!.id, '1.10');
    });

    test('por to por powierzchniowy 1.3, nie porowatość wewnętrzna', () {
      expect(_eval().row('porosity').item!.id, '1.3-butt');
      expect(_eval(kind: Iso5817WeldKind.fillet).row('porosity').item!.id,
          '1.3-fillet');
    });

    test('przesunięcie: obwodowa 5072, wzdłużna 5071', () {
      expect(_eval().row('misalignment').item!.id, '3.1-5072');
      expect(_eval(circumferential: false).row('misalignment').item!.id,
          '3.1-5071');
    });
  });

  group('werdykt', () {
    test('brak niezgodności przy wymaganym C osiąga B i jest zgodny', () {
      final v = _eval();
      expect(v.kind, VtVerdictKind.conforming);
      expect(v.achieved, Iso5817Level.b);
      expect(vtHeadline(v, en: false), 'Zgodna z poziomem C · osiągnięty B');
      expect(vtHeadline(v, en: true), 'Conforms to level C · meets B');
    });

    test('podtopienie 0,4 mm przy t 10 mieści się w B', () {
      final v = _eval(rows: {'undercut': _found(0.4)});
      expect(v.conforming, isTrue);
      expect(v.achieved, Iso5817Level.b);
    });

    test('podtopienie 0,8 mm przy t 10 osiąga tylko D', () {
      final v = _eval(rows: {'undercut': _found(0.8)});
      expect(v.kind, VtVerdictKind.nonConforming);
      expect(v.achieved, Iso5817Level.d);
      expect(
          vtHeadline(v, en: false), 'Niezgodna z poziomem C · osiąga tylko D');
    });

    test('podtopienie 1,2 mm jest poza D', () {
      final v = _eval(rows: {'undercut': _found(1.2)});
      expect(v.conforming, isFalse);
      expect(v.achieved, isNull);
      expect(vtHeadline(v, en: false), 'Niezgodna · poza poziomem D');
    });

    test('pęknięcie wyklucza każdy poziom', () {
      final v = _eval(rows: {
        'cracks': const VtReading(mark: VtMark.found),
      });
      expect(v.row('cracks').achieved, isNull);
      expect(v.kind, VtVerdictKind.nonConforming);
      expect(v.canSave, isTrue);
    });

    test('t = 2 mm: podtopienie 0,15 mm długie odpada, krótkie mieści się w C',
        () {
      final long = _eval(t: 2, rows: {'undercut': _found(0.15)});
      expect(long.row('undercut').achieved, isNull);
      expect(long.kind, VtVerdictKind.nonConforming);

      final short =
          _eval(t: 2, rows: {'undercut': _found(0.15, isShort: true)});
      expect(short.row('undercut').achieved, Iso5817Level.c);
      expect(short.conforming, isTrue);
      expect(vtHeadline(short, en: false), 'Zgodna z poziomem C');
    });

    test('przesunięcie 2,5 mm: obwodowa mieści się w C, wzdłużna tylko w D',
        () {
      final circ = _eval(rows: {'misalignment': _found(2.5)});
      expect(circ.row('misalignment').item!.id, '3.1-5072');
      expect(circ.achieved, Iso5817Level.c);
      expect(circ.conforming, isTrue);

      final long =
          _eval(circumferential: false, rows: {'misalignment': _found(2.5)});
      expect(long.row('misalignment').achieved, Iso5817Level.d);
      expect(long.conforming, isFalse);
    });

    test('brak przetopu 1 mm (krótki) przy C jest niezgodny, N/d go pomija',
        () {
      final found =
          _eval(rows: {'lackOfPenetration': _found(1, isShort: true)});
      expect(found.achieved, Iso5817Level.d);
      expect(found.conforming, isFalse);

      final na = _eval(rows: {
        'lackOfPenetration': const VtReading(mark: VtMark.notApplicable),
      });
      expect(na.row('lackOfPenetration').status, VtRowStatus.notApplicable);
      expect(na.conforming, isTrue);
      expect(na.achieved, Iso5817Level.b);
    });

    test('nadlew bez szerokości lica nie jest zgodnością', () {
      final v = _eval(rows: {'excess': _found(2)});
      expect(v.row('excess').status, VtRowStatus.incomplete);
      expect(v.canSave, isFalse);
      expect(vtRowNote(v.row('excess'), en: false), contains('szerokość lica'));
    });

    test('nadlew 2 mm przy b = 12 mm i t 10 mieści się w B', () {
      // B: 1 + 0,1·12 = 2,2 → 2,2 mm.
      final v = _eval(faceWidth: 12, rows: {'excess': _found(2)});
      expect(v.row('excess').achieved, Iso5817Level.b);
      expect(v.conforming, isTrue);
    });

    test('pachwina nie pyta o brak przetopu ani przesunięcie', () {
      final v = _eval(kind: Iso5817WeldKind.fillet, throat: 5);
      expect(v.row('lackOfPenetration').status, VtRowStatus.notApplicable);
      expect(v.row('misalignment').status, VtRowStatus.notApplicable);
      expect(vtRowsFor(Iso5817WeldKind.fillet).map((r) => r.id),
          isNot(contains('lackOfPenetration')));
    });

    test('por 0,5 mm na pachwinie a = 5 mm mieści się w C, bez a — nie', () {
      final missing =
          _eval(kind: Iso5817WeldKind.fillet, rows: {'porosity': _found(0.5)});
      expect(missing.canSave, isFalse);

      final v = _eval(
          kind: Iso5817WeldKind.fillet,
          throat: 5,
          rows: {'porosity': _found(0.5)});
      expect(v.row('porosity').achieved, Iso5817Level.c);
      expect(v.conforming, isTrue);
    });

    test('krzywizna i nierówne lico nie zmieniają werdyktu', () {
      final plain = _eval();
      final noted = _eval(rows: {
        'angular': const VtReading(observed: true),
        'unevenFace': const VtReading(observed: true),
      });
      expect(noted.conforming, plain.conforming);
      expect(noted.achieved, plain.achieved);
      expect(
          noted.indicativeObserved.map((r) => r.id), ['angular', 'unevenFace']);
      expect(vtIndicativeSubline(noted, en: false),
          'Orientacyjne, poza werdyktem: Krzywizna, Nierówne lico');
      expect(vtRowNote(noted.row('angular'), en: false), contains('508'));
      expect(vtRowNote(noted.row('unevenFace'), en: false),
          contains('nie podaje osobnego limitu'));
      expect(noted.row('angular').limits, isEmpty);
    });

    test('pusta lista i t poniżej 0,5 mm nie są zgodnością', () {
      final empty = _eval(fillClear: false);
      expect(empty.canSave, isFalse);
      expect(vtHeadline(empty, en: false), contains('Uzupełnij listę'));

      final thin = _eval(t: 0.4);
      expect(thin.thicknessProblem, VtThicknessProblem.belowScope);
      expect(thin.canSave, isFalse);
      expect(vtHeadline(thin, en: false), contains('poza zakresem'));
    });
  });

  group('NaN i Infinity', () {
    test('grubość NaN, Infinity i -Infinity nie daje oceny ani wpisu', () {
      for (final bad in [
        double.nan,
        double.infinity,
        double.negativeInfinity
      ]) {
        final v = _eval(t: bad);
        expect(v.thicknessProblem, VtThicknessProblem.notFinite,
            reason: '$bad');
        expect(v.canSave, isFalse);
        expect(vtHeadline(v, en: false), contains('skończoną liczbą'));
        expect(formatVtMm(bad), isNull);
        final write = applyVtAssessment(weld('a'), v, date: _date, en: false);
        expect(write.rejected, isTrue);
        expect(write.entry.notes, isEmpty);
        expect(
          planVtWeld(
            existing: const [],
            projectName: 'Hala',
            id: 'n1',
            verdict: v,
            date: _date,
            en: false,
          ).rejected,
          isTrue,
        );
      }
    });

    test('pomiar NaN, Infinity i ujemny nie przechodzi jako zero', () {
      for (final bad in [double.nan, double.infinity, -1.0]) {
        final v = _eval(rows: {'undercut': _found(bad)});
        expect(v.row('undercut').status, VtRowStatus.incomplete,
            reason: '$bad');
        expect(v.canSave, isFalse);
      }
      expect(
          _eval(rows: {'undercut': _found(double.nan)})
              .row('undercut')
              .readingProblem,
          VtReadingProblem.notFinite);
      expect(
          _eval(rows: {'undercut': _found(-0.2)})
              .row('undercut')
              .readingProblem,
          VtReadingProblem.negative);
    });

    test('nieskończona szerokość lica przy mierzonym nadlewie blokuje zapis',
        () {
      final v = _eval(faceWidth: double.infinity, rows: {'excess': _found(1)});
      expect(v.row('excess').readingProblem, VtReadingProblem.notFinite);
      expect(v.canSave, isFalse);
    });

    test('pomiar 0 mm to brak niezgodności', () {
      final v = _eval(rows: {'undercut': _found(0)});
      expect(v.row('undercut').achieved, Iso5817Level.b);
      expect(v.conforming, isTrue);
    });
  });

  group('dziennik spoin', () {
    VtVerdict ok() => _eval();

    test('zapisuje VT OK, poziom i jeden blok uwag', () {
      final write = applyVtAssessment(
        weld('a', weldNo: 'W-001').copyWith(t: '', jointType: ''),
        ok(),
        date: _date,
        en: false,
      );
      expect(write.duplicate, isFalse);
      final e = write.entry;
      expect(e.weldNo, 'W-001');
      expect(e.t, '10');
      expect(e.jointType, WeldJointType.butt);
      expect(e.status, 'PENDING');
      final vt = e.ndtOf(NdtMethod.vt);
      expect(vt.result, NdtResult.ok);
      expect(vt.reportNo, '5817-B');
      expect(vt.scope, NdtScope.selected);
      expect(vt.date, _date);
      expect(e.notes, contains(kVtBlockStart));
      expect(e.notes, contains('Zgodna z poziomem C'));
      expect(kVtBlockStart.allMatches(e.notes), hasLength(1));
    });

    test('niezgodność zapisuje NOK i 5817-D albo poza-D', () {
      final below = applyVtAssessment(
          weld('a'), _eval(rows: {'undercut': _found(0.8)}),
          date: _date, en: false);
      expect(below.entry.ndtOf(NdtMethod.vt).result, NdtResult.nok);
      expect(below.entry.ndtOf(NdtMethod.vt).reportNo, '5817-D');

      final fail = applyVtAssessment(weld('a'),
          _eval(rows: {'cracks': const VtReading(mark: VtMark.found)}),
          date: _date, en: false);
      expect(fail.entry.ndtOf(NdtMethod.vt).reportNo, '5817-poza-D');
    });

    test('ta sama ocena drugi raz jest duplikatem i nie dokleja bloku', () {
      final first = applyVtAssessment(weld('a', weldNo: 'W-001'), ok(),
          date: _date, en: false);
      final second =
          applyVtAssessment(first.entry, ok(), date: _date, en: false);
      expect(second.duplicate, isTrue);
      expect(identical(second.entry, first.entry), isTrue);
      expect(kVtBlockStart.allMatches(second.entry.notes), hasLength(1));
    });

    test('nowa ocena podmienia blok i zostawia resztę uwag', () {
      final first = applyVtAssessment(
        weld('a').copyWith(notes: 'uwaga spawacza'),
        ok(),
        date: _date,
        en: false,
      );
      final next = applyVtAssessment(
        first.entry,
        _eval(rows: {'undercut': _found(0.8)}),
        date: _date,
        en: false,
      );
      expect(next.duplicate, isFalse);
      expect(next.entry.notes, startsWith('uwaga spawacza'));
      expect(kVtBlockStart.allMatches(next.entry.notes), hasLength(1));
      expect(kVtBlockEnd.allMatches(next.entry.notes), hasLength(1));
      expect(next.entry.notes, contains('0,8 mm'));
      expect(next.entry.notes, isNot(contains('osiągnięty B')));
    });

    test('zostawia RT, zakres VT i obcy numer raportu oraz wpisaną grubość',
        () {
      final entry = weld('a', ndt: {
        NdtMethod.rt: const WeldNdt(
            scope: NdtScope.required, result: NdtResult.ok, reportNo: 'RT-9'),
        NdtMethod.vt: const WeldNdt(
            scope: NdtScope.required, reportNo: 'VT-4', date: '2026-01-02'),
      }).copyWith(t: '8', jointType: WeldJointType.branch);
      final next = applyVtAssessment(entry, ok(), date: _date, en: false).entry;
      expect(next.ndtOf(NdtMethod.rt).reportNo, 'RT-9');
      expect(next.ndtOf(NdtMethod.rt).result, NdtResult.ok);
      expect(next.ndtOf(NdtMethod.vt).scope, NdtScope.required);
      expect(next.ndtOf(NdtMethod.vt).reportNo, 'VT-4');
      expect(next.ndtOf(NdtMethod.vt).result, NdtResult.ok);
      expect(next.ndtOf(NdtMethod.vt).date, _date);
      expect(next.t, '8');
      expect(next.jointType, WeldJointType.branch);
      expect(next.notes, contains('t = 10 mm'));
    });

    test('uszkodzony tekst grubości NaN jest zastępowany skończoną liczbą', () {
      final next = applyVtAssessment(
        weld('a').copyWith(t: 'NaN'),
        ok(),
        date: _date,
        en: false,
      ).entry;
      expect(next.t, '10');
      expect(next.t, isNot(contains('NaN')));
    });

    test('nowa spoina dostaje W-001, a zajęty numer jest odrzucony', () {
      final fresh = planVtWeld(
        existing: const [],
        projectName: 'Hala',
        id: 'n1',
        verdict: ok(),
        date: _date,
        en: false,
      );
      expect(fresh.duplicateNumber, isFalse);
      expect(fresh.entry!.weldNo, 'W-001');
      expect(fresh.entry!.projectName, 'Hala');
      expect(fresh.entry!.ndtOf(NdtMethod.vt).result, NdtResult.ok);

      final taken = planVtWeld(
        existing: [fresh.entry!],
        projectName: 'Hala',
        id: 'n2',
        verdict: ok(),
        date: _date,
        en: false,
      );
      expect(taken.entry!.weldNo, 'W-002');

      final again = planVtWeld(
        existing: [fresh.entry!],
        projectName: 'hala',
        weldNo: 'w-001',
        id: 'n3',
        verdict: ok(),
        date: _date,
        en: false,
      );
      expect(again.duplicateNumber, isTrue);
      expect(again.entry, isNull);
      expect(again.weldNo, 'w-001');
    });

    test('usunięta W-001 nie jest proponowana ponownie, ale da się ją wpisać',
        () {
      final gone = weld('old', weldNo: 'W-001', project: 'Hala', deletedAt: 1);
      final suggested = planVtWeld(
        existing: [gone],
        projectName: 'Hala',
        id: 'n2',
        verdict: ok(),
        date: _date,
        en: false,
      );
      expect(suggested.entry!.weldNo, 'W-002');

      final reused = planVtWeld(
        existing: [gone],
        projectName: 'Hala',
        weldNo: 'W-001',
        id: 'n3',
        verdict: ok(),
        date: _date,
        en: false,
      );
      expect(reused.duplicateNumber, isFalse);
      expect(reused.entry!.weldNo, 'W-001');
    });

    test('pusty projekt, zła data i brak id nie zakładają spoiny', () {
      final v = ok();
      expect(
        planVtWeld(
          existing: const [],
          projectName: '  ',
          id: 'n',
          verdict: v,
          date: _date,
          en: false,
        ).rejected,
        isTrue,
      );
      expect(
        planVtWeld(
          existing: const [],
          projectName: 'Hala',
          id: 'n',
          verdict: v,
          date: 'jutro',
          en: false,
        ).rejected,
        isTrue,
      );
      expect(
        planVtWeld(
          existing: const [],
          projectName: 'Hala',
          id: ' ',
          verdict: v,
          date: _date,
          en: false,
        ).rejected,
        isTrue,
      );
    });
  });
}
