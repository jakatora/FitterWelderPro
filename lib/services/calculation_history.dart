import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/fitter/fitter_calcs.dart';
import '../domain/fitter/pipe_slope.dart';
import '../domain/fitter/pipe_weight.dart';
import '../domain/welding/recent_weld_calculation.dart';
import '../utils/decimal_parse.dart';
import '../widgets/local_record_scope.dart';

/// Store inputs only. Never trust a cached result, translated text or a route
/// supplied by preferences. Recompute before showing or restoring a record.
class CalculationRecord {
  CalculationRecord._(this.tool, this.fields, this.pl, this.en);
  final String tool;
  final Map<String, String> fields;
  final String pl, en;
  String get encoded => jsonEncode([tool, fields]);

  static CalculationRecord? create(String tool, Map<String, String> input) {
    if (input.values.any((v) => v.length > 48) ||
        input.keys.any((key) => key.contains(' '))) {
      return null;
    }
    final f = {
      for (final k in input.keys.toList()..sort()) k: input[k]!.trim()
    };
    double? n(String k) => parseDecimal(f[k]);
    String numText(double v, [int precision = 1]) {
      final s = v.toStringAsFixed(precision);
      return v != 0 && double.tryParse(s) == 0 ? v.toStringAsPrecision(3) : s;
    }

    CalculationRecord record(String text, [String? polish]) =>
        CalculationRecord._(tool, Map.unmodifiable(f),
            (polish ?? text).replaceAll('.', ','), text.replaceAll(',', '.'));
    switch (tool) {
      case 'welder_calculators':
      case 'heat_input':
        final preview =
            tool == 'heat_input' ? heatPreview(f) : welderPreview(f);
        return preview == null ? null : record(preview.en, preview.pl);
      case 'pipe_slope':
        if (f.keys.join(' ') != 'down length mode rise slope start' ||
            !{'1', '0'}.contains(f['down']) ||
            (f['start'] != '' && n('start') == null)) {
          return null;
        }
        final l = n('length') ?? 0,
            r = n('rise') ?? 0,
            p = parsePipeSlopePercent(f['slope']!) ?? 0;
        final result = switch (f['mode']) {
          'length_to_rise' when f['rise'] == '' =>
            slopeRiseFromLength(lengthMm: l, slopePct: p),
          'rise_to_length' when f['length'] == '' =>
            slopeLengthFromRise(riseMm: r, slopePct: p),
          'slope_from_lr' when f['slope'] == '' =>
            slopeFromLengthAndRise(lengthMm: l, riseMm: r),
          _ => null,
        };
        if (result == null) return null;
        final slope = f['slope']!.contains(':')
            ? f['slope']
            : '${numText(result.slopePct, 3)}%';
        final down = f['down'] == '1';
        final end = n('start') == null
            ? null
            : slopeEndElevationMeters(
                startMeters: n('start')!,
                riseMm: result.riseMm,
                downward: f['down'] == '1');
        if (n('start') != null && end == null) return null;
        final level = end == null
            ? ''
            : ' · ${numText(end, result.riseMm < 1 ? 6 : 3)} m';
        final run = '${numText(result.lengthMm)} mm · $slope';
        final rise = '${numText(result.riseMm)} mm';
        return record("$run · $rise ${down ? 'down' : 'up'}$level",
            "$run · $rise ${down ? 'w dół' : 'w górę'}$level");
      case 'elbow_cut':
        if (f.keys.join(' ') != 'angle base long short' ||
            !{'45', '90'}.contains(f['base'])) {
          return null;
        }
        final cut = elbowCut(
            baseAngleDeg: n('base')!,
            extradosMm: n('long') ?? 0,
            intradosMm: n('short') ?? 0,
            targetAngleDeg: n('angle') ?? 0);
        if (cut == null) return null;
        final marks =
            '${numText(cut.longCutMm)} / ${numText(cut.shortCutMm)} mm';
        return record("${f['base']}° to ${f['angle']}° · $marks",
            "${f['base']}° na ${f['angle']}° · $marks");
      case 'pipe_weight':
        if (f.keys.join(' ') != 'length material od qty wall' ||
            (f['length'] != '' && n('length') == null) ||
            (f['qty'] != '' && n('qty') == null)) {
          return null;
        }
        final mat = PipeMaterial.values.asNameMap()[f['material']];
        if (mat == null) return null;
        final w = pipeWeight(
            odMm: n('od') ?? 0,
            wallMm: n('wall') ?? 0,
            material: mat,
            lengthMm: n('length'),
            quantity: n('qty'));
        if (w == null) return null;
        final dimensions = "${f['od']} × ${f['wall']} mm";
        final length = f['length'] == ''
            ? ''
            : " · ${f['qty'] == '' ? '' : "${f['qty']} × "}${f['length']} mm";
        final mass = w.kgTotal ?? w.kgPerPiece;
        final value = mass == null
            ? '${numText(w.kgPerM, 3)} kg/m'
            : '${numText(mass, w.kgTotal == null ? 3 : 2)} kg';
        return record(
            '${mat.name.toUpperCase()} · $dimensions$length = $value');
      default:
        return null;
    }
  }

  static CalculationRecord? decode(String raw) {
    if (raw.length > 2048) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! List ||
          data.length != 2 ||
          data.first is! String ||
          data.last is! Map) {
        return null;
      }
      return create(data.first, Map<String, String>.from(data.last));
    } catch (_) {
      return null;
    }
  }
}

class CalculationHistory {
  static const limit = 12;
  static final changed = ValueNotifier<int>(0);
  static Future<void>? _tail;
  static Future<T> _run<T>(
      LocalRecordSession session,
      Future<T> Function(SharedPreferences, String, List<CalculationRecord>)
          operation) {
    final task = (_tail ?? Future<void>.value()).then((_) async {
      final owner = await session.captureOwner();
      final prefs = await SharedPreferences.getInstance();
      session.requireCurrent();
      final key = 'calculation_history_v1.${owner.key}';
      final rows = (prefs.getStringList(key) ?? const <String>[])
          .map(CalculationRecord.decode)
          .whereType<CalculationRecord>()
          .take(limit)
          .toList();
      final value = await operation(prefs, key, rows);
      session.requireCurrent();
      return value;
    });
    final done = task.then<void>((_) {}, onError: (Object _) {});
    _tail = done;
    unawaited(done.then((_) {
      if (identical(_tail, done)) _tail = null;
    }));
    return task;
  }

  static Future<List<CalculationRecord>> read(LocalRecordSession session) =>
      _run(session, (_, __, rows) async => rows);
  static Future<void> remember(
          LocalRecordSession session, CalculationRecord item) =>
      _run(session, (prefs, key, rows) async {
        if (rows.isNotEmpty && rows.first.encoded == item.encoded) return;
        rows.removeWhere((r) => r.encoded == item.encoded);
        rows.insert(0, item);
        if (!await prefs.setStringList(
            key, rows.take(limit).map((r) => r.encoded).toList())) {
          throw StateError('history write');
        }
        changed.value++;
      });
  static Future<void> clear(LocalRecordSession session) =>
      _run(session, (prefs, key, _) async {
        if (!await prefs.remove(key)) throw StateError('history clear');
        changed.value++;
      });
}

/// Live calculators recalculate on every keystroke. Keep just the finished
/// state when leaving a tab or putting the app in the background.
class CalculationRecorder {
  CalculationRecorder(this.snapshot) {
    _listener = AppLifecycleListener(onHide: save, onPause: save);
  }
  final CalculationRecord? Function() snapshot;
  final _session = LocalRecordSession.capture();
  late final AppLifecycleListener _listener;
  String? _last;
  void save() {
    if (!_session.isCurrent) return;
    final item = snapshot();
    if (item == null || item.encoded == _last) return;
    _last = item.encoded;
    unawaited(
        CalculationHistory.remember(_session, item).catchError((Object _) {
      _last = null;
    }));
  }

  void dispose() {
    _listener.dispose();
    save();
  }
}
