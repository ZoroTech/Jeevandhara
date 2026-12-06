import 'package:flutter_test/flutter_test.dart';
import 'package:jeevandhara/services/soil_data_service.dart';
import 'package:jeevandhara/services/soil_ph_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A SoilGrids properties/query response shaped like the real one:
/// pH is returned x10 (d_factor 10), so a mean of 71 is pH 7.1.
Map<String, dynamic> _soilGridsResponse({
  required num? mean,
  num? uncertainty,
  num dFactor = 10,
}) {
  final values = <String, dynamic>{'mean': mean};
  if (uncertainty != null) values['uncertainty'] = uncertainty;
  return {
    'type': 'Feature',
    'geometry': {
      'type': 'Point',
      'coordinates': [74.5, 19.5],
    },
    'properties': {
      'layers': [
        {
          'name': 'phh2o',
          'unit_measure': {
            'd_factor': dFactor,
            'mapped_units': 'pH*10',
            'target_units': '-',
            'uncertainty_unit': '',
          },
          'depths': [
            {
              'range': {
                'top_depth': 0,
                'bottom_depth': 5,
                'unit_depth': 'cm',
              },
              'label': '0-5cm',
              'values': values,
            },
          ],
        },
      ],
    },
  };
}

Map<String, double> _fullSoilData({double ph = 6.5}) => {
  'ph': ph,
  'moisture': 65.0,
  'nitrogen': 78.0,
  'phosphorus': 82.0,
  'potassium': 71.0,
};

void main() {
  group('SoilPhReading SoilGrids parsing', () {
    test('mean 71 with d_factor 10 parses to pH 7.1', () {
      expect(
        SoilPhReading.parseMeanPh(_soilGridsResponse(mean: 71)),
        7.1,
      );
    });

    test('mean null means no data for this location', () {
      expect(
        SoilPhReading.parseMeanPh(_soilGridsResponse(mean: null)),
        isNull,
      );
      expect(
        SoilPhReading.tryFromSoilGrids(_soilGridsResponse(mean: null)),
        isNull,
      );
    });

    test('respects the response d_factor instead of assuming 10', () {
      expect(
        SoilPhReading.parseMeanPh(
          _soilGridsResponse(mean: 650, dFactor: 100),
        ),
        6.5,
      );
    });

    test('malformed responses parse to null instead of throwing', () {
      expect(SoilPhReading.parseMeanPh({}), isNull);
      expect(SoilPhReading.parseMeanPh({'properties': {}}), isNull);
      expect(
        SoilPhReading.parseMeanPh({
          'properties': {
            'layers': [
              {
                'depths': [
                  {
                    'values': {'mean': 'not-a-number'},
                  },
                ],
              },
            ],
          },
        }),
        isNull,
      );
    });

    test('reads the depth label and source from a valid response', () {
      final reading = SoilPhReading.tryFromSoilGrids(
        _soilGridsResponse(mean: 69),
      );
      expect(reading, isNotNull);
      expect(reading!.value, 6.9);
      expect(reading.depthLabel, '0-5cm');
      expect(reading.source, PhSource.online);
      expect(reading.fetchedAt, isNotNull);
    });

    test('uncertainty uses the same scale as the mean', () {
      expect(
        SoilPhReading.parseUncertainty(
          _soilGridsResponse(mean: 71, uncertainty: 5),
        ),
        0.5,
      );
      expect(
        SoilPhReading.parseUncertainty(_soilGridsResponse(mean: 71)),
        isNull,
      );
    });

    test('reading survives a cache round-trip', () {
      final reading = SoilPhReading(
        value: 7.1,
        source: PhSource.online,
        fetchedAt: DateTime.utc(2026, 12, 6, 8, 30),
        latitude: 19.5,
        longitude: 74.5,
        locationName: 'Ahmednagar, Maharashtra',
        uncertainty: 0.5,
        depthLabel: '0-5cm',
      );
      final restored = SoilPhReading.fromJson(reading.toJson());
      expect(restored.value, 7.1);
      expect(restored.source, PhSource.online);
      expect(restored.fetchedAt, DateTime.utc(2026, 12, 6, 8, 30));
      expect(restored.latitude, 19.5);
      expect(restored.locationName, 'Ahmednagar, Maharashtra');
      expect(restored.uncertainty, 0.5);
      expect(restored.depthLabel, '0-5cm');
    });
  });

  group('PhSource', () {
    test('unknown or missing stored source defaults to manual', () {
      expect(PhSource.fromName(null), PhSource.manual);
      expect(PhSource.fromName(''), PhSource.manual);
      expect(PhSource.fromName('satellite'), PhSource.manual);
      expect(PhSource.fromName('online'), PhSource.online);
      expect(PhSource.fromName('sensor'), PhSource.sensor);
    });
  });

  group('pH source precedence', () {
    final sensor = SoilPhReading(value: 6.8, source: PhSource.sensor);
    final online = SoilPhReading(value: 7.1, source: PhSource.online);
    final manual = SoilPhReading(value: 6.5, source: PhSource.manual);

    test('sensor beats online beats manual', () {
      expect(
        SoilPhService.resolveBest(
          sensor: sensor,
          online: online,
          manual: manual,
        ),
        sensor,
      );
      expect(
        SoilPhService.resolveBest(online: online, manual: manual),
        online,
      );
      expect(SoilPhService.resolveBest(manual: manual), manual);
      expect(SoilPhService.resolveBest(), isNull);
    });

    test('a sensor reading replaces a stored online value', () async {
      SharedPreferences.setMockInitialValues({});
      await SoilDataService.saveSoilData(
        _fullSoilData(ph: 7.1),
        userId: 'user-a',
      );
      await SoilDataService.savePhMetadata(
        userId: 'user-a',
        source: PhSource.online.name,
        fetchedAt: DateTime.utc(2026, 12, 6, 8, 30),
        locationName: 'Pune, Maharashtra',
      );

      await SoilPhService().saveSensorPh(6.8, userId: 'user-a');

      final current = await SoilPhService().getCurrentPh(userId: 'user-a');
      expect(current, isNotNull);
      expect(current!.value, 6.8);
      expect(current.source, PhSource.sensor);
      expect(current.fetchedAt, isNotNull);
      // The dashboard and the ML model read the same stored value.
      expect(
        (await SoilDataService.getSoilData(userId: 'user-a'))!['ph'],
        6.8,
      );
    });

    test('a stored online reading is returned with its metadata', () async {
      SharedPreferences.setMockInitialValues({});
      await SoilDataService.saveSoilData(
        _fullSoilData(ph: 7.1),
        userId: 'user-a',
      );
      await SoilDataService.savePhMetadata(
        userId: 'user-a',
        source: PhSource.online.name,
        fetchedAt: DateTime.utc(2026, 12, 6, 8, 30),
        locationName: 'Pune, Maharashtra',
      );

      final current = await SoilPhService().getCurrentPh(userId: 'user-a');
      expect(current, isNotNull);
      expect(current!.value, 7.1);
      expect(current.source, PhSource.online);
      expect(current.fetchedAt, DateTime.utc(2026, 12, 6, 8, 30));
      expect(current.locationName, 'Pune, Maharashtra');
    });

    test('data saved before source tracking reads back as manual', () async {
      SharedPreferences.setMockInitialValues({});
      await SoilDataService.saveSoilData(
        _fullSoilData(ph: 6.5),
        userId: 'user-a',
      );

      final current = await SoilPhService().getCurrentPh(userId: 'user-a');
      expect(current, isNotNull);
      expect(current!.value, 6.5);
      expect(current.source, PhSource.manual);
    });

    test(
      'no saved data falls back to the last cached online reading',
      () async {
        SharedPreferences.setMockInitialValues({});
        final service = SoilPhService();
        await service.cacheReading(
          SoilPhReading(
            value: 7.1,
            source: PhSource.online,
            fetchedAt: DateTime.utc(2026, 12, 6, 8, 30),
          ),
        );

        final current = await service.getCurrentPh(userId: 'user-a');
        expect(current, isNotNull);
        expect(current!.value, 7.1);
        expect(current.source, PhSource.online);
      },
    );

    test('sensor pH outside 4-9 is rejected', () async {
      SharedPreferences.setMockInitialValues({});
      expect(
        () => SoilPhService().saveSensorPh(12.0, userId: 'user-a'),
        throwsArgumentError,
      );
    });
  });
}
