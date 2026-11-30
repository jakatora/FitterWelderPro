import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_reader.dart';
import 'pid_photo_registration.dart';

class PidRegisteredPhotoView extends StatefulWidget {
  const PidRegisteredPhotoView({super.key,required this.sheet,required this.detail,required this.registration});
  final PidDrawing sheet,detail;
  final PidPhotoRegistration registration;
  @override
  State<PidRegisteredPhotoView> createState()=>_PidRegisteredPhotoViewState();
}

class _PidRegisteredPhotoViewState extends State<PidRegisteredPhotoView> {
  bool closeUp=false;
  @override
  Widget build(BuildContext context) {
    String tr(String pl,String en)=>context.tr(pl:pl,en:en);
    final image=closeUp?widget.detail:widget.sheet;
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Wrap(spacing:8,children:[
        ChoiceChip(label:Text(tr('Cały arkusz','Whole sheet')),selected:!closeUp,onSelected:(_)=>setState(()=>closeUp=false)),
        ChoiceChip(label:Text(tr('Zdjęcie fragmentu','Detail photo')),selected:closeUp,onSelected:(_)=>setState(()=>closeUp=true)),
      ]),
      const SizedBox(height:6),
      ClipRRect(borderRadius:BorderRadius.circular(8),child:ColoredBox(color:Theme.of(context).colorScheme.surfaceContainerHighest,
        child:SizedBox(width:double.infinity,height:math.min(220,MediaQuery.sizeOf(context).height*.25),
          child:Stack(fit:StackFit.expand,children:[
            Image.memory(image.displayImage,fit:BoxFit.contain,filterQuality:FilterQuality.high,gaplessPlayback:true),
            if(!closeUp) IgnorePointer(child:CustomPaint(painter:_RegistrationOutline(widget.registration,Size(image.width.toDouble(),image.height.toDouble()))))
          ])))),
    ]);
  }
}

class _RegistrationOutline extends CustomPainter {
  const _RegistrationOutline(this.map,this.original);
  final PidPhotoRegistration map;
  final Size original;
  @override
  void paint(Canvas canvas,Size size) {
    final rect=Alignment.center.inscribe(applyBoxFit(BoxFit.contain,original,size).destination,Offset.zero & size);
    final points=[for(final p in map.corners)Offset(rect.left+p.dx*rect.width,rect.top+p.dy*rect.height)];
    final path=Path()..addPolygon(points,true);
    canvas.save();canvas.clipRect(rect);
    canvas.drawPath(path,Paint()..color=const Color(0x28ff991f));
    final pen=Paint()..style=PaintingStyle.stroke..strokeJoin=StrokeJoin.round;
    canvas.drawPath(path,pen..strokeWidth=4..color=const Color(0xff332a24));
    canvas.drawPath(path,pen..strokeWidth=2..color=const Color(0xffffac4a));
    canvas.restore();
  }
  @override
  bool shouldRepaint(_RegistrationOutline old)=>old.map!=map || old.original!=original;
}
