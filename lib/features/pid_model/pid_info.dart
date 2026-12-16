import 'dart:ui';
import 'pid_catalog.dart';
import 'pid_pipe_flow_mark.dart';
import 'pid_engineering_data.dart';
import '../../data/welding_glossary.dart';

enum PidKind {
  pipe,
  valve,
  nozzle,
  equipment,
  instrument,
  evrb,
  plateExchanger,
  shellPlate,
  pump,
  fan,
  screwCompressor,
  oilSeparator,
  vessel,
  coolerBank,
  drawingMark,
  tubeExchanger,
  tank,
  reciprocatingPump,
  instrumentLine,
  tee,
  reducer,
  blindFlange,
  offPage,
  flowArrow,
  manhole,
  flange,
  restrictionOrifice,
  plug,
  processColumn,
  columnSection
}

const pidFittingNames = <PidKind, (String, String)>{
  PidKind.flange: ('Kołnierz przelotowy', 'Flange'),
  PidKind.restrictionOrifice: ('Kryza dławiąca', 'Restriction orifice'),
  PidKind.plug: ('Korek zamykający', 'Plug'),
  PidKind.tee: ('Trójnik', 'Tee'),
  PidKind.reducer: ('Redukcja', 'Reducer'),
  PidKind.blindFlange: ('Kołnierz zaślepiający', 'Blind flange'),
  PidKind.manhole: ('Właz rewizyjny', 'Inspection manhole'),
  PidKind.flowArrow: ('Kierunek przepływu', 'Flow direction'),
  PidKind.offPage: ('Przejście rurociągu', 'Pipe continuation')
};

enum PidIndustry {
  general('Ogólny', 'General'),
  refrigeration('Chłodnictwo przemysłowe', 'Industrial refrigeration'),
  pharmaceutical('Farmacja', 'Pharmaceutical');

  const PidIndustry(this.pl, this.en);
  final String pl, en;
}

typedef IndustrialFamily = ({
  String pl,
  String en,
  String purposePl,
  String purposeEn,
  String maker,
  String url
});
const industrialFamilies = <PidKind, IndustrialFamily>{
  PidKind.processColumn: (
    pl: 'Kolumna procesowa',
    en: 'Process column',
    purposePl:
        'Kolumna prowadzi proces w pionowej komorze. Na schemacie można sprawdzić położenie sekcji i przyłączy.',
    purposeEn:
        'A column provides a vertical process chamber. Its sections and connections are identified on the diagram.',
    maker: '',
    url: ''
  ),
  PidKind.columnSection: (
    pl: 'Sekcja kolumny',
    en: 'Column section',
    purposePl:
        'Wydzielona część kolumny. Obręcze zaznaczają zakres sekcji na schemacie. Konstrukcję wypełnienia określa dokumentacja.',
    purposeEn:
        'A portion of the column. Rings indicate the section extent on the drawing. The internals are specified separately.',
    maker: '',
    url: ''
  ),
  PidKind.coolerBank: (
    pl: 'Sekcja wymiany ciepła z wentylatorem',
    en: 'Fan heat exchange section',
    purposePl:
        'Wentylator wymusza przepływ powietrza przez powierzchnię wymiany ciepła. Układ w kształcie V to przykładowe wykonanie sekcji z górnej części arkusza.',
    purposeEn:
        'The fan moves air across the heat transfer surface. The V-bank is a representative design for the upper section.',
    maker: 'Güntner V-shape',
    url: 'https://guntner.com/en-us/products/condensers-gas-coolers/v-shape-vario'
  ),
  PidKind.plateExchanger: (
    pl: "Wymiennik płytowy",
    en: "Plate heat exchanger",
    purposePl:
        "Ciepło przechodzi między dwoma obiegami przez pakiet płyt. Na modelu widać ramę, płyty i przyłącza.",
    purposeEn: "Heat passes between two circuits through the plate pack.",
    maker: "Danfoss SONDEX",
    url: "https://assets.danfoss.com/documents/latest/526635/AD400738779720en-000401.pdf"
  ),
  PidKind.tank: (
    pl: 'Zbiornik',
    en: 'Tank',
    purposePl:
        'Zbiornik gromadzi medium instalacji. Na rysunku można prześledzić rury dochodzące do jego króćców.',
    purposeEn: 'A tank holds process fluid. The drawing shows the lines connected to its nozzles.',
    maker: 'Paul Mueller',
    url: 'https://en.paulmueller.com/chemical-processing-equipment/storage-tanks/storage-vessel'
  ),
  PidKind.tubeExchanger: (
    pl: 'Wymiennik płaszczowo-rurowy',
    en: 'Shell-and-tube heat exchanger',
    purposePl:
        'Jedno medium przepływa przez wiązkę rur, a drugie wokół nich w płaszczu. W modelu widać płaszcz, głowice, podpory i przyłącza obu obiegów.',
    purposeEn:
        'One fluid flows through the tube bundle and another around it inside the shell. The model shows the shell, heads, saddles and connections of both circuits.',
    maker: 'FUNKE',
    url:
        'https://funkeheatex.com/images/standard/shell-an-tube-heat-exchangers/pdf_en_funke_shell_tube_he_en.pdf'
  ),
  PidKind.shellPlate: (
    pl: "Wymiennik płaszczowo-płytowy",
    en: "Plate and shell exchanger",
    purposePl:
        "Pakiet płyt jest zamknięty w cylindrycznym płaszczu. Oba obiegi mają osobne przyłącza.",
    purposeEn: "The cylindrical shell contains a plate pack. The two circuits have separate ports.",
    maker: "Danfoss SONDEX SPS",
    url: "https://assets.danfoss.com/documents/latest/211350/AI324656097051en-000101.pdf"
  ),
  PidKind.reciprocatingPump: (
    pl: 'Pompa wyporowa o ruchu posuwisto-zwrotnym',
    en: 'Reciprocating pump',
    purposePl:
        'Ruch tłoka lub nurnika cyklicznie zmienia objętość komory i przetłacza medium. Przykład pokazuje korpus napędu, wał i głowicę pompy nurnikowej.',
    purposeEn:
        'A piston or plunger changes the volume of a chamber and displaces fluid. The example shows the drive housing, shaft and head of a plunger pump.',
    maker: 'Cat Pumps 5CP',
    url: 'https://www.catpumps.com/products/pumps/5cp-plunger-pump-5cp3120'
  ),
  PidKind.pump: (
    pl: "Pompa",
    en: "Pump",
    purposePl:
        "Pompa wymusza przepływ. Przykładowe wykonanie pokazuje korpus wirowy i silnik na wspólnej podstawie.",
    purposeEn:
        "A pump circulates fluid. This example shows a centrifugal casing and motor on a base.",
    maker: "KSB Etanorm",
    url:
        "https://www.ksb.com/en-us/lc/products/pump/dry-installed-pump/etanorm-etanorm-myflow-etanorm-pro/e04b"
  ),
  PidKind.fan: (
    pl: "Wentylator",
    en: "Fan",
    purposePl: "Łopaty wirnika wymuszają ruch powietrza.",
    purposeEn: "The rotating blades move air.",
    maker: "ZIEHL-ABEGG",
    url:
        "https://www.ziehl-abegg.com/fileadmin/Downloadcenter_NEW/00_englisch%28EN%29_MASTER/X03_Assembly_instructions/L-BAL-F067-GB.pdf"
  ),
  PidKind.screwCompressor: (
    pl: "Sprężarka śrubowa",
    en: "Screw compressor",
    purposePl: "Wirniki śrubowe sprężają gaz w korpusie napędzanym silnikiem.",
    purposeEn: "A motor drives the screw rotors that compress the gas.",
    maker: "GEA Grasso",
    url: "https://www.gea.com/en/assets/165155/"
  ),
  PidKind.oilSeparator: (
    pl: "Oddzielacz oleju",
    en: "Oil separator",
    purposePl:
        "Oddziela olej od czynnika za sprężarką. Przykład pokazuje pionowy korpus, pokrywę i przyłącza.",
    purposeEn: "Separates entrained oil downstream of the compressor.",
    maker: "Danfoss OUB",
    url:
        "https://designcenter.danfoss.com/en-us/products/climate-solutions-for-cooling/filters-strainers-and-oil-management/oil-management/oil-separators/oub"
  ),
  PidKind.vessel: (
    pl: "Naczynie wzbiorcze",
    en: "Expansion vessel",
    purposePl: "Przejmuje zmiany objętości cieczy w obiegu.",
    purposeEn: "Accommodates changes in fluid volume in the circuit.",
    maker: "Reflex S 25",
    url: "https://reflex-winkelmann.com/sg/products/8704200"
  ),
};

IndustrialFamily? referenceFamily(PidKind kind, PidIndustry industry, {bool opposedPorts = false}) {
  if (kind == PidKind.pump && opposedPorts) {
    return (pl: 'Pompa', en: 'Pump',
        purposePl: 'Przyłącza pompy leżą po przeciwnych stronach symbolu.',
        purposeEn: 'The pump connections are on opposite sides of the symbol.',
        maker: 'Grundfos TP / TPE', url: 'https://api.grundfos.com/literature/Grundfosliterature-3652826.pdf');
  }
  if (kind == PidKind.pump && industry == PidIndustry.pharmaceutical) {
    return (
      pl: 'Pompa',
      en: 'Pump',
      purposePl:
          'Pompa wymusza przepływ. W tym przykładzie higienicznym widać gładki korpus, króćce, osłonę silnika i nogi.',
      purposeEn:
          'A pump circulates fluid. This hygienic example has a smooth casing, ports, a motor shroud and legs.',
      maker: 'Alfa Laval LKH UltraPure',
      url:
          'https://www.alfalaval.com/products/fluid-handling/pumps/Centrifugal-pumps/lkh-ultrapure/'
    );
  }
  return industrialFamilies[kind];
}

enum PidSource { candidate, reviewed, edited, engineering }

enum ValveType { unknown, ball, gate, check, angle, globe, butterfly, safety, diaphragm, plug }

enum ValveDrive { unknown, lever, wheel, actuator }

class PidPipeReference {
  const PidPipeReference(this.file, this.id, this.label, this.pipingClass, this.fluidCode);
  final String file, id, label, pipingClass, fluidCode;
  Map<String, String> toJson() =>
      {'file': file, 'id': id, 'label': label, 'pipingClass': pipingClass, 'fluidCode': fluidCode};
  factory PidPipeReference.read(Map m) => PidPipeReference(
      m['file'], m['id'], m['label'], m['pipingClass'] ?? '', m['fluidCode'] ?? '');
}

class PidInfo {
  const PidInfo(
      {this.kind = PidKind.pipe,
      this.tag = '',
      this.article = '',
      this.vectorKey = '',
      this.route = '',
      this.localRoute = false,
      this.dn = '',
      this.outerDiameterMm,
      this.wallMm,
      this.odConflict = false,
      this.routeConflict = false,
      this.wallConflict = false,
      this.dnOrigin = '',
      this.odOrigin = '',
      this.wallOrigin = '',
      this.pipeReference,
      this.userFluid = '',
      this.flowMark,
      this.evrbTags=const [],
      this.equipmentReference,
      this.drawingReference,
      this.controlMark = false,
      this.from = '',
      this.to = '',
      this.original = '',
      this.legendCaption = '',
      this.drive = ValveDrive.unknown,
      this.valveType = ValveType.unknown,
      this.source = PidSource.candidate,
      this.mirrored = false,
      this.evidence});
  final PidKind kind;
  final bool localRoute;
  final List<EvrbTag> evrbTags;
  final String tag, route, dn, from, to, original, article, vectorKey;

  /// A caption explicitly matched to this valve. Never replace the separate
  /// OCR text on the sheet or mark the rest of the reading as reviewed.
  final String legendCaption;
  Sva15? get sva {
    final match = Sva15.find(article);
    if (match == null ||
        kind != PidKind.valve ||
        ![ValveType.angle, ValveType.unknown].contains(valveType) ||
        dnOrigin == 'conflict' ||
        (dn.isNotEmpty && dn != '15') ||
        drive != ValveDrive.unknown && !(match.wheel && drive == ValveDrive.wheel)) {
      return null;
    }
    return match;
  }

  VfyLg? get butterflyCatalog {
    final sku = VfyLg.find(article);
    if (sku == null || kind != PidKind.valve ||
        ![ValveType.unknown, ValveType.butterfly].contains(valveType) ||
        ![ValveDrive.unknown, ValveDrive.wheel].contains(drive) ||
        dnOrigin == 'conflict' || (dn.isNotEmpty && dn != sku.dn.toString())) {
      return null;
    }
    return sku;
  }

  bool get needsReview =>
      kind == PidKind.drawingMark && !controlMark ||
      source == PidSource.candidate ||
      routeConflict ||
      odConflict ||
      wallConflict ||
      dnOrigin == 'conflict';

  // The code must come from the matched record or from an explicit
  // check of this exact section. Never infer it from colour or a line ID.
  final String userFluid;
  bool get canVerifyPipe => kind == PidKind.pipe && pipeReference == null &&
      source != PidSource.engineering && dnOrigin != 'dexpi';

  String get pipeFluidCode {
    final ref = pipeReference;
    if (canVerifyPipe && source == PidSource.edited && dnOrigin == 'manual' &&
        !routeConflict && !localRoute && route.trim().isNotEmpty &&
        RegExp(r'^[1-9]\d{0,3}$').hasMatch(dn)) {
      return userFluid.trim();
    }
    if (kind != PidKind.pipe || ref == null || ref.id.trim().isEmpty ||
        ref.file.trim().isEmpty || routeConflict || dnOrigin == 'conflict' ||
        (source == PidSource.candidate && dnOrigin != 'dexpi')) {
      return '';
    }
    return ref.fluidCode.trim();
  }

  String fluidSource(bool pl) => pipeReference != null ? 'DEXPI'
      : pl ? 'wpis użytkownika' : 'user entry';

  ValveType get displayedValve {
    if (sva != null) return ValveType.angle;
    if (butterflyCatalog != null) return ValveType.butterfly;
    return valveType;
  }
  ValveDrive get displayedDrive => sva?.wheel == true ? ValveDrive.wheel : drive;
  final double? outerDiameterMm, wallMm;
  final String dnOrigin, odOrigin, wallOrigin;
  double? get insideDiameterMm {
    final od = outerDiameterMm, wall = wallMm;
    if (kind != PidKind.pipe ||
        odConflict ||
        wallConflict ||
        od == null ||
        wall == null ||
        !od.isFinite ||
        !wall.isFinite ||
        wall <= 0 ||
        od <= 2 * wall) {
      return null;
    }
    return od - 2 * wall;
  }

  final PidPipeFlowMark? flowMark;
  final PidPipeReference? pipeReference;
  final PidEquipmentReference? equipmentReference;
  final PidDrawingReference? drawingReference;
  final bool odConflict, wallConflict, routeConflict;
  final bool controlMark;
  final ValveDrive drive;
  final ValveType valveType;
  final PidSource source;
  final Rect? evidence;
  final bool mirrored;
  String? get instrumentCode {
    if (kind != PidKind.instrument && !(kind == PidKind.drawingMark && controlMark)) return null;
    final code = RegExp(r'^(TIC|PIC|FIC|LIC|TI|PI|FI|LI|TT|PT|FT|LT)(?:$|[ -]\d)');
    for (final raw in [tag, original]) {
      final match = code.firstMatch(raw.trim().toUpperCase());
      if (match != null) return match[1];
    }
    return null;
  }

  String? instrumentMeaning(bool pl) {
    final code = instrumentCode;
    if (code == null) return null;
    final quantity = switch (code[0]) {
      'T' => pl ? 'temperaturę' : 'temperature',
      'P' => pl ? 'ciśnienie' : 'pressure',
      'F' => pl ? 'przepływ' : 'flow',
      _ => pl ? 'poziom' : 'level'
    };
    return switch (code.substring(1)) {
      'IC' =>
        pl ? '$code wskazuje i reguluje $quantity.' : '$code indicates and controls $quantity.',
      'I' => pl ? '$code wskazuje $quantity.' : '$code indicates $quantity.',
      'T' => pl
          ? '$code przesyła wynik pomiaru. Mierzy $quantity.'
          : '$code transmits the measured $quantity.',
      _ => null
    };
  }

  bool get isSwingCheck => kind == PidKind.valve && valveType == ValveType.check &&
      drawingReference?.type == 'SwingCheckValve';

  String noun(bool pl) => kind==PidKind.valve && displayedValve==ValveType.unknown &&
      {'ShutOffValve','TightShutOffValve'}.contains(drawingReference?.type)
      ? (pl?'Zawór odcinający':'Shut-off valve')
      : isSwingCheck
      ? (pl ? 'Zawór zwrotny klapowy' : 'Swing check valve')
      : pidFittingNames.containsKey(kind)
      ? (pl ? pidFittingNames[kind]!.$1 : pidFittingNames[kind]!.$2)
      : kind == PidKind.instrumentLine
          ? (pl ? 'Linia aparatury' : 'Instrumentation line')
          : kind == PidKind.drawingMark
              ? (controlMark
                  ? (pl ? 'Punkt automatyki' : 'Control point')
                  : (pl ? 'Oznaczenie na schemacie' : 'Drawing mark'))
              : (pl ? industrialFamilies[kind]?.pl : industrialFamilies[kind]?.en) ??
                  (kind == PidKind.valve && displayedValve != ValveType.unknown
                      ? (pl
                          ? [
                              'Zawór',
                              'Zawór kulowy',
                              'Zasuwa',
                              'Zawór zwrotny',
                              'Zawór kątowy',
                              'Zawór grzybkowy',
                              'Przepustnica',
                              'Zawór bezpieczeństwa',
                              'Zawór membranowy',
                              'Zawór kurkowy'
                            ]
                          : [
                              'Valve',
                              'Ball valve',
                              'Gate valve',
                              'Check valve',
                              'Angle valve',
                              'Globe valve',
                              'Butterfly valve',
                              'Safety relief valve',
                              'Diaphragm valve',
                              'Plug valve'
                            ])[displayedValve.index]
                      : (pl
                          ? ['Rura', 'Zawór', 'Króciec', 'Urządzenie', 'Przyrząd', 'Zespół EVRB']
                          : [
                              'Pipe',
                              'Valve',
                              'Nozzle',
                              'Equipment',
                              'Instrument',
                              'EVRB assembly'
                            ])[kind.index]);
  // Two neighbouring pipes can share a tag, medium and DN. A local
  // identifier is not the number printed on the drawing.
  String? lineContext(String title, bool pl) {
    if (routeConflict || localRoute ||
        (kind != PidKind.pipe && kind != PidKind.instrumentLine)) {
      return null;
    }
    final number = route.trim();
    if (number.isEmpty || number.toUpperCase() == title.trim().toUpperCase()) {
      return null;
    }
    return pl ? 'Linia $number' : 'Line $number';
  }

  String routeLabel(bool pl) => localRoute && route.isNotEmpty ? (pl ? 'nr w aplikacji $route' : 'app ID $route') : route;
  String label(bool pl) => [noun(pl), tag.isNotEmpty ? tag : routeLabel(pl), if (dn.isNotEmpty) 'DN $dn']
      .where((s) => s.isNotEmpty)
      .join(' ');
  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        if(kind==PidKind.evrb && evrbTags.isNotEmpty)'evrbTags':[for(final t in evrbTags)t.json()],
        if(kind==PidKind.pipe && flowMark!=null)'flowMark':flowMark!.json(),
        if (controlMark) 'controlMark': true,
        if (odConflict) 'odConflict': true,
        if (routeConflict) 'routeConflict': true,
        if (wallConflict) 'wallConflict': true,
        'tag': tag,
        if (article.isNotEmpty) 'article': article,
        if (vectorKey.isNotEmpty) 'vectorKey': vectorKey,
        'route': route,
        if(localRoute && route.isNotEmpty)'localRoute':true,
        'dn': dn,
        if (outerDiameterMm != null) 'odMm': outerDiameterMm,
        if (wallMm != null) 'wallMm': wallMm,
        if (outerDiameterMm != null && odOrigin.isNotEmpty) 'odOrigin': odOrigin,
        if (wallMm != null && wallOrigin.isNotEmpty) 'wallOrigin': wallOrigin,
        if (dnOrigin.isNotEmpty) 'dnOrigin': dnOrigin,
        if (drawingReference != null) 'drawingReference': drawingReference!.json(),
        if (equipmentReference != null) 'equipmentReference': equipmentReference!.json(),
        if (pipeReference != null) 'pipeReference': pipeReference!.toJson(),
        if (pipeReference == null && pipeFluidCode.isNotEmpty)
          'userFluid': {'route':route, 'dn':dn, 'code':pipeFluidCode},
        'from': from,
        'to': to,
        'original': original,
        if (kind == PidKind.valve && legendCaption.isNotEmpty)
          'legendCaption': legendCaption,
        'drive': drive.name,
        'valveType': valveType.name,
        'source': source.name,
        if (mirrored) 'mirrored': true,
        if (evidence != null)
          'box': [evidence!.left, evidence!.top, evidence!.right, evidence!.bottom]
      };
  factory PidInfo.read(Map m) {
    final box = m['box'] as List?;
    return PidInfo(
        kind: PidKind.values.byName(m['kind'] ?? 'pipe'),
        evrbTags:m['kind']=='evrb'?EvrbTag.read(m['evrbTags']):const [],
        flowMark:(m['kind']??'pipe')=='pipe'?PidPipeFlowMark.read(m['flowMark']):null,
        tag: m['tag'] ?? '',
        article: m['article'] ?? '',
        vectorKey: m['vectorKey'] ?? '',
        route: m['route'] ?? '',
        localRoute: m['localRoute']==true && (m['route'] as String? ?? '').isNotEmpty,
        dn: m['dn'] ?? '',
        outerDiameterMm: (m['odMm'] as num?)?.toDouble(),
        wallMm: (m['wallMm'] as num?)?.toDouble(),
        odOrigin: m['odOrigin'] ?? '',
        wallOrigin: m['wallOrigin'] ?? '',
        dnOrigin: m['dnOrigin'] ?? '',
        drawingReference:
            m['drawingReference'] == null ? null : PidDrawingReference.read(m['drawingReference']),
        equipmentReference: m['equipmentReference'] == null
            ? null
            : PidEquipmentReference.read(m['equipmentReference']),
        userFluid: switch (m['userFluid']) {
          {'route': String line, 'dn': String size, 'code': String code}
              when line == m['route'] && size == m['dn'] && code.length <= 40 => code,
          _ => '',
        },
        pipeReference:
            m['pipeReference'] == null ? null : PidPipeReference.read(m['pipeReference']),
        controlMark: m['controlMark'] == true,
        odConflict: m['odConflict'] == true,
        routeConflict: m['routeConflict'] == true,
        wallConflict: m['wallConflict'] == true,
        from: m['from'] ?? '',
        to: m['to'] ?? '',
        original: m['original'] ?? '',
        legendCaption: m['kind'] == 'valve' && m['legendCaption'] is String
            ? m['legendCaption'] : '',
        valveType: ValveType.values.byName(m['valveType'] ?? 'unknown'),
        drive: ValveDrive.values.byName(m['drive'] ?? 'unknown'),
        mirrored: m['mirrored'] == true,
        source: PidSource.values.byName(m['source'] ?? 'candidate'),
        evidence: box == null
            ? null
            : Rect.fromLTRB((box[0] as num).toDouble(), (box[1] as num).toDouble(),
                (box[2] as num).toDouble(), (box[3] as num).toDouble()));
  }
}

String _fold(String s) => s
    .trim()
    .toLowerCase()
    .replaceAll('ä', 'a')
    .replaceAll('ö', 'o')
    .replaceAll('ü', 'u')
    .replaceAll('ß', 'ss')
    .replaceAll('\u00ad', '')
    .replaceAll(RegExp(r'-\s+'), '-')
    .replaceAll(RegExp(r'\s+'), ' ');

// Keep exact names separate from the broader welding glossary and the
// OCR spelling fallback. Neither can identify a particular legend symbol.
const _pidNames = <List<String>>[
    ['Ogrzewanie', 'Heating', 'Heizung', 'Verwarming', 'Chauffage'],
    [
      'Temperatura pomieszczenia',
      'Room temperature',
      'Raumtemperatur',
      'Kamertemperatuur',
      'Température ambiante'
    ],
    [
      'Obudowa chroniąca przed warunkami atmosferycznymi',
      'Weatherproof enclosure',
      'Wetterschutzgehäuse'
    ],
    ['Poziom oleju', 'Oil level', 'Ölniveau', 'Ölstand', 'Oliepeil'],
    ['Zasilanie', 'Supply', 'Vorlauf', 'Aanvoer', 'Alimentation'],
    ['Powrót', 'Return', 'Rücklauf', 'Retour'],
    ['Zawór', 'Valve', 'Ventil', 'Afsluiter', 'Vanne'],
    ['Zawór zwrotny', 'Check valve', 'Rückschlagventil', 'Terugslagklep', 'Clapet anti-retour'],
    [
      'Zawór membranowy',
      'Diaphragm valve',
      'Membranventil',
      'Membraanafsluiter',
      'Vanne à membrane'
    ],
    ['Zawór kulowy', 'Ball valve', 'Kugelhahn', 'Kogelkraan', 'Vanne à boisseau sphérique'],
    ['Pompa', 'Pump', 'Pumpe', 'Pomp', 'Pompe'],
    ['Pompa wirowa', 'Centrifugal pump', 'Kreiselpumpe'],
    ['Zbiornik', 'Tank', 'Behälter', 'Réservoir'],
    ['Kolumna procesowa', 'Process column', 'Kolonne', 'Processkolom'],
    ['Półki zaworowe', 'Valve trays', 'Ventilböden'],
    ['Z płytą odbojową', 'With impingement plate', 'Mit Prallblech'],
    ['Oddzielacz oleju', 'Oil separator', 'Ölabscheider', 'Olieafscheider'],
    ['Sprężarka tłokowa', 'Reciprocating compressor', 'Kolbenverdichter', 'Zuigercompressor'],
    ['Sprężarka śrubowa', 'Screw compressor', 'Schraubenverdichter', 'Schroefcompressor'],
    ['Wyłącznik pływakowy', 'Float switch', 'Schwimmerschalter'],
    ['Naczynie wzbiorcze', 'Expansion vessel', 'Ausdehnungsgefäß', 'Expansievat'],
    ['Wymiennik płytowy', 'Plate heat exchanger', 'Platten-Wärmeaustauscher', 'Platenwarmtewisselaar'],
    ['Wymiennik płaszczowo-rurowy', 'Shell-and-tube heat exchanger', 'Rohrbündel-Wärmeaustauscher'],
    ['Wziernik', 'Sight glass', 'Schauglas', 'Kijkglas'],
    ['Odwadniacz', 'Condensate trap', 'Kondensatableiter'],
    ['Zawór bezpieczeństwa', 'Safety relief valve', 'Sicherheitsventil', 'Veiligheidsklep'],
    ['Zawór odcinający', 'Shut-off valve', 'Absperrventil'],
    ['Filtr osuszacz', 'Filter drier', 'Filtertrockner', 'Filterdroger'],
    ['Połączenie kołnierzowe', 'Flanged connection', 'Verbindung geflanscht'],
    ['Połączenie gwintowane', 'Threaded connection', 'Verbindung geschraubt'],
    ['Połączenie spawane', 'Welded connection', 'Verbindung geschweißt'],
    ['Redukcja', 'Reducer', 'Reduzierung'],
    ['Napęd ręczny', 'Manually operated', 'handbetätigt'],
    ['Elektromagnes', 'Solenoid', 'Elektromagnet'],
    ['Silnik elektryczny', 'Electric motor', 'Elektromotor'],
    ['Obciążony sprężyną', 'Spring-loaded', 'federbelastet'],
    ['Wyposażenie', 'Equipment', 'Ausrüstung'],
    ['Armatura', 'Valves and fittings', 'Armaturen'],
    ['Napędy', 'Actuators', 'Antriebe'],
    ['Rodzaje połączeń', 'Connection types', 'Verbindungsarten'],
    ['Inne oznaczenia', 'Other symbols', 'Diverses'],
    ['Pompa ogólnego typu', 'General pump', 'Pumpe allg', 'Pumpe allg.'],
    [
      'Wymiennik płaszczowo-płytowy',
      'Shell-and-plate heat exchanger',
      'Shell / Plate Wärmeaustauscher',
      'Plate and shell exchanger'
    ],
    [
      'Przepustnica z kołnierzami gwintowanymi',
      'Threaded-flange butterfly valve',
      'Gewindeflanschklappe'
    ],
    [
      'Zawór regulacyjny z funkcją odcięcia',
      'Control valve with shut-off function',
      'Absperrbares Regelventil'
    ],
    [
      'Filtr siatkowy',
      'Strainer',
      'Schmutzfänger',
      'Schmutzsammler',
      'Schmutzfänger/Schmutzsammler'
    ],
    ['Zawór kołpakowy przelotowy', 'Straight-through cap valve', 'Kappenventil, Durchgang'],
    ['Zawór kołpakowy kątowy', 'Angle-pattern cap valve', 'Kappenventil, Eck'],
    ['Bez przedłużenia trzpienia', 'Without spindle extension', 'ohne Spindelverlängerung'],
    ['Z przedłużeniem trzpienia', 'With spindle extension', 'mit Spindelverlängerung'],
    ['Zawór serwisowy', 'Service valve', 'Serviceventil'],
    ['Zawór szybkozamykający', 'Quick-closing valve', 'Schnellschlußventil'],
    ['Zawór przełączający', 'Changeover valve', 'Wechselventil'],
    ['Tłok', 'Piston', 'Kolben'],
    [
      'Napęd pneumatyczny zamykany sprężyną',
      'Pneumatic actuator with spring return to closed',
      'pneumatisch Federkraft, schließend'
    ],
    ['Zaślepka końcowa', 'End closure', 'Verschlußboden allgemein'],
    ['Korek zamykający', 'Closure plug', 'Verschlußstopfen'],
    ['Granica', 'Boundary', 'Grenze allgemein'],
    ['Podgrzewany elektrycznie', 'Electrically heated', 'elektrisch beheizt'],
    ['Lokalny panel operatorski', 'Local operator interface', 'Lokale Bedienoberfläche'],
    ['Centralna sterownia', 'Central control room', 'Zentraler Leitstand'],
    ['Lokalny pulpit sterowniczy', 'Local control panel', 'Lokales Schaltpult'],
    ['Przewód olejowy', 'Oil line', 'Ölleitung'],
    ['Przewód gazowy', 'Gas line', 'Gasleitung'],
    ['Wentylator', 'Fan', 'Ventilator'],
    ['Strzałka wejścia lub wyjścia', 'Inlet or outlet arrow', 'Pfeil für Ein- bzw. Ausgang'],
    ['Rura izolowana z podaną grubością izolacji', 'Insulated pipe with insulation thickness', 'Rohr gedämmt mit Angabe der Isolierstärke'],
    ['Armatura oznaczona na czerwono, zaplombowana w pozycji otwartej', 'Valve shown in red, sealed open', 'Armatur ROT dargestellt offen verplombt'],
    ['Kondensat', 'Condensate', 'Kondensat'],
    ['Ścieki', 'Wastewater', 'Schmutzwasser'],
    ['Spust', 'Drain', 'Entleerung', 'Vidange'],
  ];
final _exactNames = {
  for (final row in _pidNames)
    for (final name in row) _fold(name): row,
};

List<String> pidLabelNames(String source) =>
    _exactNames[_fold(source)] ?? const [];

final _terms = <String, (String, String)>{
  for (final term in kWeldingGlossary)
    for (final name in [
      term.pl,
      term.en,
      term.de,
      term.nl,
      term.no,
      ...term.synonyms.values.expand((v) => v)
    ])
      _fold(name): (term.pl, term.en),
  for (final row in _pidNames)
    for (final v in row) _fold(v): (row[0], row[1]),
};
String? translatePid(String source, bool pl) {
  final key = _fold(source);
  var t = _terms[key];
  // Only match a unique long alphabetic term with one OCR insertion,
  // deletion or substitution. Never apply spelling tolerance to plant IDs.
  if (t == null && key.length >= 9 && key.length <= 48 && RegExp(r'^[a-zà-ž]+$').hasMatch(key)) {
    final matches = <(String, String)>{};
    for (final item in _terms.entries) {
      final word = item.key;
      if ((word.length - key.length).abs() > 1) continue;
      var i = 0, j = 0, errors = 0;
      while (i < word.length && j < key.length && errors <= 1) {
        if (word.codeUnitAt(i) == key.codeUnitAt(j)) {
          i++;
          j++;
          continue;
        }
        errors++;
        if (word.length >= key.length) i++;
        if (key.length >= word.length) j++;
      }
      if (errors + word.length - i + key.length - j <= 1) {
        matches.add(item.value);
      }
    }
    if (matches.length == 1) t = matches.single;
  }
  if (t == null) {
    final numbered = RegExp(r'^(\d+)\s+([A-Za-zÀ-ž][A-Za-zÀ-ž -]+)$').firstMatch(source.trim());
    if (numbered != null) {
      final word = _terms[_fold(numbered[2]!)];
      if (word != null) return '${numbered[1]} ${pl ? word.$1 : word.$2}';
    }
  }
  return t == null ? null : (pl ? t.$1 : t.$2);
}
