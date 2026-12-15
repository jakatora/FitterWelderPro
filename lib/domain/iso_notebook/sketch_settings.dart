import '../../utils/decimal_input_text.dart';

/// The gap is an input for each weld. Rounding it like a finished CUT would
/// change the calculation even when the user simply reopens and saves.
String sketchGapText(double mm) =>
    decimalInputText(mm).replaceFirst(RegExp(r'\.0$'), '');

/// Shared input limit for the ISO editor; not a welding recommendation.
const double kSketchMaxGapMm = 10;
bool isValidSketchGapMm(num value) =>
    value.isFinite && value >= 0 && value <= kSketchMaxGapMm;
