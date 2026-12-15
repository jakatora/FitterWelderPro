import 'workshop_search.dart';

// Local shortcuts for common questions. Only a clear target (not a stock
// angle, diameter or range) may be transferred into a calculator.
typedef ToolQuestion = ({String id, Map<String, Object?> fields});

final _pidQuestion = RegExp(
  r'^(?:(?:co oznacza|co znaczy|co to jest|what does|what is) (?:symbol |oznaczenie |tag )?)?'
  r'(pic|tic|fic|lic|pi|ti|fi|li|pt|tt|ft|lt|te|lsh|lsl|pah|pal|evrb)'
  r'(?: [0-9]+)*(?: mean| stand for)?(?: (?:na|w|in|on) (?:p id|pid))?$',
);

final _angle = RegExp(
  r'(?:^|\s)(?:na|do|to|at)\s+([0-9]{1,2}(?:[.,][0-9]{1,4})?)\s*'
  r'(?:°|stopni(?:e|a)?|degrees?|deg)\s*[?!.]?\s*$',
  caseSensitive: false,
);

final _questions = <String, RegExp>{
  'rolling_offset': RegExp(
      r'\b(?:ominac|obejsc|omijac|bypass|avoid|around)\b.*\b(?:przeszkod\w*|obstacle|obstruction)\b'),
  'cut_list': RegExp(
      r'\b(?:ile|jaka dlugosc) rur[ye]\b.*\b(?:uciac|przyciac|odciac|ciac|dociac)\b|\bhow (?:much pipe|long)\b.*\bcut\b'),
  'pipe_weight': RegExp(
      r'\b(?:wazy|waza|waga|masa|ciezar)\b.*\brur[aey]\b|\brur[aey]\b.*\bwazy\b|\bpipe\b.*\b(?:weigh|weighs|weight)\b|\bweight of (?:this |a |the )?pipe\b'),
  'welder_calculators': RegExp(
      r'\bile (?:potrzebuje |zuzyje |zuzywam )?(?:gazu|argonu)\b|\bhow much (?:shielding |purge )?(?:gas|argon)\b'),
  'piecework': RegExp(
      r'\b(?:zarobie|zarobilem|zarobilam|dostane)\b.*\b(?:spoin\w*|spaw\w*|akord\w*)\b|\b(?:earn|earned|paid|pay)\b.*\b(?:welds?|piecework)\b'),
  'elbow_cut': RegExp(
      r'\b(?:przyciac|dociac|uciac|ciac|cut|trim)\b.*\b(?:kolan\w*|elbow)\b'),
};

ToolQuestion? matchToolQuestion(String raw, String normalized) {
  final calculation = parseWorkshopInput(raw);
  if (calculation != null) return calculation;
  if (const {
    'co oznacza p',
    'co znaczy p',
    'co to jest p',
    'co oznacza symbol p',
    'co oznacza p na p id',
    'what does p mean',
    'what does p stand for',
    'what does p mean on p id',
  }.contains(normalized)) {
    // A pump tag like P-101 cannot be treated as an instrument.
    return (id: 'pid_model', fields: const {'guide': 'P'});
  }
  final tag = _pidQuestion.firstMatch(normalized)?[1];
  if (tag != null) {
    return (id: 'pid_model', fields: {'guide': tag.toUpperCase()});
  }
  final matches = _questions.entries.where((q) => q.value.hasMatch(normalized));
  if (matches.length != 1) return null;
  final id = matches.first.key;
  if (id == 'elbow_cut') {
    final match = _angle.firstMatch(raw);
    if (match != null &&
        !raw.substring(0, match.start).contains(RegExp(r'[0-9]'))) {
      final angle = match[1]!.replaceAll(',', '.');
      final degrees = double.parse(angle);
      if (degrees > 0 && degrees < 90) {
        return (id: id, fields: {'angle': angle});
      }
    }
  }
  return (id: id, fields: const {});
}
