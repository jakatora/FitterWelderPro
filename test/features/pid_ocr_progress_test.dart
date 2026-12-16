import 'dart:async';
import 'package:cut_list_app/features/pid_model/pid_ocr_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('fitterwelder/pid_ocr');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final waiting = <int, Completer<Map>>{};
  setUp(() {
    waiting.clear();
    messenger.setMockMethodCallHandler(native, (call) async {
      expect(call.method, 'readTracked');
      final id = call.arguments['id'] as int;
      expect(call.arguments['bytes'], isA<Uint8List>());
      final request = Completer<Map>();
      waiting[id] = request;
      return request.future;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(native, null));

  Future<void> send(int id, int done) async {
    await messenger.handlePlatformMessage('fitterwelder/pid_ocr/$id',
        native.codec.encodeMethodCall(MethodCall('pass', done)), (_) {});
  }

  test('two exposures, unrelated reader, repeated and late native events',
      () async {
    final events = <int>[], other = <int>[];
    final scan = PidOcrProgress(events.add);
    final bytes = Uint8List(4);
    final tasks = [
      scan.read(bytes),
      scan.read(bytes),
      PidOcrProgress(other.add).read(bytes)
    ];
    await Future<void>.delayed(Duration.zero);
    final ids = waiting.keys.toList();
    for (final n in [1, 2, 2, 1, -1, 7]) {
      await send(ids.first, n);
    }
    await send(ids.last, 1);
    expect(events, [1, 2]);
    expect(other, [1]);
    for (final n in [1, 2, 3, 4]) {
      await send(ids[1], n);
    }
    await send(ids.first, 3);
    await send(ids.first, 4);
    expect(events, List.generate(8, (i) => i + 1));
    for (final task in waiting.values) {
      task.complete({'notes': []});
    }
    await Future.wait(tasks);
    await send(ids.last, 2);
    expect(other, [1]);
  });
  test('native failure detaches its counter', () async {
    final events = <int>[];
    final task = PidOcrProgress(events.add).read(Uint8List(1));
    await Future<void>.delayed(Duration.zero);
    final id = waiting.keys.single;
    waiting.values.single.completeError(PlatformException(code: 'OCR'));
    await expectLater(task, throwsA(isA<PlatformException>()));
    await send(id, 1);
    expect(events, isEmpty);
  });
  testWidgets('only show measured progress for the reading stage', (t) async {
    for (final n in [0, 1, 7, 8]) {
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: PidLabelProgress(completed: n, pl: true))));
      final bar = t.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator));
      expect(bar.value, n == 0 || n == 8 ? null : n / 8);
      if (n == 1 || n == 7) {
        expect(find.textContaining('$n z 8'), findsOneWidget);
      }
      if (n == 8) expect(find.textContaining('Porównywanie'), findsOneWidget);
    }
  });
}
