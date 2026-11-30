import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'pid_reader.dart';

/// Perspective projection between the photographed detail and the whole sheet.
/// Both frames use fractions of the upright image, including the original skew.
class PidPhotoRegistration {
  PidPhotoRegistration._(this.corners, this._m);
  final List<Offset> corners;
  final List<double> _m;

  static PidPhotoRegistration? fromCorners(List<Offset> points) {
    if (points.length != 4 || points.any((p) => !p.dx.isFinite || !p.dy.isFinite)) return null;
    final [p, q, r, s] = points;
    double cross(Offset u, Offset v) => u.dx * v.dy - u.dy * v.dx;
    for (var i = 0; i < 4; i++) {
      if (cross(points[(i+1)%4] - points[i], points[(i+2)%4] - points[(i+1)%4]) <= 1e-8) return null;
    }
    final u = q-r, v = s-r, d = p-q+r-s, det = cross(u,v);
    final g = cross(d,v)/det, h = cross(u,d)/det;
    final m = [q.dx*(g+1)-p.dx, s.dx*(h+1)-p.dx, p.dx,
               q.dy*(g+1)-p.dy, s.dy*(h+1)-p.dy, p.dy, g, h];
    if (m.any((v) => !v.isFinite)) return null;
    return PidPhotoRegistration._(List.unmodifiable(points),m);
  }

  Offset toSheet(Offset p) {
    final [a,b,c,d,e,f,g,h] = _m;
    final k = g*p.dx+h*p.dy+1;
    return Offset((a*p.dx+b*p.dy+c)/k,(d*p.dx+e*p.dy+f)/k);
  }

  Offset? toDetail(Offset p) {
    final [a,b,c,d,e,f,g,h] = _m;
    final x = p.dx, y = p.dy;
    final aa=a-g*x, bb=b-h*x, dd=d-g*y, ee=e-h*y, det=aa*ee-bb*dd;
    if (det.abs() < 1e-9) return null;
    final u=x-c, v=y-f;
    return Offset((u*ee-bb*v)/det,(aa*v-u*dd)/det);
  }
}

Uint8List _photoPair((Uint8List, int, Uint8List) pair) {
  img.Image prepare(Uint8List bytes,int turns) {
    var image = decodePidImage(bytes);
    if (turns % 4 != 0) image = img.copyRotate(image, angle: turns*90);
    final scale = math.min(1.0,1800/math.max(image.width,image.height));
    if (scale < 1) image = img.copyResize(image,width:(image.width*scale).round(),height:(image.height*scale).round(),interpolation: img.Interpolation.average);
    return image;
  }
  final q=prepare(pair.$1,pair.$2), s=prepare(pair.$3,0);
  final bytes=Uint8List(20+q.width*q.height+s.width*s.height);
  final header=ByteData.sublistView(bytes,0,20);
  for(final (i,v) in [0x31444950,q.width,q.height,s.width,s.height].indexed) {
    header.setUint32(i*4,v,Endian.little);
  }
  var i=20;
  for(final page in [q,s]) {
    for(final p in page) {
      bytes[i++]=((p.r.toInt()*77+p.g.toInt()*150+p.b.toInt()*29+128)>>8).clamp(0,255);
    }
  }
  return bytes;
}

@visibleForTesting
File? pidPhotoMatcherForTesting;

File get _photoWorker => pidPhotoMatcherForTesting ??
    File.fromUri(File(Platform.resolvedExecutable).parent.uri.resolve('PidPhotoMatch.exe'));

Uint8List _singlePage(Uint8List preview) {
  final page = decodePidImage(preview);
  final bytes = Uint8List(20 + page.width * page.height);
  final header = ByteData.sublistView(bytes, 0, 20);
  for (final (i, v) in [0x31504d50, page.width, page.height, 0, 0].indexed) {
    header.setUint32(i * 4, v, Endian.little);
  }
  var i = 20;
  for (final p in page) {
    bytes[i++] = ((p.r.toInt()*299 + p.g.toInt()*587 + p.b.toInt()*114 + 500) ~/ 1000).clamp(0,255);
  }
  return bytes;
}

typedef PidPumpGlyph = ({Offset center, double radius, Offset axis, Rect plate});

Future<List<PidPumpGlyph>> readInlinePumpGlyphs(PidDrawing drawing) async {
  if (kIsWeb || !Platform.isWindows || drawing.width > 1024 || drawing.height > 1024) return [];
  final worker = _photoWorker;
  if (!await worker.exists()) return [];
  Process? process;
  try {
    final data = await compute(_singlePage, drawing.preview);
    process = await Process.start(worker.path, const []);
    final child = process;
    final output = child.stdout.transform(utf8.decoder).join();
    final errors = child.stderr.drain<void>();
    Future<List<PidPumpGlyph>> inspect() async {
      child.stdin.add(data);
      await child.stdin.close();
      if (await child.exitCode != 0) return [];
      await errors;
      const axes = [Offset(1,0), Offset(0,-1), Offset(-1,0), Offset(0,1)];
      final rows = jsonDecode(await output) as List;
      return [for (final row in rows.cast<List>())
        if (row.length == 8 && row.every((v) => v is num) && row[3] is int && row[3] >= 0 && row[3] < 4)
          (center: Offset(row[0].toDouble(), row[1].toDouble()), radius: (row[2] as num).toDouble(), axis: axes[row[3]],
           plate: Rect.fromLTWH(row[4].toDouble(),row[5].toDouble(),row[6].toDouble(),row[7].toDouble()))
      ];
    }
    return await inspect().timeout(const Duration(seconds: 18));
  } on Exception {
    return [];
  } finally {
    process?.kill();
  }
}

Future<PidPhotoRegistration?> locatePidDetail(Uint8List detail,int turns,Uint8List sheet) async {
  if (kIsWeb || !Platform.isWindows) return null;
  final worker = _photoWorker;
  if (!await worker.exists()) return null;
  Process? process;
  try {
    final pixels = await compute(_photoPair,(detail,turns,sheet));
    process = await Process.start(worker.path,const []);
    final child = process;
    final output=child.stdout.transform(utf8.decoder).join();
    final errors=child.stderr.drain<void>();
    Future<PidPhotoRegistration?> run() async {
      child.stdin.add(pixels);
      await child.stdin.close();
      if (await child.exitCode != 0) return null;
      await errors;
      final data=jsonDecode(await output) as Map;
      return PidPhotoRegistration.fromCorners([
        for(final p in (data['corners'] as List).cast<List>()) Offset((p[0] as num).toDouble(),(p[1] as num).toDouble())
      ]);
    }
    return await run().timeout(const Duration(seconds:45));
  } on Exception {
    return null;
  } finally {
    process?.kill();
  }
}
