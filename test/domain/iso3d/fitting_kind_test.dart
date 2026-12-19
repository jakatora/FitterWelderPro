import 'package:cut_list_app/domain/iso3d/pipe_scene.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('nazwy narzędzi i skanera mapują się na osobne rodzaje 3D', () {
    expect(fittingKindOf('support'), PipeSceneFittingKind.support);
    expect(fittingKindOf('instrument'), PipeSceneFittingKind.instrument);
    expect(fittingKindOf('spoolBreak'), PipeSceneFittingKind.spoolBreak);
    expect(fittingKindOf('blindFlange'), PipeSceneFittingKind.blindFlange);
    expect(fittingKindOf('flange'), PipeSceneFittingKind.flange);
    expect(fittingKindOf('gateValve'), PipeSceneFittingKind.gateValve);
    expect(fittingKindOf('ballValve'), PipeSceneFittingKind.ballValve);
    expect(fittingKindOf('globeValve'), PipeSceneFittingKind.globeValve);
    expect(
        fittingKindOf('butterflyValve'), PipeSceneFittingKind.butterflyValve);
    expect(fittingKindOf('checkValve'), PipeSceneFittingKind.checkValve);
    expect(fittingKindLabel(PipeSceneFittingKind.gateValve), 'Zasuwa');
    expect(fittingKindLabel(PipeSceneFittingKind.blindFlange),
        'Kołnierz zaślepiający');
  });
}
