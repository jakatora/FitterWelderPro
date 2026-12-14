import 'package:flutter_test/flutter_test.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/widgets/tool_registry.dart';

void main() {
  test('workshop questions point to their tools and private feedback', () {
    for (final item in {
      'ile waży rura': 'pipe_weight',
      'dwa kolana': 'pipe_route',
      'rura z dwoma kolanami': 'pipe_route',
      'ile uciąć z kolana': 'elbow_cut',
      'gaz do formowania': 'welder_calculators',
      'jak odczytać PID': 'pid_model',
      'jaki wolfram': 'tungsten',
    }.entries) {
      expect(searchTools(item.key, AppLanguage.pl).first.tool.id, item.value,
          reason: item.key);
    }
    for (final query in ['jak zgłosić błąd', 'zgłoś problem', 'report a bug']) {
      expect(
          searchNavEntries(query, AppLanguage.pl).first.id, 'product_feedback');
    }
    expect(
        searchNavEntries('powiadomienia', AppLanguage.pl).first.id, 'activity');
  });
  test('size and slope search only carries complete supported input', () {
    expect(searchTools('moment M20', AppLanguage.pl).single.fields,
        {'bolt_size': 'M20'});
    expect(
        searchTools('M16', AppLanguage.en).single.fields, {'bolt_size': 'M16'});
    expect(
        searchTools('średnica DN50', AppLanguage.pl).single.fields, {'dn': 50});
    expect(searchTools('spadek 1:150', AppLanguage.pl).single.fields,
        {'slope': '1:150'});
    for (final q in [
      'M19',
      'M-16',
      'M16.5',
      'M16 extra',
      'spadek 1:0',
      'spadek 1:150.2'
    ]) {
      expect(
          searchTools(q, AppLanguage.pl).every((h) => h.fields.isEmpty), isTrue,
          reason: q);
    }
  });

  for (final language in AppLanguage.values) {
    for (final query in ['DN50', 'dn 50', ' DN 50 ', 'Dn100']) {
      test('catalogued size $query reaches its exact row: $language', () {
        final hits = searchTools(query, language);
        expect(hits, hasLength(1));
        expect(hits.single.tool.id, 'dn_mm');
        expect(hits.single.fields, {'dn': query.contains('100') ? 100 : 50});
        expect(() => hits.single.fields['dn'] = 999, throwsUnsupportedError);
      });
    }
    for (final query in ['DN9999', 'DN0', 'DN-50', 'DN50.5', 'DN50 extra']) {
      test(
          'unsupported or non-size $query does not prefill a guessed size: $language',
          () {
        expect(searchTools(query, language).every((h) => h.fields.isEmpty),
            isTrue);
      });
    }
    for (final query in ['DN', 'dn']) {
      test('$query finds pipe sizing without incidental hardness: $language',
          () {
        final ids = searchTools(query, language).map((h) => h.tool.id).toList();
        expect(ids, contains('dn_mm'));
        expect(ids, isNot(contains('hardness')));
      });
    }
    test('OD finds pipe sizing without incidental supports: $language', () {
      final ids = searchTools('OD', language).map((h) => h.tool.id).toList();
      expect(ids, contains('dn_mm'));
      expect(ids, isNot(contains('pipe_supports')));
    });
    test(
        'AI finds the available AI tools without matching stainless: $language',
        () {
      final ids = searchTools('AI', language).map((h) => h.tool.id).toList();
      expect(ids, containsAll(['iso_scanner', 'weld_defects']));
      expect(ids, isNot(contains('assistant')));
      expect(ids, isNot(contains('filler_selector')));
    });
  }
}
