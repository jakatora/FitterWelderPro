import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../database/local_record_owner.dart';
import '../../i18n/app_language.dart';
import 'pid_detail_photo.dart';
import 'pid_photo_path.dart';
import 'pid_reader.dart';

/// Compare two independent originals. A similar mark in the legend never
/// changes the selected pipe, its medium, its flow or any connections.
class PidWalkLegend extends StatelessWidget {
  const PidWalkLegend(
      {super.key,
      required this.projectId,
      required this.owner,
      required this.drawing,
      required this.turns,
      required this.pipe,
      required this.ends});
  final String projectId;
  final LocalRecordOwner owner;
  final PidDrawing drawing;
  final int turns;
  final PipeTrace pipe;
  final List<PidPhotoEnd> ends;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final points =
        ends.indexed.where((e) => e.$2.last == pipe && e.$2.junction).toList();
    final info = pipe.info;
    final only = points.length == 1 ? points.single : null;
    final caption = [
      if (only != null) tr('Punkt ${only.$1 + 1}', 'Point ${only.$1 + 1}'),
      if (info.route.isNotEmpty &&
          !info.localRoute &&
          !info.routeConflict &&
          !RegExp(r'^L-\d+$').hasMatch(info.route))
        info.route,
      if (info.dn.isNotEmpty && info.dnOrigin != 'conflict') 'DN ${info.dn}',
      if (info.pipeFluidCode.isNotEmpty)
        tr('Medium · ${info.pipeFluidCode}', 'Fluid · ${info.pipeFluidCode}'),
    ].join(' · ');
    final hint = points.any((e) => e.$2.reason == PidPathBreak.crossing)
        ? tr(
            'Porównaj znak w miejscu styku linii. Samo przecięcie nie potwierdza połączenia.',
            'Compare the mark where the lines meet. A crossing alone does not confirm a connection.')
        : info.pipeFluidCode.isEmpty
            ? tr(
                'Poszukaj opisu linii w legendzie. Sam kolor nie określa medium.',
                'Check the line key. Colour alone cannot identify the fluid.')
            : tr(
                'Sprawdź, co w tym projekcie oznacza kod ${info.pipeFluidCode}.',
                'Check what ${info.pipeFluidCode} means in this project.');
    final sheet = Rect.fromLTWH(
        0, 0, drawing.width.toDouble(), drawing.height.toDouble());
    final axis =
        Rect.fromPoints(Offset(pipe.x1, pipe.y1), Offset(pipe.x2, pipe.y2));
    final zone = (only == null
            ? axis.inflate(math.max(38, axis.longestSide * .12))
            : Rect.fromCircle(center: only.$2.position, radius: 70))
        .intersect(sheet);
    if (zone.isEmpty) return const SizedBox.shrink();
    return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: PidDetailPhoto.legend(
            key: ObjectKey(pipe),
            projectId: projectId,
            owner: owner,
            comparisonTitle:
                caption.isEmpty ? tr('Odcinek rury', 'Pipe section') : caption,
            comparisonHint: hint,
            originalPreview: (_) => SizedBox.expand(
                child: RotatedBox(
                    key: const Key('pid-walk-source'),
                    quarterTurns: turns,
                    child: FittedBox(
                        fit: BoxFit.contain,
                        child: SizedBox(
                            width: zone.width,
                            height: zone.height,
                            child:
                                Stack(clipBehavior: Clip.hardEdge, children: [
                              Positioned(
                                  left: -zone.left,
                                  top: -zone.top,
                                  width: sheet.width,
                                  height: sheet.height,
                                  child: Image.memory(drawing.displayImage,
                                      fit: BoxFit.fill,
                                      filterQuality: FilterQuality.high)),
                            ])))))));
  }
}
