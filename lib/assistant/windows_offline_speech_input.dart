import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import '../i18n/app_language.dart';
import 'offline_speech_worker.dart';
import 'speech_io.dart';
import 'windows_voice_assets.dart';

abstract interface class PcmCapture {
  Future<Stream<Uint8List>> start();
  Future<void> stop();
}

/// Captures 16 kHz mono PCM into memory only, never into an audio file.
class WindowsPcmCapture implements PcmCapture {
  WindowsPcmCapture({AudioRecorder? recorder})
      : _recorder = recorder ?? AudioRecorder();
  final AudioRecorder _recorder;
  StreamSubscription<Uint8List>? _source;
  StreamController<Uint8List>? _output;
  bool _started = false;
  bool _disposed = false;
  bool _badFormat = false;
  bool _formatReported = false;

  void _reportFormatError() {
    final output = _output;
    if (_badFormat &&
        !_formatReported &&
        output != null &&
        output.hasListener &&
        !output.isClosed) {
      _formatReported = true;
      output.addError(StateError('Unsupported microphone format'));
    }
  }

  @override
  Future<Stream<Uint8List>> start() async {
    if (!await _recorder.hasPermission()) {
      throw StateError('Microphone unavailable');
    }
    final output =
        StreamController<Uint8List>(sync: true, onListen: _reportFormatError);
    _output = output;
    await _recorder.setOnConfigChanged((config) {
      if (config.sampleRate != 16000 ||
          config.numChannels != 1 ||
          config.encoder != AudioEncoder.pcm16bits) {
        _badFormat = true;
        _reportFormatError();
      }
    });
    final stream = await _recorder.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: 16000,
      numChannels: 1,
    ));
    _started = true;
    _source = stream.listen((data) {
      if (!_badFormat && !output.isClosed) output.add(data);
    }, onError: (Object error, StackTrace stack) {
      if (!output.isClosed) output.addError(error, stack);
    }, onDone: () {
      if (!output.isClosed) unawaited(output.close());
    });
    return output.stream;
  }

  @override
  Future<void> stop() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await _source?.cancel();
    } finally {
      try {
        if (_started) await _recorder.cancel();
      } finally {
        try {
          await _recorder.dispose();
        } finally {
          final output = _output;
          if (output != null && !output.isClosed) unawaited(output.close());
        }
      }
    }
  }
}

typedef OfflineRecognizerFactory = Future<OfflineRecognizer> Function(
    AppLanguage language);
typedef PcmCaptureFactory = PcmCapture Function();

// These short Polish lead-ins are unlikely to be a complete request.
final _polishFillerOnly = RegExp(r'^(?:a|i|no|ale|yyy|eee)(?:\s+(?:a|i|no|ale|yyy|eee))*$');

/// Windows adapter. Callers must supply verified local model/library paths.
/// It is not enabled until assets and actual microphone behavior are verified.
class WindowsOfflineSpeechInput implements SpeechInput, MicrophoneMute {
  WindowsOfflineSpeechInput({
    required this.createRecognizer,
    PcmCaptureFactory? createCapture,
    this.endpointDelay = const Duration(milliseconds: 1500),
    this.fillerEndpointDelay = const Duration(milliseconds: 3500),
    this.listenLimit = const Duration(seconds: 45),
    bool? supported,
  })  : createCapture = createCapture ?? WindowsPcmCapture.new,
        _supported = supported ??
            (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);

  final OfflineRecognizerFactory createRecognizer;
  final PcmCaptureFactory createCapture;
  final Duration endpointDelay;
  final Duration fillerEndpointDelay;
  final Duration listenLimit;
  final bool _supported;
  _ListeningSession? _session;
  int _generation = 0;
  // A failed native stop leaves capture state unknown. Do not silently open a
  // second recorder: the adapter can no longer prove the first one is closed.
  bool _captureStopUnconfirmed = false;

  @override
  bool get isSupported => _supported;
  @override
  Future<bool> initialize() async => isSupported;

  @override
  Future<void> listen({
    required AppLanguage language,
    required SpeechResultCallback onResult,
    required void Function(String? error) onDone,
  }) async {
    final generation = ++_generation;
    if (_captureStopUnconfirmed) {
      onDone('speech_capture_unconfirmed');
      return;
    }
    final previous = _session;
    if (previous != null) {
      previous.suppressResults = true;
      previous.flushing = false;
      await _end(previous, null);
    }
    if (generation != _generation) return;
    if (_captureStopUnconfirmed) {
      onDone('speech_capture_unconfirmed');
      return;
    }
    final session = _ListeningSession(createCapture(), onResult, onDone, language);
    _session = session;
    String? error;
    try {
      session.recognizer = await createRecognizer(language);
      if (!session.active) return;
      final stream = await session.capture.start();
      if (!session.active) return;
      session.subscription = stream.listen(
        (data) => _onAudio(session, data),
        onError: (Object _, StackTrace __) =>
            unawaited(_end(session, 'speech_failed')),
        onDone: () => unawaited(_end(session, null, flush: true)),
      );
      session.timeout = Timer(listenLimit,
          () => unawaited(_end(session, 'speech_duration_limit', flush: true)));
    } on OfflineVoiceModelUnavailable {
      error = 'error_language_unavailable';
    } catch (_) {
      error = 'speech_unavailable';
    } finally {
      session.started.complete();
    }
    if (error != null && session.active) await _end(session, error);
  }

  void _onAudio(_ListeningSession session, Uint8List bytes) {
    if (!session.active || bytes.isEmpty) return;
    if (session.queue.length + bytes.length > 64000) {
      unawaited(_end(session, 'speech_overloaded'));
      return;
    }
    session.queue.add(bytes);
    _kick(session);
  }

  void _kick(_ListeningSession session) {
    if (session.pump != null || session.queue.length < 2) return;
    final pump = _drain(session);
    session.pump = pump;
    unawaited(pump.whenComplete(() {
      session.pump = null;
      if ((session.active || session.flushing) && session.queue.length >= 2) {
        _kick(session);
      }
    }));
  }

  Future<void> _drain(_ListeningSession session) async {
    try {
      while (
          (session.active || session.flushing) && session.queue.length >= 2) {
        final buffer = session.queue.takeBytes();
        final count =
            (buffer.length.clamp(0, OfflineSpeechWorker.maxChunkBytes)) & ~1;
        if (count < buffer.length) {
          session.queue.add(Uint8List.sublistView(buffer, count));
        }
        final result = await session.recognizer!
            .accept(Uint8List.sublistView(buffer, 0, count));
        if ((!session.active && !session.flushing) || session.suppressResults) {
          return;
        }
        final text = result.text.trim();
        if (text.isEmpty) continue;
        if (result.isFinal) {
          session.segments.add(text);
          session.onResult(session.segments.join(' '), false);
          if (session.active) {
            session.endpoint?.cancel();
            final textSoFar = session.segments.join(' ').trim().toLowerCase();
            final onlyFillers = session.language == AppLanguage.pl &&
                _polishFillerOnly.hasMatch(textSoFar);
            final delay = onlyFillers && fillerEndpointDelay > endpointDelay
                ? fillerEndpointDelay : endpointDelay;
            session.endpoint = Timer(delay, () {
              if (session.active) unawaited(_end(session, null, flush: true));
            });
          }
        } else {
          // Speech resumed after a provisional endpoint. Keep listening until
          // its next final result rather than treating a pause as a command.
          session.endpoint?.cancel();
          session.endpoint = null;
          session.onResult([...session.segments, text].join(' '), false);
        }
      }
    } catch (_) {
      // A failed recognizer must not turn a partial transcript into a
      // completed command, including when stop is already flushing audio.
      session.recognitionFailed = true;
      unawaited(_end(session, 'speech_failed'));
    }
  }

  Future<void> _end(_ListeningSession session, String? error,
      {bool flush = false}) {
    if (session.ending != null) return session.ending!;
    session.active = false;
    session.flushing = flush;
    session.timeout?.cancel();
    session.endpoint?.cancel();
    final done = Completer<void>();
    session.ending = done.future;
    unawaited(() async {
      var finalError = error;
      try {
        await session.started.future;
        try {
          await session.subscription?.cancel();
        } finally {
          try {
            await session.capture.stop();
          } catch (_) {
            _captureStopUnconfirmed = true;
            rethrow;
          }
        }
        if (flush &&
            session.recognizer != null &&
            !session.resultSent &&
            !session.suppressResults) {
          _kick(session);
          await session.pump;
          if (session.recognitionFailed) {
            throw StateError('Speech recognition failed');
          }
          if (!session.resultSent && !session.suppressResults) {
            final result = await session.recognizer!.finish();
            if (session.suppressResults) return;
            final tail = result.text.trim();
            final text = [...session.segments, if (tail.isNotEmpty) tail].join(' ');
            if (text.isNotEmpty) {
              // A duration limit can interrupt active speech. Preserve the
              // transcript as editable partial text; never submit it as a
              // complete command until the user explicitly finishes it.
              final durationLimit = error == 'speech_duration_limit';
              session.resultSent = !durationLimit;
              session.onResult(text, !durationLimit);
              if (!durationLimit) finalError = null;
            }
          }
        }
      } catch (_) {
        finalError = 'speech_failed';
      } finally {
        session.flushing = false;
        session.queue.clear();
        try {
          await session.recognizer?.close();
        } catch (_) {
          finalError = 'speech_failed';
        }
        session.endingError = finalError;
        if (identical(_session, session)) _session = null;
        try {
          session.onDone(finalError);
        } finally {
          done.complete();
        }
      }
    }());
    return done.future;
  }

  @override
  Future<void> stop() async {
    _generation++;
    final session = _session;
    if (session != null) await _end(session, null, flush: true);
  }

  @override
  Future<void> cancelForMute() async {
    _generation++;
    if (_captureStopUnconfirmed) {
      throw MicrophoneStopUnconfirmed();
    }
    final session = _session;
    if (session == null) return;
    session.suppressResults = true;
    session.flushing = false;
    await _end(session, null);
    if (_captureStopUnconfirmed) throw MicrophoneStopUnconfirmed();
    if (session.endingError != null) throw StateError('Microphone could not be stopped');
  }

  @override
  Future<void> cancel() async {
    _generation++;
    final session = _session;
    if (session != null) {
      session.suppressResults = true;
      session.flushing = false;
      await _end(session, null);
    }
  }
}

class _ListeningSession {
  _ListeningSession(this.capture, this.onResult, this.onDone, this.language);
  final PcmCapture capture;
  final AppLanguage language;
  final SpeechResultCallback onResult;
  final void Function(String? error) onDone;
  final started = Completer<void>();
  final queue = BytesBuilder(copy: true);
  final segments = <String>[];
  OfflineRecognizer? recognizer;
  StreamSubscription<Uint8List>? subscription;
  Timer? timeout;
  Timer? endpoint;
  Future<void>? pump;
  Future<void>? ending;
  String? endingError;
  bool active = true;
  bool flushing = false;
  bool resultSent = false;
  bool suppressResults = false;
  bool recognitionFailed = false;
}
