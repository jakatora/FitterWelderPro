import 'dart:async';

enum IsoReadStage {
  lines,
  page,
  turn1,
  turn2,
  turn3,
  turn4,
  above,
  below,
  left,
  right,
  compare,
}

/// A full page, four orientations, two strips and two diagonals can take
/// longer than a single channel call. Give each new step time to finish,
/// but never let repeated events or an unresponsive reader hold the scan.
Future<T?> waitForIsoRead<T extends Object>(
  Future<T> Function(bool Function(IsoReadStage) advance) read, {
  void Function(IsoReadStage)? onStage,
  Duration idle = const Duration(seconds: 20),
  Duration limit = const Duration(seconds: 75),
}) async {
  final expired = Completer<T?>();
  void expire() {
    if (!expired.isCompleted) expired.complete(null);
  }

  final hardStop = Timer(limit, expire);
  Timer? inactivity;
  var last = -1;
  bool advance(IsoReadStage step) {
    if (expired.isCompleted) return false;
    if (last < step.index) {
      last = step.index;
      inactivity?.cancel();
      inactivity = Timer(idle, expire);
      onStage?.call(step);
    }
    return true;
  }

  try {
    advance(IsoReadStage.lines);
    return await Future.any<T?>([expired.future, read(advance)]);
  } finally {
    inactivity?.cancel();
    hardStop.cancel();
    expire();
  }
}
