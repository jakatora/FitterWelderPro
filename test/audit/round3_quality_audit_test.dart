// Runda 3: regresje geometrii, dziennika, postępu, WPS i lokalnych zapisów.
// Świadome reguły (DN nie jest średnicą, parser ISO odrzuca gołe 3/4)
// zostają; tu są tylko błędy, które dawały złą liczbę albo cichy werdykt.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:cut_list_app/domain/passivation/passivation_record.dart';
import 'package:cut_list_app/domain/piecework/piecework.dart';
import 'package:cut_list_app/domain/progress/progress_forecast.dart';
import 'package:cut_list_app/domain/progress/weld_progress.dart';
import 'package:cut_list_app/domain/progress/work_calendar.dart';
import 'package:cut_list_app/domain/qualification/iso9606_range.dart';
import 'package:cut_list_app/domain/weld_journal/weld_compliance.dart';
import 'package:cut_list_app/domain/welding/heat_input.dart';
import 'package:cut_list_app/domain/wps/weld_range_check.dart';
import 'package:cut_list_app/domain/wps/wps_record.dart';
import 'package:cut_list_app/models/prefab/dim_ref.dart';
import 'package:cut_list_app/services/calculation_history.dart';
import 'package:cut_list_app/services/data_backup.dart';
import 'package:cut_list_app/services/ferrite_pmi_backup.dart';
import 'package:cut_list_app/services/iso_parser.dart';
import 'package:cut_list_app/services/local_iso_dimensions.dart';
import 'package:cut_list_app/services/prefab_engine.dart';
import 'package:cut_list_app/services/saddle_geometry.dart';
import 'package:cut_list_app/services/scan_geometry.dart';
import 'package:cut_list_app/services/takeout_catalog.dart';

import '../support/weld_fixtures.dart';

const WpsRecord _wps = WpsRecord(
  id: 'w1',
  wpsNo: 'WPS-141-01',
  processes: '141',
  thicknessMinMm: 1.5,
  thicknessMaxMm: 6,
  diameterMinMm: 108,
  diameterMaxMm: 120,
  preheatMinC: 10,
  interpassMaxC: 150,
  heatInputMinKjMm: 0.3,
  heatInputMaxKjMm: 1.2,
  heatInputMethod: HeatInputStandard.en1011,
  createdAt: 0,
  updatedAt: 0,
);

void main() {
  group('dziennik: DN i zapis z jednostką', () {
    test('DN100 nie jest średnicą 100 mm przy kontroli WPS', () {
      final p = weldParametersOf(weld('a').copyWith(od: 'DN100', t: '3,91'));
      expect(p.outsideDiameterMm, isNull);
      expect(p.productForm, isNull);
      expect(productFormOfWeld('DN100'), isNull);
    });

    test('Ø60,3 mm i 60,3 mm dają tę samą średnicę co 60,3', () {
      expect(
          weldParametersOf(weld('a').copyWith(od: '60,3 mm')).outsideDiameterMm,
          60.3);
      expect(weldParametersOf(weld('a').copyWith(od: 'Ø60.3')).outsideDiameterMm,
          60.3);
      expect(weldDiameterInches(weld('a').copyWith(od: '60,3 mm'))!.inches, 2);
      expect(weldDiameterInches(weld('a').copyWith(od: 'Ø60.3'))!.inches, 2);
      expect(weldDiameterInches(weld('a').copyWith(od: 'DN50')), isNull);
    });

    test('DN100 nie przechodzi zakresu WPS 108–120 mm jako Ø100', () {
      final issues = checkWeldAgainstWps(
        weldParametersOf(weld('a').copyWith(
          od: 'DN100',
          t: '3.91',
          method: '141',
        )),
        _wps,
      );
      expect(issues.where((i) => i.field == WeldCheckField.diameter), isEmpty);
    });
  });

  group('WPS: NaN i Infinity nie są „w zakresie”', () {
    for (final bad in [double.nan, double.infinity, double.negativeInfinity]) {
      test('nieskończone wymiary i temperatury: $bad', () {
        final issues = checkWeldAgainstWps(
          WeldParameters(
            thicknessMm: bad,
            outsideDiameterMm: bad,
            process: '141',
            heatInputKjMm: bad,
            heatInputMethod: HeatInputStandard.en1011,
            preheatC: bad,
            interpassC: bad,
          ),
          _wps,
        );
        expect(
          issues.map((i) => i.field).toSet(),
          {
            WeldCheckField.thickness,
            WeldCheckField.diameter,
            WeldCheckField.heatInput,
            WeldCheckField.preheat,
            WeldCheckField.interpass,
          },
        );
        expect(
          issues.every((i) => i.severity == RangeIssueSeverity.cannotCompare),
          isTrue,
        );
      });
    }
  });

  group('CUT: ujemne i nieskończone odjęcia', () {
    test('ujemny CTE nie wydłuża rury', () {
      final cut = PrefabEngine.cutLengthMm(
        isoValueMm: 500,
        ref: DimRef.centreToCentre,
        leftCteMm: -10,
        rightCteMm: 55,
      );
      expect(cut.isNaN, isTrue);
    });

    test('NaN w CTE albo w korpusie pośrednim daje NaN', () {
      expect(
        PrefabEngine.cutLengthMm(
          isoValueMm: 500,
          ref: DimRef.centreToCentre,
          leftCteMm: double.nan,
          rightCteMm: 55,
        ).isNaN,
        isTrue,
      );
      expect(
        PrefabEngine.cutLengthMm(
          isoValueMm: 500,
          ref: DimRef.faceToFace,
          midPhysicalSumMm: double.infinity,
        ).isNaN,
        isTrue,
      );
    });

    test('poprawny CTC zostaje 500 − 55 − 55 = 390', () {
      expect(
        PrefabEngine.cutLengthMm(
          isoValueMm: 500,
          ref: DimRef.centreToCentre,
          leftCteMm: 55,
          rightCteMm: 55,
        ),
        390,
      );
    });
  });

  group('postęp, akord, ISO 9606, pasywacja, lokalne ISO', () {
    test('prognoza z NaN nie pokazuje NaN%', () {
      final f = computeForecast(
        unit: ScopeUnit.di,
        done: double.nan,
        total: 100,
        pacePerDay: 10,
        today: DateTime(2026, 10, 1),
        todayLogged: false,
        week: const WorkWeek(),
      );
      expect(f.pct.isFinite, isTrue);
      expect(f.remaining.isFinite, isTrue);
      expect(f.done, 0);
    });

    test('akord czyta ściankę i OD z dopiskiem mm', () {
      expect(
        pieceworkThickWall(
          weld('a').copyWith(od: '60,3 mm', t: '5,54 mm'),
          rule: WallRule.mm,
          wallMm: 5,
        ),
        isTrue,
      );
    });

    test('ISO 9606 przy NaN średnicy nie otwiera zakresu ≥ 25 mm', () {
      final range = iso9606Diameter(double.nan);
      expect(range.min, 0);
      expect(range.max, 0);
    });

    test('pasywacja odrzuca NaN z wiersza bazy', () {
      final row = PassivationRecord.fromRow({
        'id': 'p1',
        'dwell_min': double.nan,
        'temp_c': double.infinity,
        'rinse_us_cm': 1.5,
      });
      expect(row.dwellMin, isNull);
      expect(row.tempC, isNull);
      expect(row.rinseUsCm, 1.5);
    });

    test('lokalny wymiar ISO nie wypisuje NaN', () {
      expect(localIsoNumber(double.nan), '—');
      expect(localIsoNumber(1500), '1500');
    });
  });

  group('geometria i take-out — warunki brzegowe bez zmiany reguł', () {
    test('siodło odrzuca NaN, parser ISO nadal odrzuca gołe 3/4', () {
      expect(
        () => SaddleGeometry(
            headerOdMm: double.nan, branchOdMm: 60, angleDeg: 90),
        throwsArgumentError,
      );
      expect(() => parseIsoExpression('3/4'), throwsFormatException);
      expect(parseIsoExpression('76"'), closeTo(1930.4, 1e-9));
    });

    test('rzędna EL 10\'-6" to 3200,4 mm; take-out 90° DN100 LR = 152', () {
      expect(parseElevationMm("10'-6\""), closeTo(3200.4, 1e-9));
      expect(
        b169ElbowTakeout(
                dn: 100, type: ElbowRadiusType.long15D, angleDeg: 90)!
            .mm,
        152,
      );
      expect(
        b169ElbowTakeout(
            dn: 100, type: ElbowRadiusType.long15D, angleDeg: double.nan),
        isNull,
      );
    });
  });

  group('kopie i historia: uszkodzony JSON nie wywala odczytu', () {
    test('manifest z obciętym JSON-em jest odrzucany jako obca kopia', () {
      expect(
        () => BackupManifest.decode(utf8.encode('{')),
        throwsA(isA<BackupFormatException>()),
      );
      expect(
        () => BackupManifest.decode(utf8.encode('[]')),
        throwsA(isA<BackupFormatException>()),
      );
    });

    test('historia ferrytu z uszkodzonym UTF-8 rzuca FormatException', () {
      expect(
        () => FerritePmiBackup.decode(const [0xff, 0xfe]),
        throwsFormatException,
      );
    });

    test('historia obliczeń pomija rekord ze złym typem pola', () {
      expect(CalculationRecord.decode('{"tool":"pipe_slope"}'), isNull);
      expect(CalculationRecord.decode('["pipe_slope",{"mode":1}]'), isNull);
      expect(CalculationRecord.decode('not-json'), isNull);
    });

    test('zakres postępu z uszkodzonego JSON wraca pusty', () {
      expect(ProgressScope.decode('{').total, isNull);
      expect(ProgressScope.decode('[]').total, isNull);
      expect(
        ProgressScope.decode('{"unit":"di","total":-4}').hasTotal,
        isFalse,
      );
    });
  });
}
