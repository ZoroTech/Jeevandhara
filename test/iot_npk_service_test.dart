import 'package:flutter_test/flutter_test.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jeevandhara/services/iot_npk_service.dart';
import 'package:jeevandhara/services/soil_data_service.dart';

void main() {
  group('IotNpkService', () {
    test('parses raw NPK fields and timestamps', () {
      final reading = IotNpkService.parseReading({
        'nitrogenRaw': 22,
        'phosphorusRaw': 31.5,
        'potassiumRaw': '63',
        'unit': 'UNCONFIRMED',
        'measuredAt': '2026-12-07T15:00:00Z',
        'receivedAt': '2026-12-07T15:01:00Z',
        'deviceId': 'JVD-ESP32-001',
        'status': 'validated',
      });

      expect(reading, isNotNull);
      expect(reading!.nitrogen, 22);
      expect(reading.phosphorus, 31.5);
      expect(reading.potassium, 63);
      expect(reading.deviceId, 'JVD-ESP32-001');
      expect(reading.unit, 'UNCONFIRMED');
    });

    test('rejects malformed or incomplete readings', () {
      expect(
        IotNpkService.parseReading({
          'nitrogenRaw': 22,
          'phosphorusRaw': null,
          'potassiumRaw': 63,
        }),
        isNull,
      );
      expect(
        IotNpkService.parseReading({
          'nitrogenRaw': double.nan,
          'phosphorusRaw': 31,
          'potassiumRaw': 63,
        }),
        isNull,
      );
    });

    test('marks readings stale after 45 minutes', () {
      final now = DateTime.utc(2026, 12, 7, 16);
      expect(
        IotNpkService.isFresh(DateTime.utc(2026, 12, 7, 15, 15), now),
        isTrue,
      );
      expect(
        IotNpkService.isFresh(DateTime.utc(2026, 12, 7, 15, 14), now),
        isFalse,
      );
      expect(IotNpkService.isFresh(null, now), isFalse);
      expect(
        IotNpkService.isFresh(now.add(const Duration(minutes: 6)), now),
        isFalse,
      );
      expect(
        IotNpkService.isFresh(now.add(const Duration(minutes: 1)), now),
        isFalse,
      );
    });

    test('parses the Apps Script field contract and sequence', () {
      final reading = IotNpkService.parseReading({
        'nitrogenRaw': 22,
        'phosphorusRaw': 31,
        'potassiumRaw': 63,
        'unit': 'unverified_raw',
        'measuredAt': 1765126800000,
        'receivedAt': 1765126800,
        'deviceId': 'JVD-ESP32-001',
        'status': 'validated',
        'sequence': 7,
      });

      expect(reading, isNotNull);
      expect(reading!.unit, 'unverified_raw');
      expect(reading.sequence, 7);
      expect(reading.measuredAt, isNotNull);
      expect(reading.receivedAt, isNotNull);
    });

    test(
      'creates explicit error snapshots for permission and network errors',
      () {
        final permission = IotNpkSnapshot.error(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
            message: 'Denied',
          ),
          fieldId: 'field_001',
        );
        final network = IotNpkSnapshot.error(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'unavailable',
            message: 'Network unavailable',
          ),
          fieldId: 'field_001',
        );

        expect(permission.status, IotSensorStatus.error);
        expect(permission.message, 'Denied');
        expect(network.status, IotSensorStatus.error);
        expect(network.message, 'Network unavailable');
      },
    );

    test('does not apply sensor data when manual precedence is active', () {
      final reading = IotNpkService.parseReading({
        'nitrogenRaw': 22,
        'phosphorusRaw': 31,
        'potassiumRaw': 63,
        'receivedAt': DateTime.now(),
      });
      expect(
        IotNpkService.shouldApplySensorReading(
          manualNpkMode: true,
          status: IotSensorStatus.connected,
          reading: reading,
        ),
        isFalse,
      );
      expect(
        IotNpkService.shouldApplySensorReading(
          manualNpkMode: false,
          status: IotSensorStatus.connected,
          reading: reading,
        ),
        isTrue,
      );
      expect(
        IotNpkService.shouldApplySensorReading(
          manualNpkMode: false,
          status: IotSensorStatus.stale,
          reading: reading,
        ),
        isFalse,
      );
    });

    test(
      'persisted manual source keeps saved values over initial sensor updates',
      () {
        final manualMode = SoilDataService.shouldUseManualNpk(
          source: SoilDataService.npkSourceManual,
          hasSavedNpk: true,
        );
        expect(manualMode, isTrue);
        expect(
          IotNpkService.shouldApplySensorReading(
            manualNpkMode: manualMode,
            status: IotSensorStatus.connected,
            reading: IotNpkService.parseReading({
              'nitrogenRaw': 22,
              'phosphorusRaw': 31,
              'potassiumRaw': 63,
              'receivedAt': DateTime.now(),
            }),
          ),
          isFalse,
        );
      },
    );

    test('default source allows fresh sensor values to replace defaults', () {
      final manualMode = SoilDataService.shouldUseManualNpk(
        source: SoilDataService.npkSourceDefault,
        hasSavedNpk: true,
      );
      expect(manualMode, isFalse);
      expect(
        IotNpkService.shouldApplySensorReading(
          manualNpkMode: manualMode,
          status: IotSensorStatus.connected,
          reading: IotNpkService.parseReading({
            'nitrogenRaw': 22,
            'phosphorusRaw': 31,
            'potassiumRaw': 63,
            'receivedAt': DateTime.now(),
          }),
        ),
        isTrue,
      );
    });

    test('Use sensor rejects stale and future readings', () {
      final stale = IotNpkService.parseReading({
        'nitrogenRaw': 22,
        'phosphorusRaw': 31,
        'potassiumRaw': 63,
        'receivedAt': DateTime.now().subtract(const Duration(minutes: 46)),
      });
      final future = IotNpkService.parseReading({
        'nitrogenRaw': 22,
        'phosphorusRaw': 31,
        'potassiumRaw': 63,
        'receivedAt': DateTime.now().add(const Duration(minutes: 1)),
      });

      expect(
        IotNpkService.canUseSensorReading(
          reading: stale,
          status: IotSensorStatus.connected,
        ),
        isFalse,
      );
      expect(
        IotNpkService.canUseSensorReading(
          reading: future,
          status: IotSensorStatus.connected,
        ),
        isFalse,
      );
    });

    test('missing fields and multiple fields resolve safely', () {
      expect(
        IotNpkService.resolveFieldIdFromCandidates(
          fieldIds: const [],
          pilotFieldExists: false,
        ),
        isNull,
      );
      expect(
        IotNpkService.resolveFieldIdFromCandidates(
          fieldIds: const [],
          pilotFieldExists: true,
        ),
        'field_001',
      );
      expect(
        IotNpkService.resolveFieldIdFromCandidates(
          fieldIds: const ['field_001', 'field_002'],
          pilotFieldExists: true,
        ),
        isNull,
      );
      expect(
        IotNpkService.resolveFieldIdFromCandidates(
          selectedFieldId: 'field_002',
          fieldIds: const ['field_001', 'field_002'],
          pilotFieldExists: true,
        ),
        'field_002',
      );
    });

    test('source labeling distinguishes manual, IoT, and defaults', () async {
      SharedPreferences.setMockInitialValues({});
      const userId = 'test-user';

      await SoilDataService.saveNpkSource(
        userId: userId,
        source: SoilDataService.npkSourceManual,
      );
      expect(
        await SoilDataService.getNpkSource(userId: userId),
        SoilDataService.npkSourceManual,
      );
      expect(await SoilDataService.isNpkMlCompatible(userId: userId), isTrue);
      await SoilDataService.saveNpkSource(
        userId: userId,
        source: SoilDataService.npkSourceManual,
        unit: 'unverified_raw',
      );
      expect(await SoilDataService.isNpkMlCompatible(userId: userId), isFalse);

      await SoilDataService.saveNpkSource(
        userId: userId,
        source: SoilDataService.npkSourceIotUnverified,
        unit: 'unverified_raw',
      );
      expect(
        await SoilDataService.getNpkSource(userId: userId),
        SoilDataService.npkSourceIotUnverified,
      );
      expect(await SoilDataService.isNpkMlCompatible(userId: userId), isFalse);

      await SoilDataService.saveNpkSource(
        userId: userId,
        source: SoilDataService.npkSourceDefault,
      );
      expect(
        await SoilDataService.getNpkSource(userId: userId),
        SoilDataService.npkSourceDefault,
      );
      expect(await SoilDataService.isNpkMlCompatible(userId: userId), isFalse);
    });

    test(
      'IoT data is manual-compatible only after editing every NPK field',
      () {
        expect(
          SoilDataService.sourceAfterManualEdit(
            currentSource: SoilDataService.npkSourceIotUnverified,
            editedFields: const {'N'},
          ),
          SoilDataService.npkSourceIotUnverified,
        );
        expect(
          SoilDataService.sourceAfterManualEdit(
            currentSource: SoilDataService.npkSourceIotUnverified,
            editedFields: const {'N', 'P', 'K'},
          ),
          SoilDataService.npkSourceManual,
        );
      },
    );

    test('clearing soil data also clears NPK metadata', () async {
      SharedPreferences.setMockInitialValues({});
      const userId = 'clear-user';
      await SoilDataService.saveSoilData({
        'ph': 6.5,
        'moisture': 50,
        'nitrogen': 22,
        'phosphorus': 31,
        'potassium': 63,
      }, userId: userId);
      await SoilDataService.saveNpkSource(
        userId: userId,
        source: SoilDataService.npkSourceIotUnverified,
        unit: 'unverified_raw',
      );

      await SoilDataService.clearSoilData(userId: userId);

      final preferences = await SharedPreferences.getInstance();
      expect(await SoilDataService.getSoilData(userId: userId), isNull);
      expect(await SoilDataService.getNpkSource(userId: userId), isNull);
      expect(preferences.getString('soil_npk_unit_$userId'), isNull);
    });
  });
}
