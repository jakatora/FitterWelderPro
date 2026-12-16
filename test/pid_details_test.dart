import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_dexpi.dart';
import 'package:cut_list_app/features/pid_model/pid_engineering_data.dart';
import 'package:cut_list_app/features/pid_model/pid_matched_photos.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_mesh.dart';
import 'package:cut_list_app/features/pid_model/pid_routes.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_text.dart';
import 'package:cut_list_app/features/pid_model/pid_evrb_mesh.dart';
import 'package:cut_list_app/features/pid_model/pid_catalog.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cut_list_app/database/local_record_owner.dart';
import 'support/test_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ocrWorker = Platform.environment['PID_OCR_TEST_WORKER'];
  if (ocrWorker != null) {
    setUpAll(() => pidOcrExecutableForTesting = File(ocrWorker));
    tearDownAll(() => pidOcrExecutableForTesting = null);
  }
  test('read selected control bubble from full-resolution rotated photo', () async {
    final file = File(Platform.environment['PID_CLOSEUP_FILE']!);
    final cropped =
        cropPidPhoto((file.readAsBytesSync(), 3, const Rect.fromLTRB(.43, .065, .58, .195)));
    final page = await PidPhotoLabels.read(file.readAsBytesSync());
    final words = {
      ...?await readPidCrop(cropped),
      ...?page?.within(const Rect.fromLTRB(.43, .065, .58, .195), 3)
    };
    expect(words.any((s) => s.toLowerCase().contains('temperatur')), isTrue,
        reason: words.join(' | '));
    expect(words.any((s) => s.contains('B1') || s.contains('HG01')), isFalse);
  }, skip: Platform.environment['PID_CLOSEUP_FILE'] == null);
  test('equipment map only places uniquely identified nozzles on a located shell', () {
    const vessel = PipeTrace(
        10,
        30,
        30,
        30,
        TraceInk.symbol,
        PidInfo(
            kind: PidKind.oilSeparator,
            tag: 'B1',
            source: PidSource.reviewed,
            evidence: Rect.fromLTRB(10, 0, 30, 60)));
    PipeTrace nozzle(String tag, String owner, PidSource source) => PipeTrace(7, 20, 10, 20,
        TraceInk.symbol, PidInfo(kind: PidKind.nozzle, tag: tag, to: owner, source: source));
    final valid = nozzle('N3', 'B1', PidSource.reviewed);
    final duplicate = nozzle('N2', 'B1', PidSource.reviewed);
    final all = [
      vessel,
      valid,
      nozzle('N1', 'B1', PidSource.candidate),
      duplicate,
      duplicate,
      nozzle('N9', 'B3', PidSource.reviewed)
    ];
    expect(PipeMesh.withLocatedNozzles(vessel, all)!.parts, [vessel, valid]);
    expect(PipeMesh.withLocatedNozzles(vessel, [...all, vessel]), isNull);
    expect(PipeMesh.withLocatedNozzles(vessel, [vessel, duplicate, duplicate]), isNull);
  });
  test('valve label needs one matching symbol and is not an actuator description', () {
    const pipe = PipeTrace(0, 20, 65, 20, TraceInk.red);
    const valve = PipeTrace(26, 20, 36, 20, TraceInk.red, PidInfo(kind: PidKind.valve));
    const adjacent = PipeTrace(39, 20, 45, 20, TraceInk.red, PidInfo(kind: PidKind.valve));
    final label = PidNote('Membranventil', const Rect.fromLTWH(23, 9, 18, 8));
    final exact = linkPipeRoutes([pipe, valve], [label]);
    expect(exact.last.info.valveType, ValveType.diaphragm);
    expect(exact.first.info.original, isEmpty);
    expect(exact.last.info.noun(false), 'Diaphragm valve');
    expect(
        linkPipeRoutes([pipe, valve, adjacent], [label])
            .every((p) => p.info.valveType == ValveType.unknown),
        isTrue);
    expect(
        linkPipeRoutes([pipe, valve], [PidNote('Diaphragm actuator', label.box)])
            .last
            .info
            .valveType,
        ValveType.unknown);
    final angled = valve.withInfo(const PidInfo(kind: PidKind.valve, valveType: ValveType.angle));
    expect(linkPipeRoutes([pipe, angled], [label]).last.info.valveType, ValveType.angle);
    final bare = PipeMesh([exact.last]);
    for (final drive in [ValveDrive.wheel, ValveDrive.actuator]) {
      final operated =
          valve.withInfo(PidInfo.read({...exact.last.info.toJson(), 'drive': drive.name}));
      expect(PipeMesh([operated]).tubes.length, greaterThan(bare.tubes.length));
    }
  });
  test('8704200 reference profile has the documented shell and total height', () {
    const vessel = PipeTrace(0, 0, 518, 0, TraceInk.symbol, PidInfo(kind: PidKind.vessel));
    final mesh = PipeMesh([vessel]);
    final points = mesh.tubes.expand((s) => [...s.a, ...s.b]).toList();
    final x = points.map((p) => p.x).toList()..sort();
    final z = points.map((p) => p.z).toList()..sort();
    expect(x.last - x.first, closeTo(280, .001));
    expect(z.last - z.first, closeTo(518, .001));
    expect(vessel.info.article, isEmpty);
    expect(vessel.info.equipmentReference, isNull);
  });
  test('photo region rotates with the source and excludes neighbouring text', () {
    final labels = PidPhotoLabels(3, [
      PidNote('N3', const Rect.fromLTRB(.2, .4, .3, .5)),
      PidNote('N11', const Rect.fromLTRB(.5, .4, .6, .5))
    ]);
    expect(labels.within(const Rect.fromLTRB(.18, .38, .32, .52), 3), ['N3']);
    expect(labels.within(const Rect.fromLTRB(.48, .18, .62, .32), 0), ['N3']);
    expect(labels.within(const Rect.fromLTRB(.18, .38, .22, .52), 3), isEmpty);
  });
  test('equal endpoints on a recorded pipe share a miter without a fictitious fitting', () {
    const flow = PidInfo(route: 'HG01', dn: '50');
    const a = PipeTrace(0, 0, 40, 0, TraceInk.red, flow);
    for (final b in [
      const PipeTrace(40, 0, 40, 30, TraceInk.red, flow),
      const PipeTrace(40, 30, 40, 0, TraceInk.red, flow)
    ]) {
      final mesh = PipeMesh([a, b]);
      final outerA = mesh.tubes.singleWhere((s) => s.material == 0 && s.line == a);
      final outerB = mesh.tubes.singleWhere((s) => s.material == 0 && s.line == b);
      final vertices = b.y1 == 0 ? outerB.a : outerB.b;
      for (final v in outerA.b) {
        expect(
            vertices.any((w) =>
                (v.x - w.x).abs() < .00001 &&
                (v.y - w.y).abs() < .00001 &&
                (v.z - w.z).abs() < .00001),
            isTrue);
      }
      expect(mesh.tubes.where((s) => s.material == 1), hasLength(2));
      expect(
          PipeMesh([a, b.withInfo(const PidInfo(route: 'other'))])
              .tubes
              .where((s) => s.material == 1),
          hasLength(4));
    }
  });
  test('instrument line requires a bubble at its end and protects a measured process tube', () {
    final notes = [
      PidNote('TIC', const Rect.fromLTWH(90, 40, 20, 8)),
      PidNote('1234.01', const Rect.fromLTWH(87, 50, 26, 8))
    ];
    const lead = PipeTrace(116, 50, 170, 50, TraceInk.blue);
    const cross = PipeTrace(145, 30, 145, 70, TraceInk.blue);
    expect(
        withControlLeads([lead, cross], notes).where((p) => p.info.kind == PidKind.instrumentLine),
        hasLength(1));
    final tube = lead.withInfo(const PidInfo(outerDiameterMm: 33.7, wallMm: 2));
    expect(withControlLeads([tube], notes).single.info.kind, PidKind.pipe);
  });
  test('DEXPI C01 printed tags and diagram lines remain available for inspection', () {
    final page = readPidDrawing(File('test/fixtures/dexpi_c01/drawing.png').readAsBytesSync());
    final notes =
        (jsonDecode(File('test/fixtures/dexpi_c01/labels.json').readAsStringSync()) as List)
            .cast<Map>()
            .map(PidNote.read)
            .toList();
    final parts = interpretDrawing(page, notes);
    expect(parts.where((p) => p.ink == TraceInk.olive && p.info.kind == PidKind.pipe), isNotEmpty);
    expect(parts.singleWhere((p) => p.info.tag == 'P4711').info.kind, PidKind.pump);
    expect(parts.singleWhere((p) => p.info.tag == 'P4712').info.kind, PidKind.reciprocatingPump);
    expect(parts.singleWhere((p) => p.info.tag == 'T4750').info.kind, PidKind.tank);
    expect(parts.singleWhere((p) => p.info.tag == 'H1007').info.kind, PidKind.plateExchanger);
    expect(parts.singleWhere((p) => p.info.tag == 'H1008').info.kind, PidKind.tubeExchanger);
    final coolingLine = parts.singleWhere((p) => p.info.tag == 'WKa 47130');
    expect((coolingLine.x1 - coolingLine.x2).abs(), lessThan(1));
    expect(coolingLine.info.dn, isEmpty);
    expect(coolingLine.info.original, contains('75HB13 50'));
    expect(parts.any((p) => p.info.routeConflict), isTrue);
    final signal = parts.where((p) => p.info.kind == PidKind.instrumentLine);
    expect(signal, hasLength(4));
    expect(signal.every((p) => p.info.from.contains('4750.03') || p.info.from.contains('4712.02')),
        isTrue);
    expect(parts.where((p) => p.ink == TraceInk.blue && p.info.kind == PidKind.pipe), isEmpty);
    final plate = parts.singleWhere((p) => p.info.tag == 'H1007');
    final faded = img.decodePng(page.preview)!;
    final halfWidth = 9;
    img.fillRect(faded,
        x1: plate.x1.round() - halfWidth + 1,
        x2: plate.x1.round() + halfWidth - 1,
        y1: plate.y1.round() + 3,
        y2: plate.y2.round() - 3,
        color: img.ColorRgb8(255, 255, 255));
    final unreadable = interpretDrawing(
        PidDrawing(page.width, page.height, img.encodePng(faded), page.traces), notes);
    expect(unreadable.singleWhere((p) => p.info.tag == 'H1007').info.kind, PidKind.drawingMark,
        reason: 'The tag and outline alone do not identify a plate construction');
    if (Platform.environment['PID_DEXPI_REPORT'] case final path?) {
      File(path).writeAsStringSync(jsonEncode(parts.map((p) => p.toJson()).toList()));
    }
  });
  test('EVRB uses one manifold with side access and upper cartridges in every view', () {
    const block = PipeTrace(0, 0, 150, 0, TraceInk.symbol, PidInfo(kind: PidKind.evrb));
    final assembly = PipeMesh([block]);
    for (final member in EvrbMember.forVersion(null)) {
      final focused = PipeMesh([block], evrbMember: member);
      final sameMember = assembly.evrbMembers.entries.where((e) => e.value == member);
      expect(focused.tubes.expand((s) => [...s.a, ...s.b]),
          orderedEquals(sameMember.expand((e) => [...e.key.a, ...e.key.b])));
      expect(focused.tubes, isNotEmpty);
      final vertices = focused.tubes.expand((s) => [...s.a, ...s.b]);
      if (member == EvrbMember.sight || member == EvrbMember.filter) {
        expect(vertices.every((p) => p.y <= -24 && p.z < 35), isTrue);
      } else {
        expect(vertices.every((p) => p.z >= 35), isTrue);
      }
    }
    expect(
        assembly.tubes
            .expand((s) => [...s.a, ...s.b])
            .every((p) => p.x.isFinite && p.y.isFinite && p.z.isFinite),
        isTrue);
    expect(assembly.toObj().split('\n').where((l) => l.startsWith('o ')), hasLength(1));
  });
  test('EVRB item numbers select the correct members and keep a single exported block', () {
    for (final version in EvrbVersion.values) {
      const part = PipeTrace(0, 0, 150, 0, TraceInk.symbol, PidInfo(kind: PidKind.evrb));
      final resolved =
          withCatalogNumbers([part], [PidNote(version.code, const Rect.fromLTWH(60, 5, 14, 5))])
              .single;
      final mesh = PipeMesh([resolved]), members = EvrbMember.forVersion(version);
      expect(resolved.info.article, version.code);
      expect(mesh.evrbMembers.values.toSet(), members.toSet());
      expect(mesh.toObj().split('\n').where((s) => s.startsWith('o ')), hasLength(1));
      for (final member in members) {
        final selected = PipeMesh([resolved], evrbMember: member);
        expect(selected.tubes, isNotEmpty);
        expect(selected.evrbMembers.values.toSet(), {member});
      }
      if (version == EvrbVersion.twoPilots) {
        expect(members, [EvrbMember.pilotNo, EvrbMember.pilotNc]);
        expect(members, isNot(contains(EvrbMember.sight)));
      }
      if (version == EvrbVersion.blind) expect(members, isNot(contains(EvrbMember.solenoid)));
      if (version == EvrbVersion.doubleRegulator) {
        expect(members, isNot(contains(EvrbMember.check)));
      }
      final neighbor = PipeTrace(0, 12, 150, 12, TraceInk.symbol, part.info);
      final ambiguous = withCatalogNumbers(
          [part, neighbor], [PidNote(version.code, const Rect.fromLTWH(60, 5, 14, 5))]);
      expect(ambiguous.every((p) => p.info.article.isEmpty), isTrue);
    }
  });
  test('an EVRB envelope is a drawing guide around one manifold, independent from its five members',
      () {
    const t = PipeTrace(0, 0, 64, 0, TraceInk.symbol,
        PidInfo(kind: PidKind.evrb, evidence: Rect.fromLTWH(0, -8, 64, 16)));
    const pipe = PipeTrace(-36, 0, 0, 0, TraceInk.red, PidInfo(kind: PidKind.pipe, dn: '15'));
    final m = PipeMesh([pipe, t], referenceRadius: 1);
    final pts = m.tubes.where((s) => s.line == t).expand((s) => [...s.a, ...s.b]);
    final xs = pts.map((p) => p.x).toList()..sort();
    expect(xs.last - xs.first, closeTo(15, 0.2));
    expect(m.spanGuides, hasLength(2));
    expect(m.spanGuides.first.from.x, 0);
    expect(m.spanGuides.last.to.x, 64);
    expect(m.evrbMembers.values.toSet(), hasLength(5));
    expect(m.toObj().split('\n').where((l) => l.startsWith('l ')), hasLength(2));
    expect(PipeMesh([t], referenceRadius: 1).spanGuides, isEmpty);
  });
  test('choose the orientation with readable engineering labels for faint photographs', () {
    final original = {
      'turns': 0,
      'notes': [
        {'text': '....'},
        {'text': '/ /'}
      ]
    };
    final contrast = {
      'turns': 3,
      'notes': [
        {'text': 'DN 15'},
        {'text': 'HG01-50-ST-28'}
      ]
    };
    expect(bestPidOcrPass([original, contrast]), same(contrast));
    expect(bestPidOcrPass([contrast, contrast]), same(contrast));
    expect(bestPidOcrPass([null, null]), isNull);
  });
  test('a vertical OCR line must not vote against the upright sheet', () {
    Map reading(int turns, bool aligned) => {
          'turns': turns,
          'notes': [
            for (final tag in ['DN 50', 'HG01-50-ST-28', 'TIC', '02.00.12'])
              {'text': tag, 'upright': aligned},
            if (turns == 0) {'text': 'DN 15', 'upright': true},
          ],
        };
    final options = [reading(0, false), reading(3, true), reading(1, false)];
    final page = alignPidOcrExposures([
      {'orientations': options},
      null,
    ]);
    expect(page.first!['turns'], 3);
    expect(page.first!['crosswise'], options);
    expect(page.last, isNull);
    expect(bestPidOcrPass(options)!['turns'], 3);
    expect(bestPidOcrPass([reading(1, false), reading(0, true)])!['turns'], 0);
  });
  test('raw and contrasted readings must share a page orientation before boxes can be merged', () {
    Map pass(int turns, List<String> texts) => {
      'turns': turns, 'notes': [for (final t in texts) {'text': t}]
    };
    final raw = {'orientations':[pass(0,['PIC','27.04.03']), pass(2,['Old','icA'])]};
    final enhanced = {'orientations':[pass(0,['BG 2704']), pass(2,['Old','sIC','15','25'])]};
    final aligned = alignPidOcrExposures([raw, enhanced]);
    expect(aligned.map((p) => p!['turns']),[0,0]);
    expect(aligned.last!['notes'],[{'text':'BG 2704'}]);
    final ordinary = pass(3,['DN 80']);
    expect(alignPidOcrExposures([ordinary,null]),[ordinary,null]);
  });
  test('new drawings use an explicit industry label, preserving ambiguous services', () {
    PidNote note(String s) => PidNote(s, const Rect.fromLTWH(10, 4, 100, 25));
    expect(industryFromLabels([note('PHARMACEUTICAL WATER SYSTEM')]), PidIndustry.pharmaceutical);
    expect(industryFromLabels([note('Kälteanlage NH3')]), PidIndustry.refrigeration);
    expect(industryFromLabels([note('WFI'), note('CIP'), note('Danfoss')]), PidIndustry.general);
    expect(industryFromLabels([note('Pharmaceutical refrigeration system')]), PidIndustry.general);
  });
  test('detached instrument remains inspectable and does not create a pipe or valve', () {
    final blank = PidDrawing(200, 150, img.encodePng(img.Image(width: 200, height: 150)), []);
    final label = PidNote('TIC-204', const Rect.fromLTRB(70, 72, 96, 84));
    final parts =
        interpretDrawing(blank, [label, PidNote('DN50', const Rect.fromLTRB(20, 30, 40, 40))]);
    expect(parts.single.info.kind, PidKind.drawingMark);
    expect(parts.single.info.tag, 'TIC-204');
    expect(parts.single.info.controlMark, isTrue);
    expect(withDrawingMarks(parts, [label]), hasLength(1));
    expect(PipeMesh(parts).tubes, isEmpty);
    expect(PipeMesh(parts).toObj(), contains('p 1'));
  });
  test('a close-up matches only unique compatible items, qualifying nozzle names by equipment', () {
    PipeTrace part(PidKind kind, String tag, {String to = '', String dn = ''}) =>
        PipeTrace(30, 55, 70, 55, TraceInk.symbol, PidInfo(kind: kind, tag: tag, to: to, dn: dn));
    final targets = [
      part(PidKind.nozzle, 'N3', to: 'B1'),
      part(PidKind.nozzle, 'N3', to: 'B2'),
      part(PidKind.valve, '02.00.07', dn: '15'),
      part(PidKind.instrument, '02.00.43'),
      part(PidKind.pump, 'P11'),
      part(PidKind.pump, 'P11')
    ];
    final preview = img.encodePng(img.Image(width: 130, height: 100));
    List<int> ids(List<PipeTrace> source) =>
        matchPidPhoto(targets, PidDrawing(130, 100, preview, source)).map((m) => m.index).toList();
    expect(
        ids([
          part(PidKind.nozzle, 'N3', to: 'B2'),
          part(PidKind.instrument, 'TIC 02.00.43'),
          part(PidKind.pump, 'P11')
        ]),
        [1, 3]);
    expect(ids([part(PidKind.nozzle, 'N3'), part(PidKind.valve, '02.00.07', dn: '25')]), isEmpty);
    expect(ids([part(PidKind.valve, '02.00.07'), part(PidKind.valve, '02.00.07')]), isEmpty);
    expect(ids([part(PidKind.equipment, '02.00.07')]), isEmpty);
  });
  test('vertical OCR stays at its physical line on landscape and portrait pages', () {
    Map pass(int q, List<int> box) => {
          'crosswise': [
            {
              'turns': q,
              'notes': [
                {'text': 'WKa 47130 75HB13 50', 'box': box}
              ]
            }
          ]
        };
    final rotated = crosswisePidLabels(pass(1, [20, 35, 48, 41]), 0, 100, 70);
    final note = PidNote.read(rotated.single);
    expect(note.box, const Rect.fromLTRB(35, 22, 41, 50));
    expect(note.readingTurns, 1);
    final portrait = PidNote.read(crosswisePidLabels(pass(0, [15, 18, 45, 24]), 1, 100, 70).single);
    expect(portrait.box, const Rect.fromLTRB(46, 15, 52, 45));
    expect(portrait.readingTurns, 3);
  });

  test('class and bore are matched to the actual printed DEXPI segment, retaining edits', () {
    final rows =
        readDexpiPipeLabels(File('test/fixtures/dexpi_c01/C01V04-VER.EX01.xml').readAsBytesSync());
    const rect = Rect.fromLTWH(35, 35, 110, 8);
    PipeTrace section(String label, {PidSource source = PidSource.candidate, String dn = ''}) =>
        PipeTrace(
            10,
            52,
            260,
            52,
            TraceInk.olive,
            PidInfo(
                tag: 'MNc 47125',
                route: 'MNc 47125',
                dn: dn,
                original: label,
                source: source,
                evidence: rect));
    final inputs = [
      section('MNc47125 75HB13 50'),
      section('MNc 47125 73HG12 25'),
      section('MNc 47125'),
      section('MNc 47125 73HG12 25', source: PidSource.edited),
      section('MNc 47125 73HG12 25', dn: '100')
    ];
    final matched = matchDexpiPipes(inputs, rows, 'C01.xml');
    expect(matched.keys, orderedEquals([0, 1]));
    expect((matched[0]!.dn, matched[0]!.pipeReference!.id), ('50', 'PipingNetworkSegment-8'));
    expect((matched[1]!.dn, matched[1]!.pipeReference!.id), ('25', 'PipingNetworkSystem-5'));
    expect(matched[0]!.outerDiameterMm, isNull);
    final saved = PidInfo.read(matched[0]!.toJson());
    expect(saved.pipeReference!.pipingClass, '75HB13');
    expect(matchDexpiPipes([inputs[0].withInfo(saved)], rows, 'C01.xml'), isEmpty);
    final duplicate = rows.firstWhere((r) => r.id == 'PipingNetworkSegment-8');
    expect(matchDexpiPipes([inputs[0]], [...rows, duplicate], 'C01.xml'), isEmpty);
  });

  test('two possible printed names on one pipe flag it for review', () {
    final page = PidDrawing(300, 100, img.encodePng(img.Image(width: 300, height: 100)),
        [const PipeTrace(10, 50, 280, 50, TraceInk.olive)]);
    const rect = Rect.fromLTRB(50, 40, 140, 47);
    final info = interpretDrawing(
            page, [PidNote('QSa 47140 75HB13 50', rect), PidNote('OSa 47140 75HB13 50', rect)])
        .single
        .info;
    expect(info.routeConflict, isTrue);
    expect(info.tag, isEmpty);
    expect(info.route, isEmpty);
    expect(info.dn, isEmpty);
    expect(PidInfo.read(info.toJson()).routeConflict, isTrue);
    const row = DexpiPipe('P1', 'QSa 47140 75HB13 50', '50', 'QSa', '75HB13');
    final pipe = page.traces.first.withInfo(info);
    final options = [PidNote('QSa 47140 75HB13 50', rect), PidNote('OSa 47140 75HB13 50', rect)];
    final fixed = matchDexpiPipes([pipe], [row], 'C01.xml', notes: options)[0]!;
    expect((fixed.tag, fixed.dn, fixed.routeConflict), ('QSa 47140', '50', false));
    expect(
        matchDexpiPipes([pipe], [row], 'C01.xml',
            notes: [options.first, PidNote('OSa 47141 75HB13 50', rect)]),
        isEmpty);
    expect(
        matchDexpiPipes([pipe], [row], 'C01.xml',
            notes: [options.first, PidNote(options.last.text, rect.shift(const Offset(0, 20)))]),
        isEmpty);
    const second = DexpiPipe('P2', 'OSa 47140 75HB13 50', '100', 'OSa', '75HB13');
    expect(matchDexpiPipes([pipe], [row, second], 'C01.xml', notes: options), isEmpty);
  });
  test('DEXPI device ports and dimensions stay within the tagged device', () {
    final bytes = File('test/fixtures/dexpi_c01/C01V04-VER.EX01.xml').readAsBytesSync();
    final defs = readDexpiData((bytes, 'C01.xml')).equipment;
    expect(defs, hasLength(5));
    expect(defs.expand((e) => e.data.ports), hasLength(19));
    final h = defs.singleWhere((e) => e.tag == 'H1007').data;
    expect(h.mm(PidMeasure.plateWidth), 1100);
    expect(h.mm(PidMeasure.plateHeight), 850);
    expect(h.ports.map((p) => (p.tag, p.dn)),
        [('N1', '80'), ('N2', '80'), ('N3', '50'), ('N4', '50')]);
    expect(h.ports.first.lines, contains('MNb 47122'));
    final t = defs.singleWhere((e) => e.tag == 'H1008').data;
    expect(t.mm(PidMeasure.tubeLength), 2200);
    expect(t.mm(PidMeasure.plateWidth), isNull);
    expect(defs.singleWhere((e) => e.tag == 'T4750').data.mm(PidMeasure.cylinderLength), 4000);
    const line = PipeTrace(
        0, 0, 100, 0, TraceInk.symbol, PidInfo(kind: PidKind.plateExchanger, tag: 'H1007'));
    final enriched = matchDexpiEquipment([line], defs)[0]!;
    final retained = PidInfo.read(enriched.toJson()).equipmentReference!;
    expect(retained.ports.first.id, 'Nozzle-3');
    final plate = PipeMesh([line.withInfo(enriched)]).tubes.firstWhere((t) => t.material == 8);
    final ys = plate.a.map((a) => a.y).toList()..sort();
    expect((ys.last - ys.first) / (plate.b.first.z - plate.a.first.z), closeTo(1100 / 850, 1e-8));
    expect(matchDexpiEquipment([line.withInfo(enriched)], defs), isEmpty);
    expect(matchDexpiEquipment([line, line], defs), isEmpty);
    expect(matchDexpiEquipment([line], [...defs, defs.first]), isEmpty);
    expect(
        matchDexpiEquipment([line.withInfo(const PidInfo(kind: PidKind.pump, tag: 'H1007'))], defs),
        isEmpty);
    expect(
        matchDexpiEquipment([
          line.withInfo(
              const PidInfo(kind: PidKind.plateExchanger, tag: 'H1007', source: PidSource.edited))
        ], defs),
        isEmpty);
  });
  test('pipe sizes retain explicit metric values and their origins', () {
    final png = img.encodePng(img.Image(width: 300, height: 100));
    final line = const PipeTrace(12, 58, 280, 58, TraceInk.red);
    final page = PidDrawing(300, 100, png, [line]);
    final info = interpretDrawing(
        page, [PidNote('DN 50 Ø60,3 × 2,6 mm', const Rect.fromLTRB(42, 39, 136, 54))]).first.info;
    expect((info.dn, info.dnOrigin, info.outerDiameterMm, info.wallMm), ('50', 'label', 60.3, 2.6));
    final saved = PidInfo.read(info.toJson());
    expect(saved.wallMm, 2.6);
    expect((saved.odOrigin, saved.wallOrigin), ('label', 'label'));
    expect(saved.insideDiameterMm, closeTo(55.1, 1e-8));
    expect(const PidInfo(dn: '50').insideDiameterMm, isNull);
    expect(const PidInfo(outerDiameterMm: 60, wallMm: 30).insideDiameterMm, isNull);
    expect(
        const PidInfo(outerDiameterMm: 60, wallMm: 4, odConflict: true).insideDiameterMm, isNull);
    final legacy = PidInfo.read({'odMm': 48.3, 'wallMm': 1.5, 'source': 'edited'});
    expect((legacy.odOrigin, legacy.wallOrigin), ('', ''));
    expect(legacy.insideDiameterMm, closeTo(45.3, 1e-8));
    final unspecified =
        interpretDrawing(page, [PidNote('60 x 40', const Rect.fromLTRB(42, 39, 126, 54))])
            .first
            .info;
    expect(unspecified.outerDiameterMm, isNull);
    expect(unspecified.dn, isEmpty);
  });
  test('conflicting sizes remain open when a connected pipe has a size', () {
    final page = PidDrawing(300, 100, img.encodePng(img.Image(width: 300, height: 100)), [
      const PipeTrace(10, 60, 150, 60, TraceInk.blue),
      const PipeTrace(150, 60, 280, 60, TraceInk.blue)
    ]);
    final parts = interpretDrawing(page, [
      PidNote('DN50 Ø60,3 × 2 mm', const Rect.fromLTWH(40, 40, 65, 12)),
      PidNote('DN80 Ø88,9 × 4 mm', const Rect.fromLTWH(55, 66, 65, 12)),
      PidNote('DN50', const Rect.fromLTWH(190, 40, 40, 12))
    ]);
    final t = PidInfo.read(parts.first.info.toJson());
    expect(t.dn, isEmpty);
    expect(t.dnOrigin, 'conflict');
    expect(t.odConflict, isTrue);
    expect(t.wallConflict, isTrue);
    expect(t.outerDiameterMm, isNull);
    expect(t.wallMm, isNull);
    expect(parts[1].info.dn, '50');
  });
  test('route continues around elbow; touching different inks and crossing do not join', () {
    const original = PipeTrace(10, 60, 85, 60, TraceInk.red,
        PidInfo(tag: 'HG01-50-ST-28', route: 'HG01-50-ST-28', dn: '50'));
    final parts = linkPipeRoutes([
      original,
      const PipeTrace(85, 60, 85, 95, TraceInk.red),
      const PipeTrace(45, 10, 45, 120, TraceInk.red),
      const PipeTrace(85, 95, 140, 95, TraceInk.ochre)
    ], []);
    expect(parts[1].info.route, original.info.route);
    expect(parts[2].info.route, isNot(original.info.route));
    expect(parts[3].info.route, isNot(original.info.route));
  });
  test('original label and coordinates survive editing and OBJ identifies separate solids', () {
    const valve = PipeTrace(
        80,
        100,
        110,
        100,
        TraceInk.red,
        PidInfo(
            kind: PidKind.valve,
            valveType: ValveType.angle,
            drive: ValveDrive.actuator,
            tag: '02.00.07',
            route: 'N11',
            dn: '15',
            to: 'B1 / N11',
            evidence: Rect.fromLTRB(70, 70, 125, 110)));
    final restored = PipeTrace.read(jsonDecode(jsonEncode(valve.toJson())));
    expect(restored.info.evidence, valve.info.evidence);
    expect(restored.info.drive, valve.info.drive);
    final mesh = PipeMesh([
      valve,
      const PipeTrace(
          110, 100, 135, 100, TraceInk.red, PidInfo(kind: PidKind.nozzle, tag: 'N11', dn: '15'))
    ]);
    final obj = mesh.toObj();
    expect(obj, contains('o valve_02.00.07_DN15'));
    expect(obj, contains('o nozzle_N11_DN15'));
    expect(mesh.tubes.where((t) => t.line == valve).length, greaterThan(5));
    expect(translatePid('Raumtemperatur', true), 'Temperatura pomieszczenia');
    expect(translatePid('Wetterschutzgehäuse', true), contains('Obudowa'));
    expect(translatePid('HG01-50-ST-28', true), isNull);
  });
  test('capped angle valve keeps both ports at the symbol, including a mirrored symbol', () {
    for (final mirrored in [false, true]) {
      final valve = PipeTrace(0, 0, 90, 0, TraceInk.red,
          PidInfo(kind: PidKind.valve, valveType: ValveType.angle, mirrored: mirrored));
      final mesh = PipeMesh([valve]);
      final bores = mesh.tubes.where((s) => s.material == 10).toList();
      expect(bores, hasLength(2));
      Offset center(TubeRing ring) =>
          ring.fold(Offset.zero, (sum, p) => sum + Offset(p.x, p.y)) / ring.length.toDouble();
      final centers = bores.map((solid) => center(solid.a)).toList();
      expect((centers[0] - Offset(45, mirrored ? -45 : 45)).distance, lessThan(.001));
      expect((centers[1] - const Offset(90, 0)).distance, lessThan(.001));
      expect(mesh.tubes.where((solid) => solid.material == 11), isNotEmpty);
    }
  });
  test('an exact compatible VFY-LG code gives the catalog envelope and tapped lug family',(){
    for (final sku in VfyLg.values) {
      final seed=PipeTrace(0,0,sku.faceToFaceMm,0,TraceInk.symbol,
          PidInfo(kind:PidKind.valve,dn:sku.dn.toString()));
      final note=PidNote(sku.code,const Rect.fromLTWH(12,4,23,8));
      final part=withCatalogNumbers([seed],[note]).single;
      expect(part.info.butterflyCatalog,sku);
      expect(part.info.displayedValve,ValveType.butterfly);
      final model=PipeMesh([part],uprightAngleValve:true);
      final points=model.tubes.expand((s)=>[...s.a,...s.b]);
      final z=points.map((p)=>p.z).toList()..sort();
      expect(z.first,closeTo(-sku.belowAxisMm,.01));
      expect(z.last,closeTo(sku.aboveAxisMm,.01));
      final ends=model.tubes.where((s)=>s.material==10 && s.a.length==32)
          .expand((s)=>[...s.a,...s.b]).map((p)=>p.x).toList()..sort();
      expect(ends.first,closeTo(0,.01));
      expect(ends.last,closeTo(sku.faceToFaceMm,.01));
      for(final change in [{'dn':'15'},{'drive':'actuator'},{'valveType':'gate'},{'dnOrigin':'conflict'}]){
        expect(PidInfo.read({...part.info.toJson(),...change}).butterflyCatalog,isNull);
      }
      expect(withCatalogNumbers([seed,seed],[note]).every((p)=>p.info.article.isEmpty),isTrue);
    }
    expect(const PidInfo(kind:PidKind.valve,valveType:ValveType.butterfly,dn:'150').butterflyCatalog,isNull);
  });
  test(
      'catalog number preserves real angle valve ratios; a conflicting DN never selects that variant',
      () {
    for (final (code, height) in [('148B5200', 161), ('148B5035', 188)]) {
      const seed = PipeTrace(0, 0, 90, 0, TraceInk.symbol, PidInfo(kind: PidKind.valve, dn: '15'));
      final part =
          withCatalogNumbers([seed], [PidNote(code, const Rect.fromLTWH(20, 4, 20, 8))]).single;
      expect(part.info.sva?.code, code);
      expect(part.info.displayedValve, ValveType.angle);
      final mesh = PipeMesh([part], uprightAngleValve: true);
      final points = mesh.tubes.expand((s) => [...s.a, ...s.b]);
      final zs = points.map((p) => p.z).toList()..sort();
      expect(zs.last - zs.first, closeTo(height, .001));
      expect(PidInfo.read({...part.info.toJson(), 'dn': '25'}).sva, isNull);
      expect(PidInfo.read({...part.info.toJson(), 'drive': 'actuator'}).sva, isNull);
    }
    expect(const PidInfo(kind: PidKind.valve, dn: '15').sva, isNull);
  });
  test('monochrome drawing connects both sides of valve and excludes equipment walls', () {
    final drawing = readPidDrawing(File('test/fixtures/pid_monochrome.png').readAsBytesSync());
    final notes = [
      PidNote('CW12-40-LN-03', const Rect.fromLTRB(196, 397, 348, 412)),
      PidNote('11.24.06', const Rect.fromLTRB(406, 341, 469, 353)),
      PidNote('V2', const Rect.fromLTRB(763, 188, 789, 204)),
      PidNote('N7', const Rect.fromLTRB(690, 365, 713, 380)),
      PidNote('DN 40', const Rect.fromLTRB(690, 387, 737, 399)),
    ];
    final parts = interpretDrawing(drawing, notes);
    expect(parts.where((p) => p.info.kind == PidKind.pipe), hasLength(3));
    expect(parts.where((p) => p.info.kind == PidKind.valve), hasLength(1));
    final pipe = parts.singleWhere((p) => p.info.tag == 'CW12-40-LN-03');
    final valve = parts.singleWhere((p) => p.info.tag == '11.24.06');
    expect((pipe.info.to, pipe.info.dn), ('V2 / N7', '40'));
    expect((valve.info.route, valve.info.dn), (pipe.info.route, '40'));
    expect(translatePid('Reaumtemperatur', true), 'Temperatura pomieszczenia');
    expect(translatePid('XX-40-VV', true), isNull);
  });
  test('reviewed route reaches the correct nozzle, separator and temperature instrument', () {
    final source = jsonDecode(File('assets/pid/reviewed_sheet.json').readAsStringSync());
    final parts = (source['parts'] as List).map((row) => PipeTrace.read(row)).toList();
    final routes = PidRoutes(parts);
    const id = 'HG01-50-ST-28';
    final included = routes.partsOf(id);
    expect(included.where((p) => p.info.kind == PidKind.pipe), hasLength(5));
    expect(included.where((p) => p.info.kind != PidKind.pipe).map((p) => p.info.tag),
        unorderedEquals(['B1', 'N3', '02.00.43']));
    expect(routes.forPart(parts.singleWhere((p) => p.info.tag == 'B1')),
        unorderedEquals([id, 'B1 / N5', 'B1 / N11', 'B1 / N1', 'B1 / N2']));
    for (final (port, valve) in [('N5', '02.00.18'), ('N11', '02.00.07')]) {
      final branch = routes.partsOf('B1 / $port');
      expect(branch.where((p) => p.info.kind != PidKind.pipe).map((p) => p.info.tag),
          unorderedEquals([port, valve, 'B1']));
      expect(branch.where((p) => p.info.kind == PidKind.pipe).single.info.dn, '15');
    }
    final duplicate = parts.singleWhere((p) => p.info.tag == 'B1');
    final ambiguous = PidRoutes([...parts, duplicate.withInfo(duplicate.info)]).partsOf(id);
    expect(ambiguous.where((p) => ['B1', 'N3'].contains(p.info.tag)), isEmpty);
  });
  test('upper B1 connections stay on their own side of the original separator symbol', () {
    final ref = jsonDecode(File('assets/pid/reviewed_sheet.json').readAsStringSync()) as Map;
    final parts = (ref['parts'] as List).cast<Map>().map(PipeTrace.read).toList(),
        route = PidRoutes(parts);
    final vessel = parts.singleWhere((p) => p.info.tag == 'B1');
    final box = vessel.info.evidence!;
    for (final (port, dn, right) in [('N1', '50', true), ('N2', '20', false)]) {
      final id = 'B1 / $port',
          network = route.partsOf(id),
          nozzle = network.singleWhere((p) => p.info.kind == PidKind.nozzle);
      expect((nozzle.info.tag, nozzle.info.dn), (port, dn));
      expect(network.where((p) => p.info.kind == PidKind.oilSeparator).single, vessel);
      final mesh = PipeMesh(network), neck = mesh.tubes.firstWhere((t) => t.line == nozzle);
      final xs = [...neck.a, ...neck.b].map((v) => v.x);
      final edge = right ? box.right : box.left;
      expect(xs.reduce((a, b) => a < b ? a : b), lessThanOrEqualTo(edge));
      expect(xs.reduce((a, b) => a > b ? a : b), greaterThanOrEqualTo(edge));
      for (final t in network.where((p) => p.info.kind == PidKind.pipe)) {
        expect(right ? t.x1 >= box.right : t.x1 <= box.left, isTrue);
      }
      if (right) {
        expect(network.any((p) => p.info.tag == '02.00.02' && p.info.valveType == ValveType.angle),
            isTrue);
      } else {
        expect(
            network.any((p) => p.info.kind == PidKind.drawingMark && p.info.tag.isEmpty), isTrue);
      }
    }
    final branch = route.partsOf('B1 / N1');
    expect(branch.where((p) => p.info.kind == PidKind.evrb), hasLength(1));
    final control = branch.singleWhere((p) => p.info.tag == '02.00.02');
    expect(control.info.drive, ValveDrive.actuator);
    final upstream = branch.singleWhere((p) => p.info.tag == '02.00.20');
    expect(upstream.info.valveType, ValveType.angle);
    expect(upstream.info.article, isEmpty);
    final bridge = branch.singleWhere((p) => p.info.kind == PidKind.pipe && p.info.to == 'EVRB');
    expect(bridge.info.dn, '15');
    expect(bridge.x1, upstream.x2);
    expect(bridge.x2, branch.singleWhere((p) => p.info.kind == PidKind.evrb).x1);
    for (final tag in ['02.00.04', '02.00.11']) {
      final p = parts.singleWhere((p) => p.info.tag == tag);
      expect(p.info.kind, PidKind.drawingMark);
      expect(p.info.from, 'B1');
      expect(p.info.route, isEmpty);
    }
  });
  test('B1 revision four preserves moved branches, photos and a deleted original vessel', () async {
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('pid-b1-r4-');
    await databaseFactory.setDatabasesPath(dir.path);
    final owner = await LocalRecordOwner.capture(), db = await PidStore.db(owner);
    const id = '$reviewedSheetHash-sheet-v1';
    final png = img.encodePng(img.Image(width: 10, height: 10));
    final j = jsonDecode(File('assets/pid/reviewed_sheet.json').readAsStringSync()) as Map;
    final rows = (j['parts'] as List).cast<Map>();
    final vessel = PipeTrace.read(rows.singleWhere((r) => r['tag'] == 'B1'));
    final oldPipe =
        PipeTrace.read({'line': rows[25]['previousLine'], 'ink': 'red', 'source': 'reviewed'});
    final edited =
        oldPipe.withInfo(const PidInfo(source: PidSource.edited, tag: 'moje oznaczenie'));
    try {
      for (final (hasVessel, line, expectedN1) in [
        (true, oldPipe, 1),
        (true, edited, 0),
        (false, edited, 0)
      ]) {
        await PidStore.put(
            PidProject(id, 'foto', PidDrawing(1024, 473, png, [if (hasVessel) vessel, line]), [],
                'reviewed'),
            owner);
        await db.update('drawings', {'reviewRevision': 3}, where: 'id=?', whereArgs: [id]);
        await PidStore.savePhoto(id, line, png, owner);
        final after = (await PidStore.get(id, owner))!.drawing.traces;
        expect(after.where((p) => p.info.tag == 'N1'), hasLength(expectedN1));
        expect(after.where((p) => p.info.tag == 'N2'), hasLength(hasVessel ? 1 : 0));
        final p = after.firstWhere((p) => p.info.kind == PidKind.pipe);
        expect((await PidStore.photo(id, p, owner))!.$1, png);
        expect((await PidStore.get(id, owner))!.drawing.traces, hasLength(after.length));
        await db.delete('detail_photos', where: 'drawing=?', whereArgs: [id]);
      }
    } finally {
      await db.close();
      await dir.delete(recursive: true);
    }
  });
  test('the owner close-up identifies nine B1 nozzle labels and keeps four untraced', () {
    final j = jsonDecode(File('assets/pid/reviewed_sheet.json').readAsStringSync()) as Map;
    final b = PipeTrace.read((j['parts'] as List).cast<Map>().singleWhere((r) => r['tag'] == 'B1'));
    final ref = b.info.equipmentReference!;
    expect(ref.fromPhoto, isTrue);
    expect(ref.file, '1000024226.jpg');
    final ports = {for (final n in ref.ports) n.tag: n};
    expect(ports, hasLength(9));
    for (final (key, dn) in [('N6', '15'), ('N7', '15'), ('N8b', '15'), ('N10', '32')]) {
      expect(ports[key]!.dn, dn);
      expect(ports[key]!.lines, isEmpty);
    }
    expect(ports['N3']!.lines, ['HG01-50-ST-28']);
  });
  test('the neck of a named reviewed nozzle meets its representative shell', () {
    const b1 = PipeTrace(411.6, 165.67, 463.6, 165.67, TraceInk.symbol,
        PidInfo(kind: PidKind.oilSeparator, tag: 'B1', source: PidSource.reviewed));
    const port = PipeTrace(455.0, 154.0, 457.1, 154.0, TraceInk.symbol,
        PidInfo(kind: PidKind.nozzle, tag: 'N5', to: 'B1', dn: '15', source: PidSource.reviewed));
    double minimum(List<PipeTrace> scene) => PipeMesh(scene)
        .tubes
        .where((s) => identical(s.line, port))
        .expand((s) => [...s.a, ...s.b])
        .map((p) => p.x)
        .reduce((a, b) => a < b ? a : b);
    expect(minimum([b1, port]), lessThan(442.5));
    expect(minimum([port]), 455);
    expect(minimum([b1, b1.withInfo(b1.info), port]), 455);
  });
  test('a pipe running along a vessel or shared by two frames has no inferred endpoint', () {
    const frame = Rect.fromLTRB(50, 50, 100, 100);
    const touches = PipeTrace(75, 104, 75, 135, TraceInk.monochrome);
    const tangent = PipeTrace(10, 102, 75, 102, TraceInk.monochrome);
    expect(
        withEquipmentEnds([touches, tangent], [('V3', frame)]).map((p) => p.info.to), ['V3', '']);
    expect(withEquipmentEnds([touches], [('V3', frame), ('V4', frame)]).single.info.to, isEmpty);
  });
  test(
      'independent pharmaceutical loop preserves pump ports and dimensions, removes vessel outline',
      () {
    final page = readPidDrawing(File('test/fixtures/pid_pharma_water.png').readAsBytesSync());
    final notes = [
      PidNote('PHARMACEUTICAL WATER SYSTEM', const Rect.fromLTWH(34, 28, 480, 20)),
      PidNote('P-101', const Rect.fromLTRB(326, 328, 369, 340)),
      PidNote('Centrifugal pump', const Rect.fromLTRB(291, 430, 410, 444)),
      PidNote('PW01-40-SS-100', const Rect.fromLTRB(55, 358, 191, 371)),
      PidNote('DN 40', const Rect.fromLTRB(105, 407, 151, 419)),
      PidNote('OD 48.3x 1.5 mm', const Rect.fromLTRB(442, 357, 568, 369)),
      PidNote('V3', const Rect.fromLTRB(843, 203, 864, 217))
    ];
    final parts = interpretDrawing(page, notes),
        pump = parts.singleWhere((p) => p.info.kind == PidKind.pump);
    expect(pump.info.tag, 'P-101');
    expect(pump.info.from, 'PW01-40-SS-100');
    expect(pump.info.to, isNot(pump.info.from));
    final routes = PidRoutes(parts);
    expect(routes.forPart(pump), unorderedEquals([pump.info.from, pump.info.to]));
    final vessel = parts.singleWhere((p) => p.info.tag == 'V3');
    expect(routes.forPart(vessel), [pump.info.to]);
    expect(routes.partsOf(pump.info.from), isNot(contains(vessel)));
    expect(parts.where((p) => p.info.kind == PidKind.pipe), hasLength(4));
    expect(parts.singleWhere((p) => p.info.tag == 'V3').info.kind, PidKind.equipment);
    expect(parts.singleWhere((p) => p.info.outerDiameterMm == 48.3).info.wallMm, 1.5);
    expect(parts.where((p) => p.info.kind == PidKind.drawingMark), isEmpty);
    expect(industryFromLabels(notes), PidIndustry.pharmaceutical);
    final cleared = img.decodePng(page.preview)!;
    img.fillRect(cleared, x1: 326, y1: 362, x2: 390, y2: 417, color: img.ColorRgb8(255, 255, 255));
    final blank = PidDrawing(page.width, page.height, img.encodePng(cleared), page.traces);
    final unresolved = interpretDrawing(blank, notes);
    expect(unresolved.where((p) => p.info.kind == PidKind.pump), isEmpty);
    expect(unresolved.where((p) => p.info.tag == 'P-101').single.info.kind, PidKind.drawingMark);
  });
  test('valve label OCR preserves damaged text without inventing an equipment number', () {
    const valve = PipeTrace(100, 80, 130, 80, TraceInk.monochrome, PidInfo(kind: PidKind.valve));
    PidInfo read(String raw) =>
        withValveTags([valve], [PidNote(raw, const Rect.fromLTWH(87, 47, 49, 15))]).single.info;
    expect(read('XV-101').tag, 'XV-101');
    expect(read('XV-IOI').tag, isEmpty);
    expect(read('XV-IOI').original, 'XV-IOI');
    expect(read('DN50').tag, isEmpty);
  });
  test('a repeated, punctuated identifier beats one weak OCR echo but not a different printed tag',
      () {
    final clear = [(text: '42.17.08', pass: 0), (text: '42.17.08', pass: 1)];
    expect(agreedPumpTag([clear.first, clear.first]), isNull);
    expect(agreedPumpTag([...clear, (text: '421708', pass: 2)]), '42.17.08');
    expect(agreedPumpTag([...clear, (text: '421108', pass: 2)]), '42.17.08');
    expect(agreedPumpTag([...clear, (text: '42.11.08', pass: 2)]), isNull);
    expect(agreedPumpTag([...clear, (text: '421108', pass: 2), (text: '421108', pass: 3)]), isNull);
  });
  test('import and reopen an unregistered BG27 export without substituting the reviewed sheet',
      () async {
    final dir = Directory.systemTemp.createTempSync('pid-raw-import-');
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await databaseFactory.setDatabasesPath(dir.path);
    try {
      final file = File(Platform.environment['PID_VARIANT_FILE']!);
      final bytes = file.readAsBytesSync();
      expect(sha256.convert(bytes).toString(), isNot(reviewedPumpGroupHash));
      final p = await scanPid(bytes, file.uri.pathSegments.last);
      expect(p.origin, 'ocr');
      final pumps = p.drawing.traces.where((p) => p.info.kind == PidKind.pump).toList();
      final labels = pumps.map((p) => p.info.tag).toList()..sort();
      if (Platform.environment['PID_SHEET_OUTPUT'] case final String out) {
        File('$out/odczyt-${file.uri.pathSegments.last}.json').writeAsStringSync(jsonEncode({
          'source': p.origin,
          'pumps': [for (final pump in pumps) pump.toJson()]
        }));
      }
      expect(pumps, hasLength(3));
      for (final tag in labels.where((v) => v.isNotEmpty)) {
        expect({'27.04.03', '27.04.13', '27.04.23'}, contains(tag));
      }
      if (file.uri.pathSegments.last == 'repacked.jpg') {
        expect(labels, ['27.04.03', '27.04.13', '27.04.23']);
      }
      expect(labels.where((v) => v.isNotEmpty), isNotEmpty);
      final saved = await PidStore.get(p.id);
      expect(saved!.drawing.traces.where((t) => t.info.kind == PidKind.pump).map((p) => p.info.tag),
          pumps.map((p) => p.info.tag));
    } finally {
      await (await PidStore.db()).close();
      await dir.delete(recursive: true);
    }
  },
      skip: Platform.environment['PID_VARIANT_FILE'] == null,
      timeout: const Timeout(Duration(minutes: 3)));
  test('ambiguous automatic valve identifiers remain drawing labels', () {
    PipeTrace valve(double x, String tag, {PidSource source = PidSource.candidate}) => PipeTrace(
        x, 10, x + 5, 10, TraceInk.red, PidInfo(kind: PidKind.valve, tag: tag, source: source));
    final parts = clearAmbiguousValveTags([
      valve(4, '27.04.23'),
      valve(14, '27.04.23'),
      valve(24, '27.04.24'),
      valve(34, '27.04.25', source: PidSource.edited),
      valve(45, '27.04.25')
    ]);
    expect(parts.map((p) => p.info.tag), ['', '', '27.04.24', '27.04.25', '']);
  });
  test('source caption strips recover photographed pump identifiers without a reference file',
      () async {
    final file = File(Platform.environment['PID_PUMP_FILE']!);
    final bytes = file.readAsBytesSync(), drawing = readPidDrawing(bytes);
    final result = await readPidWords(bytes, drawing);
    expect(result?['turns'], 0);
    final notes = (result!['notes'] as List).cast<Map>().map(PidNote.read).toList();
    final rough = interpretDrawing(drawing, notes);
    final refined = await readPumpCaptions(rough, notes, bytes, drawing.width, drawing.height);
    final pumps = refined.parts.where((p) => p.info.kind == PidKind.pump).toList();
    expect(pumps.where((p) => p.info.tag.isNotEmpty).map((p) => p.info.tag).toSet(),
        {'27.04.03', '27.04.13', '27.04.23'});
    expect(pumps.every((p) => p.info.source == PidSource.candidate), isTrue);
  },
      skip: Platform.environment['PID_PUMP_FILE'] == null,
      timeout: const Timeout(Duration(minutes: 2)));
  test('empty rotor lettering is allowed when both original pump chevrons are visible', () {
    final sheet = img.Image(width: 150, height: 150);
    final black = img.ColorRgb8(0, 0, 0);
    img.fill(sheet, color: img.ColorRgb8(255, 255, 255));
    void line(int x1, int y1, int x2, int y2) =>
        img.drawLine(sheet, x1: x1, y1: y1, x2: x2, y2: y2, color: black);
    img.drawCircle(sheet, x: 75, y: 75, radius: 14, color: black);
    line(75, 22, 75, 61);
    line(89, 75, 105, 75);
    final feed = [PipeTrace(75, 22, 75, 60, TraceInk.red)];
    final empty = withFlangedPumpSymbols(feed, [], sheet);
    expect(empty.where((p) => p.info.kind == PidKind.pump), isEmpty);
    line(61, 75, 75, 61);
    line(75, 61, 89, 75);
    final marked = withFlangedPumpSymbols(feed, [], sheet);
    expect(marked.where((p) => p.info.kind == PidKind.pump), hasLength(1));
  });
  test('angular-port pumps on the BG27 raster without a reviewed manifest', () {
    final bytes = File(Platform.environment['PID_PUMP_FILE']!).readAsBytesSync();
    final d = readPidDrawing(bytes);
    final parts = interpretDrawing(d, [
      PidNote('27.04.23', const Rect.fromLTRB(550, 419, 579, 427)),
      PidNote('27.04.15', const Rect.fromLTRB(425, 429, 454, 436)),
      PidNote('2704 15', const Rect.fromLTRB(463, 306, 495, 314))
    ]);
    final pumps = parts.where((t) => t.info.kind == PidKind.pump).toList();
    expect(pumps, hasLength(3));
    expect(pumps.where((p) => p.info.tag.isEmpty), hasLength(2));
    expect(pumps.singleWhere((p) => p.info.tag == '27.04.23').info.evidence!.center.dx,
        closeTo(564, 4));
    expect(parts.where((t) => t.info.kind == PidKind.valve && t.info.tag == '27.04.23'), isEmpty);
    for (final angle in [90, 180, 270]) {
      final turned = img.copyRotate(img.decodePng(d.preview)!, angle: angle);
      final rotated = readPidDrawing(img.encodePng(turned));
      final hits = withFlangedPumpSymbols(rotated.traces, [], turned)
          .where((p) => p.info.kind == PidKind.pump)
          .toList();
      expect(hits, hasLength(3), reason: 'symbol axes rotated $angle degrees');
    }
    // A closed circle at the same pipe end is insufficient on its own.
    final raster = img.decodePng(d.preview)!;
    for (final pump in pumps) {
      final x = ((pump.x1 + pump.x2) / 2).round(), y = ((pump.y1 + pump.y2) / 2).round();
      final radius = (pump.length / 2).round();
      img.fillCircle(raster, x: x, y: y, radius: radius - 2, color: img.ColorRgb8(240, 240, 240));
    }
    expect(
        withFlangedPumpSymbols(d.traces, [], raster)
            .where((p) => p.info.kind == PidKind.pump)
            .map((p) => ((p.x1 + p.x2) / 2, (p.y1 + p.y2) / 2, p.length)),
        isEmpty,
        reason: 'Erased pump interiors ${pumps.map((p) => (p.x1, p.y1, p.x2, p.y2))}');
  }, skip: Platform.environment['PID_PUMP_FILE'] == null);
  test('local OCR on source photo independent of reviewed manifest', () async {
    final file = File(Platform.environment['PID_REVIEW_FILE']!);
    final d = readPidDrawing(file.readAsBytesSync());
    final o = await readPidWords(file.readAsBytesSync(), d);
    expect(o, isNotNull);
    final turns = o!['turns'] as int;
    final notes = (o['notes'] as List).cast<Map>().map(PidNote.read).toList();
    final upright = orientDrawing((d, turns));
    final traces = interpretDrawing(upright, notes);
    final text = notes.map((n) => n.text).join(' | ');
    final evidence = Platform.environment['PID_OCR_REPORT'];
    if (evidence != null) {
      await File(evidence).writeAsString(jsonEncode({
        'notes': notes.map((n) => n.json()).toList(),
        'words': text,
        'elements': traces.map((t) => t.toJson()).toList()
      }));
    }
    if (file.uri.pathSegments.last == '1000024226.jpg') {
      expect(turns, 3);
      final pipe = traces.singleWhere((p) => p.info.tag == 'HG01-50-ST-28');
      expect((pipe.info.dn, pipe.info.to), ('50', 'B1 / N3'));
      final valve =
          traces.singleWhere((p) => p.info.tag == '02.00.07' && p.info.kind == PidKind.valve);
      expect((valve.info.valveType, valve.info.dn, valve.info.to),
          (ValveType.angle, '15', 'B1 / N11'));
      expect(pipe.info.route, isNot(valve.info.route));
      expect(
          traces
              .singleWhere((t) => t.info.kind == PidKind.instrument && t.info.tag == 'TIC 02.00.43')
              .info
              .to,
          pipe.info.tag);
      final assembly = traces.singleWhere((t) => t.info.kind == PidKind.evrb);
      expect(assembly.info.evidence!.contains(const Offset(330, 430)), isTrue);
      final mesh = PipeMesh([assembly]);
      expect(mesh.evrbMembers.values.toSet(), hasLength(5));
      expect(mesh.toObj().split('\n').where((l) => l.startsWith('o ')), hasLength(1));
      final clean = img.decodePng(upright.preview)!;
      // Removing the group enclosure keeps the five symbols independent.
      img.fillRect(clean, x1: 487, y1: 360, x2: 509, y2: 455, color: img.ColorRgb8(230, 230, 230));
      expect(withEvrbAssemblies(upright, clean).where((t) => t.info.kind == PidKind.evrb), isEmpty);
      expect(valve.info.source, PidSource.candidate);
    }
    if (file.uri.pathSegments.last == 'pid_pharma_water.png') {
      expect(industryFromLabels(notes), PidIndustry.pharmaceutical);
      expect(traces.singleWhere((p) => p.info.tag == 'P-101').info.kind, PidKind.pump);
      expect(traces.singleWhere((p) => p.info.outerDiameterMm == 48.3).info.wallMm, 1.5);
    }
    expect(notes, isNotEmpty);
    expect(traces, isNotEmpty);
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: Platform.environment['PID_REVIEW_FILE'] == null);
  test('saved assembly is added once and stays deleted after a user removes it', () async {
    final photo = File(Platform.environment['PID_REVIEW_FILE']!).readAsBytesSync();
    final drawing = orientDrawing((readPidDrawing(photo), 3));
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = Directory.systemTemp.createTempSync('pid-assembly-migration-');
    await databaseFactory.setDatabasesPath(root.path);
    try {
      final owner = await LocalRecordOwner.capture(), db = await PidStore.db();
      await PidStore.put(PidProject('old-evrb', 'existing.jpg', drawing, [], 'ocr'), owner);
      await db.update('drawings', {'assemblyScan': 0}, where: 'id=?', whereArgs: ['old-evrb']);
      final restored = (await PidStore.get('old-evrb', owner))!;
      expect(restored.drawing.traces.where((p) => p.info.kind == PidKind.evrb), hasLength(1));
      await PidStore.edit(restored.id,
          restored.drawing.traces.where((p) => p.info.kind != PidKind.evrb).toList(), owner);
      final reopened = (await PidStore.get(restored.id, owner))!;
      expect(reopened.drawing.traces.where((p) => p.info.kind == PidKind.evrb), isEmpty);
    } finally {
      await (await PidStore.db()).close();
      await root.delete(recursive: true);
    }
  }, skip: !(Platform.environment['PID_REVIEW_FILE'] ?? '').endsWith('1000024226.jpg'));
  test(
      'version four migrates and reimporting the original restores only the registered detail image',
      () async {
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final folder = Directory.systemTemp.createTempSync('pid-v4-');
    await databaseFactory.setDatabasesPath(folder.path);
    final owner = await LocalRecordOwner.capture();
    final path = (await PidStore.db(owner)).path;
    await (await PidStore.db(owner)).close();
    await databaseFactory.deleteDatabase(path);
    final old = await openDatabase(path,
        version: 4,
        onCreate: (db, _) => db.execute(
            'CREATE TABLE drawings(id TEXT PRIMARY KEY,name TEXT,w INTEGER,h INTEGER,image BLOB,parts TEXT,notes TEXT,origin TEXT,updated INTEGER,assemblyScan INTEGER,industry TEXT,markScan INTEGER)'));
    final page = img.Image(width: 1300, height: 695);
    img.fill(page, color: img.ColorRgb8(245, 245, 245));
    img.fillRect(page, x1: 40, y1: 50, x2: 400, y2: 265, color: img.ColorRgb8(150, 20, 10));
    final bytes = img.encodePng(page), id = sha256.convert(bytes).toString();
    final low = orientDrawing((readPidDrawing(bytes), 3));
    const part =
        PipeTrace(10, 50, 140, 50, TraceInk.manual, PidInfo(dn: '80', source: PidSource.edited));
    await old.insert('drawings', {
      'id': id,
      'name': 'old.png',
      'w': low.width,
      'h': low.height,
      'image': low.preview,
      'parts': jsonEncode([part.toJson()]),
      'notes': '[]',
      'origin': 'ocr',
      'updated': 1,
      'assemblyScan': 1,
      'industry': 'pharmaceutical',
      'markScan': 0
    });
    await old.close();
    try {
      final upgraded = (await PidStore.get(id, owner))!;
      expect(upgraded.drawing.detail, isNull);
      final restored = await scanPid(bytes, 'new name.png');
      expect(restored.drawing.traces.single.info.dn, '80');
      expect(restored.name, 'old.png');
      expect(restored.industry, PidIndustry.pharmaceutical);
      final detail = img.decodePng(restored.drawing.detail!)!;
      expect((detail.width, detail.height), (695, 1300));
      expect(detail.getPixel(120, 1150).r, 150);
      expect(detail.getPixel(550, 140).r, 245);
      await PidStore.savePhoto(id, part, bytes, owner);
      await PidStore.turnPhoto(id, part, 3, owner);
      final corrected = part.withInfo(const PidInfo(dn: '100'));
      expect((await PidStore.photo(id, corrected, owner))!.$2, 3);
      expect(await PidStore.photo('different project', corrected, owner), isNull);
      const focus = Rect.fromLTRB(.2, .3, .8, .46);
      expect(await PidStore.focusPhoto(id, part, bytes, focus, owner), isTrue);
      await (await PidStore.db(owner)).close();
      expect((await PidStore.photo(id, corrected, owner))!.$3, focus);
      expect(rotatePhotoRegion(rotatePhotoRegion(focus, 3), -3).left, closeTo(focus.left, 1e-9));
      await PidStore.savePhoto(id, part, Uint8List.fromList([1, 2, 3]), owner);
      expect(await PidStore.focusPhoto(id, part, bytes, focus, owner), isFalse);
      expect((await PidStore.photo(id, corrected, owner))!.$3, isNull);
      const area = Rect.fromLTRB(.1, .2, .3, .4);
      final key = PidStore.sourceRegionKey(area);
      await PidStore.addSourceRegion(id, area, owner);
      await PidStore.addSourceRegion(id, area, owner);
      expect(await PidStore.sourceRegions(id, owner), [area]);
      await PidStore.savePhoto(id, null, bytes, owner, area: key);
      await PidStore.savePhoto(id, null, Uint8List.fromList([8]), owner);
      expect((await PidStore.photo(id, null, owner, area: key))!.$1, bytes);
      expect((await PidStore.photo(id, null, owner))!.$1, [8]);
      expect(await PidStore.photoAnchors(id, owner), {PidStore.photoAnchor(part)});
      await PidStore.removeSourceRegion(id, area, owner);
      expect(await PidStore.photo(id, null, owner, area: key), isNull);
      expect(await PidStore.sourceRegions(id, owner), isEmpty);
      await expectLater(PidStore.savePhoto(id, null, bytes, owner, area: key), throwsStateError);
    } finally {
      await (await PidStore.db(owner)).close();
      await folder.delete(recursive: true);
    }
  });
  test('review revision preserves user edits and deleted control points', () async {
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final folder = Directory.systemTemp.createTempSync('pid-revision-');
    await databaseFactory.setDatabasesPath(folder.path);
    final owner = await LocalRecordOwner.capture(), db = await PidStore.db(owner);
    final ref = jsonDecode(File('assets/pid/reviewed_sheet.json').readAsStringSync()) as Map;
    final id = '$reviewedSheetHash-sheet-v1';
    final updated = (ref['parts'] as List)
        .cast<Map>()
        .map(PipeTrace.read)
        .where((t) => t.info.controlMark && t.info.source == PidSource.reviewed)
        .toList();
    expect(updated.length, 2);
    final parts = updated
        .map((t) => t.withInfo(
            PidInfo.read({...t.info.toJson(), 'source': 'candidate', 'tag': '', 'original': ''})))
        .toList();
    final d = PidDrawing(1024, 473, img.encodePng(img.Image(width: 2, height: 2)), parts);
    try {
      await PidStore.put(PidProject(id, 'older.jpg', d, [], 'reviewed'), owner);
      await db.update('drawings', {'reviewRevision': 1}, where: 'id=?', whereArgs: [id]);
      expect((await PidStore.get(id, owner))!.drawing.traces.map((t) => t.info.tag),
          ['TIC 90.01.00', '92.01.11']);
      await PidStore.edit(
          id,
          [
            parts.first.withInfo(
                PidInfo.read({...parts.first.info.toJson(), 'source': 'edited', 'tag': 'OWNER-15'}))
          ],
          owner);
      await db.update('drawings', {'reviewRevision': 1}, where: 'id=?', whereArgs: [id]);
      expect((await PidStore.get(id, owner))!.drawing.traces.single.info.tag, 'OWNER-15');
    } finally {
      await db.close();
      await folder.delete(recursive: true);
    }
  });
  test('B1 update transfers close-ups and preserves personally edited or removed branches',
      () async {
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final folder = Directory.systemTemp.createTempSync('pid-b1-');
    await databaseFactory.setDatabasesPath(folder.path);
    final owner = await LocalRecordOwner.capture(), db = await PidStore.db(owner);
    const id = '$reviewedSheetHash-sheet-v1';
    final png = img.encodePng(img.Image(width: 10, height: 10));
    final old = [
      const PipeTrace(
          437.6, 154.465, 472.8, 154.465, TraceInk.red, PidInfo(source: PidSource.reviewed)),
      const PipeTrace(412.8, 168.871, 421.6, 168.871, TraceInk.symbol,
          PidInfo(kind: PidKind.nozzle, tag: 'N3', source: PidSource.reviewed)),
      const PipeTrace(404, 154.465, 404, 162.469, TraceInk.symbol,
          PidInfo(kind: PidKind.valve, tag: 'USER', source: PidSource.edited)),
      const PipeTrace(
          437.6, 132.856, 437.6, 153.665, TraceInk.red, PidInfo(source: PidSource.reviewed)),
    ];
    try {
      await PidStore.put(
          PidProject(id, 'old.jpg', PidDrawing(1024, 473, png, old), [], 'reviewed'), owner);
      await db.update('drawings', {'reviewRevision': 2}, where: 'id=?', whereArgs: [id]);
      await PidStore.savePhoto(id, old[1], png, owner);
      await PidStore.turnPhoto(id, old[1], 3, owner);
      final upgraded = (await PidStore.get(id, owner))!.drawing.traces;
      expect(upgraded.where((p) => p.info.tag == '02.00.18'), hasLength(1));
      expect(upgraded.where((p) => p.info.tag == 'N5'), hasLength(1));
      expect(upgraded.any((p) => p.info.tag == '02.00.07'), isFalse);
      expect(upgraded.any((p) => p.info.tag == 'N11'), isFalse);
      expect(upgraded.singleWhere((p) => p.info.tag == 'USER').y1, old[2].y1);
      final nozzle = upgraded.singleWhere((p) => p.info.tag == 'N3');
      expect(nozzle.x1, isNot(old[1].x1));
      expect((await PidStore.photo(id, nozzle, owner))!.$2, 3);
      expect(await PidStore.photo(id, old[1], owner), isNull);
      await PidStore.edit(id, [nozzle], owner);
      expect((await PidStore.get(id, owner))!.drawing.traces.single.info.tag, 'N3');
      expect(await PidStore.applyReference(id, upgraded, upgraded, owner), isFalse);
    } finally {
      await db.close();
      await folder.delete(recursive: true);
    }
  });
  test('project with photo and corrected DN reopens after database close', () async {
    await seedGuestAccount();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = Directory.systemTemp.createTempSync('pid-details-test-');
    await databaseFactory.setDatabasesPath(root.path);
    final owner = await LocalRecordOwner.capture();
    final page = img.Image(width: 100, height: 70);
    final d = readPidDrawing(img.encodePng(page));
    const part = PipeTrace(12, 5, 50, 5, TraceInk.red, PidInfo(dn: '15', source: PidSource.edited));
    await PidStore.put(
        PidProject(
            'test', 'scan.jpg', d, [PidNote('Heizung', const Rect.fromLTWH(1, 2, 30, 8))], 'ocr'),
        owner);
    await PidStore.edit('test', [part], owner);
    await (await PidStore.db()).close();
    final saved = await PidStore.get('test');
    expect(saved!.drawing.traces.single.info.dn, '15');
    expect(saved.notes.single.caption(true), 'Ogrzewanie');
    final added = await PidStore.attachMatchedPhotos('test', {part: d.preview}, owner);
    expect(added, 1);
    expect(
        await PidStore.attachMatchedPhotos(
            'test',
            {
              part: Uint8List.fromList([1])
            },
            owner),
        0);
    expect((await PidStore.photo('test', part, owner))!.$1, orderedEquals(d.preview));
    final missing = const PipeTrace(4, 10, 7, 10, TraceInk.manual);
    expect(await PidStore.attachMatchedPhotos('test', {missing: d.preview}, owner), 0);

    const evrb=PipeTrace(14,23,48,23,TraceInk.symbol,PidInfo(kind:PidKind.evrb));
    final accepted=await PidStore.saveMatchedPhotoReview('test',{evrb:d.preview},owner,expected:[part],additions:[evrb]);
    expect(accepted,1);
    expect((await PidStore.get('test',owner))!.drawing.traces.map((p)=>p.info.kind),[PidKind.pipe,PidKind.evrb]);
    expect(await PidStore.saveMatchedPhotoReview('test',{evrb:d.preview},owner,expected:[part],additions:[evrb]),isNull);
    expect((await PidStore.photo('test',evrb,owner))!.$1,orderedEquals(d.preview));
    expect((await PidStore.get('test',owner))!.drawing.traces,hasLength(2));
    expect(saved.drawing.preview, d.preview);
    await (await PidStore.db()).close();
    await root.delete(recursive: true);
  });
}
