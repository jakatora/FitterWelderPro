import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Endian;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../i18n/app_language.dart';
import 'pid_pdf_text.dart';
import 'pid_pdf_vectors.dart';
import 'pid_vector_anchor.dart';
import 'pid_project.dart' show PidNote;

bool get canReadPidPdf => !kIsWeb && (Platform.isWindows || Platform.isAndroid || Platform.isIOS);
typedef PidPdfPage = ({Uint8List image, int count});

/// Renders one page at a time, keeping the original file local to the import.
class PidPdfFile {
  PidPdfFile._(this._dir, this._source, this.digest);
  final String digest;
  final Directory _dir;
  final File _source;
  static const _channel = MethodChannel('fitterwelder/pid_pdf');
  final Set<Future<Object?>> _pending = {};
  int _sequence = 0;
  bool _closed = false;

  static Future<PidPdfFile> open(Stream<List<int>> input) async {
    final dir = await Directory.systemTemp.createTemp('fwp-pdf-');
    try {
      final source = File('${dir.path}/sheet.pdf');
      final sink = source.openWrite();
      try {
        await sink.addStream(input);
      } finally {
        await sink.close();
      }
      final digest = await sha256.bind(source.openRead()).first;
      return PidPdfFile._(dir, source, digest.toString());
    } catch (_) {
      await dir.delete(recursive: true);
      rethrow;
    }
  }

  Future<List<PidNote>> labels(int page, Uint8List renderedPng) async {
    if (_closed || page < 0 || renderedPng.length < 24) return [];
    final task = PidPdfText.read(_source, page);
    _pending.add(task);
    try {
      final layer = await task;
      final png = ByteData.sublistView(renderedPng);
      if (layer == null || !layer.aligns(png.getUint32(16), png.getUint32(20))) return [];
      return layer.labels;
    } catch (_) {
      // A scanned, protected or unsupported page still follows the image/OCR path.
      return [];
    } finally {
      _pending.remove(task);
    }
  }

  Future<List<PidVectorAnchor>?> vectors(int page, List<PidNote> labels) async {
    if (_closed || labels.isEmpty) return null;
    final task = readPidVectorAnchors(_source, page, labels);
    _pending.add(task);
    try {
      return await task;
    } catch (_) {
      return null;
    } finally {
      _pending.remove(task);
    }
  }

  Future<PidPdfPage> render(int page, int edge) async {
    if (_closed || page < 0 || edge < 1 || edge > 3400) throw const FormatException('pdf');
    final work = _render(page, edge);
    _pending.add(work);
    try {
      return await work;
    } finally {
      _pending.remove(work);
    }
  }

  Future<PidPdfPage> _render(int page, int edge) async {
    final target = await File('${_dir.path}/render-${_sequence++}.png').create();
    Process? worker;
    try {
      final int count;
      if (Platform.isWindows) {
        final script = await rootBundle.loadString('assets/pid/render_pdf.ps1');
        final utf16 = ByteData(script.length * 2);
        for (var i = 0; i < script.length; i++) {
          utf16.setUint16(2 * i, script.codeUnitAt(i), Endian.little);
        }
        worker = await Process.start('powershell.exe', [
          '-NoLogo',
          '-NoProfile',
          '-NonInteractive',
          '-EncodedCommand',
          base64Encode(utf16.buffer.asUint8List())
        ], environment: {
          'FWP_PID_INPUT': _source.absolute.path,
          'FWP_PID_OUTPUT': target.absolute.path,
          'FWP_PID_PAGE': '$page',
          'FWP_PID_EDGE': '$edge'
        });
        final output = worker.stdout.transform(utf8.decoder).join();
        final errors = worker.stderr.drain<void>();
        final status = await worker.exitCode.timeout(const Duration(seconds: 45));
        await errors;
        if (status != 0) throw const FormatException('pdf');
        count = (jsonDecode(await output) as Map)['count'] as int;
      } else {
        count = await _channel.invokeMethod<int>('render',
                {'source': _source.path, 'target': target.path, 'page': page, 'edge': edge}) ??
            0;
      }
      if (count <= page || await target.length() == 0) throw const FormatException('pdf');
      return (image: await target.readAsBytes(), count: count);
    } on PlatformException {
      throw const FormatException('pdf');
    } finally {
      worker?.kill();
      if (await target.exists()) await target.delete();
    }
  }

  Future<void> close() async {
    _closed = true;
    await Future.wait(_pending.toList().map((future) async {
      try {
        await future;
      } catch (_) {}
    }));
    if (await _dir.exists()) await _dir.delete(recursive: true);
  }
}

class PidPdfChooser extends StatefulWidget {
  const PidPdfChooser({super.key, required this.document, required this.first});
  final PidPdfFile document;
  final PidPdfPage first;
  @override
  State<PidPdfChooser> createState() => _PidPdfChooserState();
}

class _PidPdfChooserState extends State<PidPdfChooser> {
  int page = 0;
  late PidPdfPage preview = widget.first;
  bool loading = false, failed = false;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  Future<void> showPage(int index) async {
    if (loading || index < 0 || index >= widget.first.count) return;
    setState(() {
      page = index;
      loading = true;
      failed = false;
    });
    try {
      final next = index == 0 ? widget.first : await widget.document.render(index, 720);
      if (mounted) setState(() => preview = next);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          scrollable: true,
          title: Text(tr('Wybierz stronę ze schematem', 'Choose a drawing page')),
          content: SizedBox(
              width: 530,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .42),
                    child: AspectRatio(
                        aspectRatio: 4 / 3,
                        child: ColoredBox(
                            color: const Color(0xff202a35),
                            child: loading
                                ? const Center(child: CircularProgressIndicator())
                                : failed
                                    ? Center(
                                        child: TextButton(
                                            onPressed: () => showPage(page),
                                            child: Text(tr('Ponów podgląd', 'Retry preview'))))
                                    : Image.memory(preview.image,
                                        fit: BoxFit.contain,
                                        semanticLabel: tr('Podgląd strony ${page + 1}',
                                            'Page ${page + 1} preview'))))),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  IconButton(
                      tooltip: tr('Poprzednia strona', 'Previous page'),
                      icon: const Icon(Icons.chevron_left),
                      onPressed: !loading && page > 0 ? () => showPage(page - 1) : null),
                  Flexible(
                      child: Text(tr('Strona ${page + 1} z ${widget.first.count}',
                          'Page ${page + 1} of ${widget.first.count}'))),
                  IconButton(
                      tooltip: tr('Następna strona', 'Next page'),
                      icon: const Icon(Icons.chevron_right),
                      onPressed: !loading && page + 1 < widget.first.count
                          ? () => showPage(page + 1)
                          : null),
                ]),
              ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context), child: Text(tr('Anuluj', 'Cancel'))),
            FilledButton(
                onPressed: loading || failed ? null : () => Navigator.pop(context, page),
                child: Text(tr('Wczytaj stronę', 'Open page'))),
          ]);
}
