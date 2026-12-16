import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:image/image.dart' as img;
import 'pid_reader.dart';
import 'pid_printed_rule.dart';

typedef _RowMark=({int y,int score,PrintedRule row,int start});

class PidLegendCell {
  const PidLegendCell(this.corners, this.image, this.symbol, {this.labels = const [], this.group = '', this.divider});
  final List<String> labels;
  final String group;
  /// Fractional position of a separate printed symbol/caption divider.
  final double? divider;
  /// Clockwise from the top left, relative to the displayed legend.
  final List<Offset> corners;
  final Uint8List image, symbol;
}

Offset _intersect(PrintedRule h, PrintedRule v) {
  final x = (v.offset + v.slope*h.offset)/(1-v.slope*h.slope);
  return Offset(x,h.at(x));
}

/// Find individual printed cells from both row rules and column rules. Keep
/// their four intersections so a skewed photo can be read horizontally.
List<PidLegendCell> readPidLegendCells((Uint8List,int) job) {
  final original = decodePidImage(job.$1);
  final image = job.$2%4==0 ? original : img.copyRotate(original,angle:(job.$2%4)*90);
  // A close-up of just a few rows often has much thicker rules than a
  // whole page. Use a smaller working copy only for detecting its grid.
  final limit = image.width > image.height * 1.65 ? 800 : 1100;
  final scale = math.min(1.0, limit/math.max(image.width,image.height));
  final page = scale==1 ? image : img.copyResize(image,
      width:math.max(1,(image.width*scale).round()),height:math.max(1,(image.height*scale).round()),
      interpolation:img.Interpolation.average);
  final w=page.width,h=page.height;
  if (w<32 || h<32) return [];
  final gray=Uint8List(w*h);
  for(final p in page){gray[p.y*w+p.x]=p.luminance.round();}
  final vertical=printedRules(gray,w,h,true);
  final boxes=<List<Offset>>[];
  final centers=<Offset>[];
  // Evaluate each pair of column edges locally. Row rules on a creased
  // sheet can bend and terminate against printing a few pixels before the
  // edge; the centre 90% of that column provides independent support.
  final strikes=Uint8List(w*h);
  for(var y=4;y<h-4;y++) {
    for(var x=0;x<w;x++){
      final k=y*w+x;
      final dark=math.min(gray[k],math.min(gray[k-w],gray[k+w]));
      if(math.min(gray[k-4*w],gray[k+4*w])-dark>=27)strikes[k]=1;
    }
  }
  final markers=<(PrintedRule,PrintedRule),List<_RowMark>>{};
  final seen=<(PrintedRule,PrintedRule),int>{};
  final starts=<(PrintedRule,PrintedRule),int>{};
  for(var y=5;y<h-5;y++){
    final pos=y.toDouble();
    final active=vertical.where((v)=>v.from-3<=y && v.to+3>=y).toList()
        ..sort((a,b)=>a.at(pos).compareTo(b.at(pos)));
    final edges=<PrintedRule>[];
    for(final line in active){
      if(edges.isNotEmpty && line.at(pos)-edges.last.at(pos)<6){
        if(line.length>edges.last.length)edges[edges.length-1]=line;
      } else {
        edges.add(line);
      }
    }
    for(var j=1;j<edges.length;j++){
      final left=edges[j-1],right=edges[j],l=left.at(pos),r=right.at(pos);
      if(l<0 || r>=w || r-l<32)continue;
      final key=(left,right);
      if(y-(seen[key]??-20)>4)starts[key]=y;
      seen[key]=y;
      final xmid=(r+l)*.5;
      var best=0,tilt=0;
      for(var slope=-14;slope<=14;slope+=2){
        var hits=0;
        for(var i=0;i<34;i++){
          final x=(l+(r-l)*(.045+i*.91/33)).round().clamp(0,w-1);
          final py=y+((x-xmid)*slope*.01).round();
          if(py>=0 && py<h)hits+=strikes[py*w+x];
        }
        if(hits>best){best=hits;tilt=slope;}
      }
      if(best<27)continue;
      final row=PrintedRule(l.round(),r.round(),(y-xmid*tilt*.01).round(),tilt*.01);
      final mark=(y:y,score:best,row:row,start:starts[key]!);
      final rules=markers[key]??=[];
      if(rules.isNotEmpty && y-rules.last.y<5){
        if(best>rules.last.score)rules[rules.length-1]=mark;
      } else {rules.add(mark);}
    }
  }
  for(final entry in markers.entries){
    final (left,right)=entry.key;
    final rules=entry.value;
    for(var i=1;i<rules.length;i++){
      final above=rules[i-1],below=rules[i],height=below.y-above.y;
      if(height<11 || height>h*.50)continue;
      // A valve or letter inside a cell can interrupt the neighbouring
      // pair of rules for several scan lines. Only split at a divider
      // spanning the actual row, not the short strokes of its symbol.
      if (above.start != below.start) {
        final mid = (above.y + below.y) / 2;
        final margin = math.max(3, height * .08);
        final divided = vertical.any((v) =>
            v.from <= above.y + margin && v.to >= below.y - margin &&
            v.at(mid) > left.at(mid) + 6 && v.at(mid) < right.at(mid) - 6);
        if (divided) continue;
      }
      final a=_intersect(above.row,left),b=_intersect(above.row,right);
      final c=_intersect(below.row,right),d=_intersect(below.row,left);
      final width=b.dx-a.dx;
      if(width<height*.8 || width>height*22)continue;
      final points=[a,b,c,d],center=(a+b+c+d)/4;
      if(points.any((p)=>p.dx<0 || p.dy<0 || p.dx>w || p.dy>h))continue;
      if(centers.any((p)=>(p-center).distanceSquared<36))continue;
      boxes.add(points);centers.add(center);
      if(boxes.length>=240)break;
    }
    if(boxes.length>=240)break;
  }
  // Close-ups can fill almost the entire frame. Keep the relaxed size
  // limits local to repeated ruled rows, not isolated frames on a drawing.
  final rows = <PidLegendCell>[];
  final consumed = <List<Offset>>{};
  boxes.sort((a, b) => a.first.dx.compareTo(b.first.dx));
  final repeatedRows = boxes
      .where((box) => boxes.any((other) =>
          !identical(box, other) &&
          ((other.last - box.first).distance < 6 &&
                  (other[2] - box[1]).distance < 6 ||
              (box.last - other.first).distance < 6 &&
                  (box[2] - other[1]).distance < 6)))
      .toSet();
  for (final box in boxes) {
    if (consumed.contains(box)) continue;
    final width = (box[1] - box.first).distance;
    final height = (box.last - box.first).distance;
    if ((height > h * .19 || width > w * .9) && !repeatedRows.contains(box)) {
      continue;
    }
    var corners = box;
    double? divider;
    // A compact symbol column and a wider text column must share BOTH
    // corners of their vertical rule. Never borrow a label from another row.
    if (width <= height * 2.8 && repeatedRows.contains(box)) {
      final adjacent = boxes
          .where((other) =>
              (box[1] - other[0]).distance < 5 &&
              (box[2] - other[3]).distance < 5 &&
              (other[1] - other[0]).distance >= width * 1.55 &&
              repeatedRows.contains(other))
          .singleOrNull;
      if (adjacent != null) {
        consumed.add(adjacent);
        corners = [box[0], adjacent[1], adjacent[2], box[3]];
        divider = width / (adjacent[1] - box[0]).distance;
      }
    }
    if (divider == null && width < height * 1.12) continue;
    final cell = _cropLegendCell(
        image, [for (final p in corners) Offset(p.dx / w, p.dy / h)],
        divider: divider);
    if (cell != null) rows.add(cell);
  }
  rows.sort((a, b) {
    final dy = a.corners.first.dy.compareTo(b.corners.first.dy);
    return dy != 0 ? dy : a.corners.first.dx.compareTo(b.corners.first.dx);
  });
  return rows;
}

PidLegendCell? _cropLegendCell(img.Image image,List<Offset> corners, {List<String> labels=const [], String group='', double? divider}) {
    final box=[for(final p in corners) Offset(p.dx*image.width,p.dy*image.height)];
    final [a,b,c,d]=box;
    final ratio=math.min(1.0,math.min(540/(b-a).distance,170/(d-a).distance));
    final rectWidth=((b-a).distance*ratio).round().clamp(16,540);
    final rectHeight=((d-a).distance*ratio).round().clamp(10,170);
    final dividerX = divider == null ? null : (rectWidth*divider).round();
    final cell=img.Image(width:rectWidth,height:rectHeight);
    for(final p in cell) {
      final u=(p.x+1.5)/(rectWidth+2), v=(p.y+1.5)/(rectHeight+2);
      final src=Offset.lerp(Offset.lerp(a,b,u),Offset.lerp(d,c,u),v)!;
      final rgb=image.getPixelInterpolate(src.dx,src.dy,
          interpolation:img.Interpolation.linear);
      p.setRgb(rgb.r,rgb.g,rgb.b);
    }
    if(labels.isEmpty) {
      // Empty boxes in instrument-code matrices do not represent a symbol.
      int left=0,right=0;
      var minX=rectWidth,maxX=-1,minY=rectHeight,maxY=-1;
      for(var y=3;y<rectHeight-3;y++) {
        for(var x=4;x<rectWidth-4;x++) {
          if(dividerX != null && (x-dividerX).abs()<=4) continue;
          final v=cell.getPixel(x,y).luminance;
          if(v>154)continue;
          final around=math.max(cell.getPixel(x-3,y).luminance,cell.getPixel(x+3,y).luminance);
          if(around-v<29)continue;
          if (x < (dividerX ?? rectWidth * .38)) {
            left++;
          } else {
            right++;
          }
          minX=math.min(x,minX);maxX=math.max(x,maxX);
          minY=math.min(y,minY);maxY=math.max(y,maxY);
        }
      }
      if(left<9 || right<14 || maxX-minX<rectWidth*.33 || maxY-minY<5)return null;
    }
    final symbolWidth=dividerX ?? (rectWidth*switch(group){'equipment'=>.54, 'drives'=>.32, 'misc'=>.38,_=>.37}).round().clamp(1,rectWidth);
    // Show the printed symbol without making the divider look like a
    // second pipe end. The full row retains its original grid for comparison.
    final inset=dividerX==null?0:math.min(4,math.min(symbolWidth,rectHeight)~/12);
    final symbol=img.copyCrop(cell,x:inset,y:inset,
        width:symbolWidth-2*inset,height:rectHeight-2*inset);
    return PidLegendCell(corners,img.encodePng(cell),img.encodePng(symbol),labels:labels,group:group,divider:divider);
}

/// Curated rows are used only when the exact image is identified. A rotation
/// of the viewer does not change the words or the printed symbol.
List<PidLegendCell> readReviewedLegend((Uint8List,List<Map>) job) {
  final image=decodePidImage(job.$1);
  return [for(final row in job.$2)
    _cropLegendCell(image, [for(final xy in (row['corners'] as List).cast<List>())
      Offset((xy[0] as num).toDouble(),(xy[1] as num).toDouble())],
      labels:(row['label'] as List).cast<String>(),group:row['group'] as String)!];
}
