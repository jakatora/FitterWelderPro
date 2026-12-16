import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The full Android reader runs the original and the contrast-enhanced
/// image in parallel. Each reports four completed orientations. No text
/// or image data is sent back through the progress channel.
class PidOcrProgress {
  PidOcrProgress(this.onProgress);

  final ValueChanged<int> onProgress;
  static int _nextId = 0;
  static const orientations = 4;
  static const total = 2 * orientations;
  int _completed = 0;

  Future<Map?> read(Uint8List bytes) async {
    final id = ++_nextId;
    const reader = MethodChannel('fitterwelder/pid_ocr');
    final events = MethodChannel('fitterwelder/pid_ocr/$id');
    var previous = 0;
    events.setMethodCallHandler((call) async {
      final pass = call.arguments;
      if (call.method != 'pass' ||
          pass is! int ||
          pass <= previous ||
          pass > orientations) {
        return;
      }
      _completed += pass - previous;
      previous = pass;
      onProgress(_completed);
    });
    try {
      return await reader
          .invokeMapMethod('readTracked', {'id': id, 'bytes': bytes});
    } finally {
      events.setMethodCallHandler(null);
    }
  }
}

class PidLabelProgress extends StatelessWidget {
  const PidLabelProgress(
      {super.key, required this.completed, required this.pl});
  final int completed;
  final bool pl;

  @override
  Widget build(BuildContext context) {
    const total = PidOcrProgress.total;
    final counting = completed > 0 && completed < total;
    final label = switch (completed) {
      0 => pl
          ? 'Odczytywanie oznaczeń i średnic…'
          : 'Reading tags and pipe sizes…',
      total => pl ? 'Porównywanie odczytów…' : 'Comparing readings…',
      _ => pl
          ? 'Odczyt oznaczeń · $completed z $total'
          : 'Reading tags · $completed of $total',
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LinearProgressIndicator(value: counting ? completed / total : null),
      const SizedBox(height: 6),
      Text(label),
    ]);
  }
}
