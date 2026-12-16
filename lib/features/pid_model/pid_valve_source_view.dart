import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_reader.dart';

/// Keep the print on both sides of the valve visible. This view is independent
/// of the model camera and never rotates the actual source or its connections.
class PidValveSourceView extends StatefulWidget {
  const PidValveSourceView({super.key,required this.part,required this.preview,this.onRead});
  final PipeTrace part;
  final Widget Function(Rect region,int turns,double height) preview;
  final VoidCallback? onRead;

  @override
  State<PidValveSourceView> createState()=>_PidValveSourceViewState();
}
class _PidValveSourceViewState extends State<PidValveSourceView> {
  int correction=0;
  @override
  Widget build(BuildContext context) {
    final p=widget.part, delta=Offset(p.x2-p.x1,p.y2-p.y1), len=delta.distance;
    final axis=len>0?delta/len:const Offset(1,0), side=Offset(-axis.dy,axis.dx);
    final center=Offset((p.x1+p.x2)/2,(p.y1+p.y2)/2);
    // A printed tag can sit a full valve length above or below the axis.
    // Leave room on both sides even before the number has been verified.
    final long=math.max(28.0,len*1.56), short=math.max(23.0,len*1.24);
    final dx=axis.dx.abs()*long+side.dx.abs()*short,dy=axis.dy.abs()*long+side.dy.abs()*short;
    final ports = Rect.fromCenter(center: center, width: 2 * dx, height: 2 * dy);
    // OCR can locate the top of a tall tag beyond the usual port crop.
    // Ignore detached or sheet-sized evidence to keep the symbol legible.
    final evidence = p.info.evidence;
    final box = evidence != null && evidence.overlaps(ports) &&
            evidence.width <= ports.width * 1.5 &&
            evidence.height <= ports.height * 1.5
        ? ports.expandToInclude(evidence.inflate((len * .12).clamp(6.0, 20.0)))
        : ports;
    final turns=((axis.dy.abs()>axis.dx.abs()?1:0)+correction)%4;
    final theme=Theme.of(context);
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[
        Expanded(child:Text(context.tr(pl:'Symbol i oznaczenia',en:'Symbol and markings'),style:theme.textTheme.titleSmall)),
        IconButton(tooltip:context.tr(pl:'Obróć wycinek',en:'Rotate detail'),icon:const Icon(Icons.rotate_right),
            onPressed:()=>setState(()=>correction++)),
        if(widget.onRead!=null) IconButton(tooltip:context.tr(pl:'Odczytaj fragment arkusza',en:'Read this area of the drawing'),
            icon:const Icon(Icons.document_scanner_outlined),onPressed:widget.onRead),
      ]),
      ClipRRect(borderRadius:BorderRadius.circular(8),child:ColoredBox(color:theme.colorScheme.surfaceContainerHighest,
          child:SizedBox(width:double.infinity,child:widget.preview(box,turns,142)))),
    ]);
  }
}
