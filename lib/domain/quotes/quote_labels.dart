/// Opisy pozycji wyceny — jedno źródło dla ekranu, PDF i tekstu do
/// wysłania. Czysty Dart (język wybiera wywołujący).
library;

import 'quote_calculator.dart';
import 'weld_geometry.dart';
import 'weld_quote.dart';

String jointKindLabel(JointKind k, {required bool en}) => switch (k) {
      JointKind.pipeButt => en ? 'Pipe butt weld' : 'Spoina doczołowa rury',
      JointKind.pipeFillet => en
          ? 'Fillet on pipe (socket / slip-on)'
          : 'Pachwina na rurze (mufa, kołnierz nasuwany)',
      JointKind.branch => en ? 'Set-on branch' : 'Króciec nasadzany',
      JointKind.plateButt => en ? 'Plate butt weld' : 'Blachy doczołowo',
      JointKind.plateFillet => en ? 'Plate fillet weld' : 'Blachy pachwinowo',
    };

/// Krótka nazwa rodzaju (lista, chipy).
String jointKindShort(JointKind k, {required bool en}) => switch (k) {
      JointKind.pipeButt => en ? 'Pipe butt' : 'Doczołowa rury',
      JointKind.pipeFillet => en ? 'Pipe fillet' : 'Pachwina rury',
      JointKind.branch => en ? 'Branch' : 'Króciec',
      JointKind.plateButt => en ? 'Plate butt' : 'Blachy doczołowo',
      JointKind.plateFillet => en ? 'Plate fillet' : 'Blachy pachwinowo',
    };

/// Preserve sub-centimetre lengths and distinguish metres from millimetres.
String jointSizeLabel(QuoteJoint j, {required bool en}) {
  final size = j.sizeLabel.trim();
  String dim(double value) => formatQuoteInput(value, en: en);
  final dims = switch (j.kind) {
    JointKind.pipeButt => 'Ø${dim(j.odMm)} × ${dim(j.wallMm)} mm',
    JointKind.pipeFillet => 'Ø${dim(j.odMm)} mm, a = ${dim(j.throatMm)} mm',
    JointKind.branch => 'Ø${dim(j.odMm)} × ${dim(j.wallMm)} mm'
        '${j.headerOdMm > 0 ? (en ? ' on Ø${dim(j.headerOdMm)} mm' : ' na Ø${dim(j.headerOdMm)} mm') : ''}',
    JointKind.plateButt =>
      't = ${dim(j.wallMm)} mm, ${j.groove.code}, ${dim(j.lengthM)} m',
    JointKind.plateFillet => 'a = ${dim(j.throatMm)} mm, ${dim(j.lengthM)} m',
  };
  return size.isEmpty ? dims : '$size · $dims';
}

/// Pełny opis pozycji do oferty.
String jointTitle(QuoteJoint j, {required bool en}) {
  final base = '${jointKindLabel(j.kind, en: en)} ${jointSizeLabel(j, en: en)}';
  final label = j.label.trim();
  return label.isEmpty ? base : '$base — $label';
}

/// Komunikat dla problemu z pozycją.
String jointProblemText(JointProblem p, {required bool en}) => switch (p) {
      JointProblem.count =>
        en ? 'Count must be at least 1' : 'Liczba spoin co najmniej 1',
      JointProblem.od =>
        en ? 'Enter the outside diameter' : 'Podaj średnicę zewnętrzną',
      JointProblem.wall => en
          ? 'Enter the wall / plate thickness'
          : 'Podaj grubość ścianki / blachy',
      JointProblem.wallVsOd => en
          ? 'Wall is too thick for this diameter'
          : 'Ścianka za gruba jak na tę średnicę',
      JointProblem.throat =>
        en ? 'Enter the fillet throat a' : 'Podaj grubość spoiny a',
      JointProblem.length =>
        en ? 'Enter the weld length' : 'Podaj długość spoiny',
      JointProblem.rootFace => en
          ? 'Root face must be between 0 and the wall'
          : 'Próg między 0 a grubością ścianki',
      JointProblem.gap =>
        en ? 'Gap cannot be negative' : 'Szczelina nie może być ujemna',
      JointProblem.angle => en
          ? 'Groove angle 0–120° (branch bevel 0–80°)'
          : 'Kąt rowka 0–120° (faza króćca 0–80°)',
      JointProblem.prep => en
          ? 'Prep time cannot be negative'
          : 'Czas przygotowania nie może być ujemny',
      JointProblem.outOfRange => en
          ? 'A value is far outside the usual range — typo?'
          : 'Wartość daleko poza zakresem — literówka?',
    };

String costKindLabel(QuoteCostKind k, {required bool en}) => switch (k) {
      QuoteCostKind.weldLabour =>
        en ? 'Welding labour' : 'Robocizna — spawanie',
      QuoteCostKind.prepLabour => en
          ? 'Fit-up labour (prep, fit, tack)'
          : 'Robocizna — przygotowanie i sczepianie',
      QuoteCostKind.filler => en ? 'Filler metal' : 'Spoiwo',
      QuoteCostKind.shieldGas => en ? 'Shielding gas' : 'Gaz osłonowy',
      QuoteCostKind.purgeGas => en ? 'Backing (purge) gas' : 'Gaz formujący',
      QuoteCostKind.flux => en ? 'SAW flux' : 'Topnik SAW',
      QuoteCostKind.energy => en ? 'Electricity' : 'Energia elektryczna',
      QuoteCostKind.ndt => en ? 'NDT' : 'Badania NDT',
      QuoteCostKind.extras => en ? 'Additional items' : 'Pozycje dodatkowe',
    };

/// Sub-shift jobs must not round to "0 working days" on a customer's quote.
/// The eight-hour shift and crew size are already included in workingDays.
String formatQuoteLeadTime(double workingDays, {required bool en}) {
  if (!workingDays.isFinite || workingDays <= 0) return '—';
  if (workingDays < 1) return formatHours(workingDays * 8);
  final days = formatQty(workingDays, decimals: 1, english: en);
  if (days == '1') return en ? '1 working day' : '1 dzień roboczy';
  if (en) return '$days working days';
  if (days.contains(',')) return '$days dnia roboczego';
  final n = int.tryParse(days) ?? 0;
  if (n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14)) {
    return '$days dni robocze';
  }
  return '$days dni roboczych';
}

/// Godziny jako „3 h 25 min" / „45 min".
String formatHours(double h) {
  if (!h.isFinite || h <= 0) return '0 min';
  final totalMin = (h * 60).round();
  if (totalMin == 0) return '< 1 min';
  final hh = totalMin ~/ 60, mm = totalMin % 60;
  if (hh == 0) return '$mm min';
  if (mm == 0) return '$hh h';
  return '$hh h $mm min';
}
