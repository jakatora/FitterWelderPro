// Data tied to the manufacturer's item number. A line size alone does not identify a part.
enum Sva15 {
  ansiCap('148B5035', false, 3.7, 'ASME B36.10 Sch 80'),
  dinWheel('148B5200', true, 2.3, 'EN 10220');

  const Sva15(this.code, this.wheel, this.wallMm, this.standard);
  final String code, standard;
  final bool wheel;
  final double wallMm;
  // Overall height shown in the item-specific DIM drawing. The family data
  // sheet separately gives the maximum envelope with the operator extended.
  double get drawnHeightMm => wheel ? 161 : 188;
  double get maximumHeightMm => wheel ? 178 : 189;
  double get operatorDiameterMm => wheel ? 60 : 38;
  static const axisToEndMm = 45.0, bonnetWidthMm = 60.0, weldOdMm = 21.3;
  String get drawingUrl => wheel
      ? 'https://assets.danfoss.com/drawings/latest/467822/ID517735877135-0101.pdf'
      : 'https://assets.danfoss.com/drawings/latest/402529/ID492418407588-0101.pdf';
  static const familyDrawingUrl =
      'https://assets.danfoss.com/documents/latest/423547/AI242886444057en-001402.pdf#page=18';
  String get stepUrl => wheel
      ? 'https://assets.danfoss.com/drawings/latest/467813/ID517735489121-0101.stp'
      : 'https://assets.danfoss.com/drawings/latest/402523/ID492418284582-0101.stp';
  String get viewerUrl => 'https://tools.danfoss.com/stpviewer#model=$stepUrl';
  String get pageUrl =>
      'https://designcenter.danfoss.com/products/climate-solutions-for-cooling/valves/stop-and-shut-off-valves/stop-and-shut-off-valves-for-industrial-refrigeration/stop-and-shut-off-valves-for-industrial-refrigeration/sva-s---sva-l/p/$code';
  static Sva15? find(String code) =>
      values.where((v) => v.code == code.trim().toUpperCase()).firstOrNull;
}

// Danfoss AI176286477249en-011003, ordering table (p. 2), lug outline (p. 5).
enum VfyLg {
  dn50('065B7460', 50, 54, 62, 225.5, 43),
  dn65('065B7461', 65, 70, 70, 234.5, 46),
  dn80('065B7462', 80, 85, 89, 240.5, 46),
  dn100('065B7463', 100, 100, 103, 264.5, 52),
  dn125('065B7464', 125, 125, 119, 279.5, 56),
  dn150('065B7465', 150, 150, 133, 292.5, 56),
  dn200('065B7406', 200, 200, 162, 315, 60);

  const VfyLg(this.code, this.dn, this.diameterMm, this.belowAxisMm,
      this.aboveAxisMm, this.faceToFaceMm);
  final String code;
  final int dn;
  final double diameterMm, belowAxisMm, aboveAxisMm, faceToFaceMm;
  static const wheelDiameterMm = 125.0, wheelOffsetMm = 120.0;
  int get lugCount => dn <= 65
      ? 4
      : dn == 200
          ? 12
          : 8;
  static VfyLg? find(String code) =>
      values.where((v) => v.code == code.trim().toUpperCase()).firstOrNull;
  static const drawingUrl =
      'https://assets.danfoss.com/documents/latest/460220/AI176286477249en-011003.pdf#page=5';
  String get pageUrl =>
      'https://designcenter.danfoss.com/products/climate-solutions-for-heating/butterfly-valves/butterfly-valves-for-heating-and-cooling/manualy-operated-butterfly-valves/vfy-lg---vfy-wg/p/$code';
}

// Manufacturer CAD on the 8704200 product page, labelled "3D STP".
const reflexS25Code = '8704200';
const reflexS25Step =
    'https://xom-web.reflex.de/xom-rest/assets/5490c6f1-3edc-4b3d-bb86-f9715d771b33/content?locale=en&forceDownload=true';

// Danfoss AI545818126633 p. 2 lists three five-position versions.
// The separate catalogue entry for 032F3282 identifies a three-way, two-pilot block.
enum EvrbVersion {
  checkSolenoid('032F6348'),
  doubleRegulator('032F6361'),
  blind('032F6391'),
  twoPilots('032F3282');

  const EvrbVersion(this.code);
  final String code;
  static EvrbVersion? find(String article) =>
      values.where((v) => v.code == article.trim().toUpperCase()).firstOrNull;
}

const ktmBallExample = 'https://www.emerson.com/en-us/catalog/ktm-series-eb1';
const sanitaryBallExample =
    'https://www.alfalaval.com/en-US/products/fluid-handling/valves/Ball-valves/sbv-sanitary-ball-valve/';
const coldBallExample =
    'https://www.hantempcontrols.com/uploads/5/5/2/1/55212205/technical_bulletin_ssbv_ball_valve.pdf';

/// Positions on the five-function EVRB station drawing, read from its
/// check-module end. A symbol may have separate valve and actuator tags.
enum EvrbSlot {
  check(.135), sight(.315), solenoid(.5), filter(.685), regulator(.865);
  const EvrbSlot(this.fraction);
  final double fraction;
}

class EvrbTag {
  const EvrbTag(this.slot,this.tag);
  final EvrbSlot slot;
  final String tag;
  Map<String,String> json()=>{'slot':slot.name,'tag':tag};
  static List<EvrbTag> read(Object? value){
    if(value is! List)return const [];
    final out=<EvrbTag>[],seen=<String>{};
    for(final row in value.whereType<Map>()){
      final slot=EvrbSlot.values.where((s)=>s.name==row['slot']).firstOrNull;
      final tag=row['tag'];
      if(slot!=null && tag is String && RegExp(r'^\d{2}\.\d{2}\.\d{2}$').hasMatch(tag) && seen.add(tag)){
        out.add(EvrbTag(slot,tag));
      }
    }
    return out;
  }
}
