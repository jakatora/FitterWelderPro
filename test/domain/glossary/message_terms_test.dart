import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/data/welding_glossary.dart';
import 'package:cut_list_app/domain/glossary/glossary.dart';

void main() {
  final match = weldingGlossaryIndex.recognize;
  List<String> ids(String text) => match(text).map((e) => e.term.id).toList();
  test(
      'longest terms keep original spelling, order, separators and repeat once',
      () {
    final result =
        match('Weld neck flange, KUGELHAHN DN50, tee. Flens / Flansch.');
    expect(result.map((e) => e.source),
        ['Weld neck flange', 'KUGELHAHN', 'DN', 'tee', 'Flens']);
    expect(result.map((e) => e.term.pl), [
      'Kołnierz z szyjką do przyspawania',
      'Zawór kulowy',
      'Średnica nominalna',
      'Trójnik',
      'Kołnierz'
    ]);
    expect(ids('Ball valve'), isNot(contains('r_valve')));
    expect(ids('Ball. Valve'), contains('r_valve'));
  });
  test('no substring, numeric or contact matches', () {
    expect(
        ids('hello 141 135 3.1 3,1 ut pc 5G Rura22 RohrbogenXYZ pipe@example.invalid https://example.invalid/Flansch?Tee=DN50'),
        isEmpty);
    expect(ids('P id'), isEmpty);
    expect(ids('P&ID, DN 65'), ['r_pid', 'r_dn']);
    expect(ids('ISO 4063: 135'), ['p135']);
    expect(ids('ISO 4063:135'), ['p135']);
  });
  test('terms in the five supported languages and keyboard spellings', () {
    for (final source in [
      'Kołnierz',
      'KOLNIERZ',
      'Flens',
      'Flansch',
      'Flange'
    ]) {
      expect(ids(source), ['r_flange'], reason: source);
    }
    expect(ids('T-Stück. Rohrbogen. Rørledning.'),
        ['r_tee', 'r_elbow', 'r_pipeline']);
    expect(ids('T-Stueck. lasbocht. Roerledning.'),
        ['r_tee', 'r_elbow', 'r_pipeline']);
    expect(ids('T-rør'), ['r_tee']);
    expect(ids('Buis'), ['r_pipe']);
  });
  test('phrases are not inferred from partial or negated statements', () {
    expect(ids('Die Naht ist bereit zur Abnahme.'), ['f_ready_inspection']);
    expect(ids('Die Naht ist bereit zur Abnahme?'),
        isNot(contains('f_ready_inspection')));
    expect(ids('The weld is ready for inspection tomorrow.'),
        isNot(contains('f_ready_inspection')));
    expect(ids('It is not true that the weld is ready for inspection.'),
        isNot(contains('f_ready_inspection')));
    expect(ids('The weld is ready for inspection.\nDer Spalt ist zu groß!'),
        ['f_ready_inspection', 'f_gap_too_big']);
  });
  test('ambiguous pair left unmatched', () {
    final idx = GlossaryIndex([
      for (final id in ['a', 'b'])
        GlossaryTerm(
            id: id,
            category: GlossaryCategory.piping,
            pl: 'Rura',
            en: 'Pipe',
            de: 'Rohr',
            nl: 'Pijp',
            no: 'Rør')
    ]);
    expect(idx.recognize('Rura'), isEmpty);
  });
  test('site phrases can be read verbatim across all target languages', () {
    final missing = <String>[];
    for (final t in kWeldingGlossary
        .where((e) => e.category == GlossaryCategory.phrase)) {
      for (final lang in GlossaryLang.values) {
        if (!ids(t.text(lang)).contains(t.id)) missing.add(t.text(lang));
      }
    }
    expect(missing, isEmpty);
  });
}
