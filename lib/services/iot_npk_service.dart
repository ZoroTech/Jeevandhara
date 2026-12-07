import 'package:cloud_firestore/cloud_firestore.dart';

enum IotSensorStatus { loading, connected, stale, unavailable, error }

class NpkReading {
  final double nitrogen;
  final double phosphorus;
  final double potassium;
  final DateTime? measuredAt;
  final DateTime? receivedAt;
  final String deviceId;
  final String unit;
  final String status;
  final int? sequence;

  const NpkReading({
    required this.nitrogen,
    required this.phosphorus,
    required this.potassium,
    required this.measuredAt,
    required this.receivedAt,
    required this.deviceId,
    required this.unit,
    required this.status,
    this.sequence,
  });
}

class IotNpkSnapshot {
  final IotSensorStatus status;
  final String fieldId;
  final NpkReading? reading;
  final String? message;

  const IotNpkSnapshot({
    required this.status,
    required this.fieldId,
    required this.reading,
    this.message,
  });

  IotNpkSnapshot copyWithStatus(IotSensorStatus status) {
    return IotNpkSnapshot(
      status: status,
      fieldId: fieldId,
      reading: reading,
      message: message,
    );
  }

  static IotNpkSnapshot error(Object error, {String fieldId = ''}) {
    final message = error is FirebaseException
        ? error.message ?? 'Unable to read sensor data.'
        : 'Unable to read sensor data.';
    return IotNpkSnapshot(
      status: IotSensorStatus.error,
      fieldId: fieldId,
      reading: null,
      message: message,
    );
  }
}

class IotNpkService {
  IotNpkService({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;
  static const Duration freshnessThreshold = Duration(minutes: 45);
  static const String pilotFieldId = 'field_001';

  Future<String?> resolveFieldId(String uid) async {
    final userDoc = await _firestore.collection('users').doc(uid).get();
    final userData = userDoc.data();
    String? selectedFieldId;
    if (userData != null) {
      for (final key in const ['activeFieldId', 'selectedFieldId', 'fieldId']) {
        final value = userData[key];
        if (value is String && value.trim().isNotEmpty) {
          final fieldId = value.trim();
          if (await _fieldExists(uid, fieldId)) {
            selectedFieldId = fieldId;
            break;
          }
        }
      }
    }

    final fields = await _firestore
        .collection('users')
        .doc(uid)
        .collection('fields')
        .limit(2)
        .get();
    final fieldIds = fields.docs.map((document) => document.id).toList();
    return resolveFieldIdFromCandidates(
      selectedFieldId: selectedFieldId,
      fieldIds: fieldIds,
      pilotFieldExists: await _fieldExists(uid, pilotFieldId),
    );
  }

  static String? resolveFieldIdFromCandidates({
    String? selectedFieldId,
    required List<String> fieldIds,
    required bool pilotFieldExists,
  }) {
    if (selectedFieldId != null) return selectedFieldId;
    if (fieldIds.length == 1) return fieldIds.single;
    if (fieldIds.isEmpty && pilotFieldExists) return pilotFieldId;
    return null;
  }

  Future<bool> _fieldExists(String uid, String fieldId) async {
    final document = await _firestore
        .collection('users')
        .doc(uid)
        .collection('fields')
        .doc(fieldId)
        .get();
    return document.exists;
  }

  Stream<IotNpkSnapshot> watchLatest({required String uid}) async* {
    try {
      final fieldId = await resolveFieldId(uid);
      if (fieldId == null) {
        yield const IotNpkSnapshot(
          status: IotSensorStatus.unavailable,
          fieldId: '',
          reading: null,
          message: 'No registered farm field found.',
        );
        return;
      }

      yield IotNpkSnapshot(
        status: IotSensorStatus.loading,
        fieldId: fieldId,
        reading: null,
      );

      final stream = _firestore
          .collection('users')
          .doc(uid)
          .collection('fields')
          .doc(fieldId)
          .collection('npk')
          .doc('latest')
          .snapshots();
      await for (final snapshot in stream) {
        if (!snapshot.exists) {
          yield IotNpkSnapshot(
            status: IotSensorStatus.unavailable,
            fieldId: fieldId,
            reading: null,
            message: 'No sensor reading is available.',
          );
          continue;
        }
        final reading = parseReading(snapshot.data());
        if (reading == null) {
          yield IotNpkSnapshot(
            status: IotSensorStatus.error,
            fieldId: fieldId,
            reading: null,
            message: 'The latest sensor reading is malformed.',
          );
          continue;
        }
        final status = isFresh(reading.receivedAt)
            ? IotSensorStatus.connected
            : IotSensorStatus.stale;
        yield IotNpkSnapshot(
          status: status,
          fieldId: fieldId,
          reading: reading,
        );
      }
    } on FirebaseException catch (error) {
      yield IotNpkSnapshot(
        status: IotSensorStatus.error,
        fieldId: '',
        reading: null,
        message: error.message ?? 'Unable to access sensor data.',
      );
    } catch (_) {
      yield const IotNpkSnapshot(
        status: IotSensorStatus.error,
        fieldId: '',
        reading: null,
        message: 'Unable to access sensor data.',
      );
    }
  }

  static NpkReading? parseReading(Map<String, dynamic>? data) {
    if (data == null) return null;
    final nitrogen = _finiteDouble(data['nitrogenRaw']);
    final phosphorus = _finiteDouble(data['phosphorusRaw']);
    final potassium = _finiteDouble(data['potassiumRaw']);
    if (nitrogen == null || phosphorus == null || potassium == null) {
      return null;
    }

    return NpkReading(
      nitrogen: nitrogen,
      phosphorus: phosphorus,
      potassium: potassium,
      measuredAt: _timestamp(data['measuredAt']),
      receivedAt: _timestamp(data['receivedAt']),
      deviceId: data['deviceId'] is String ? data['deviceId'] as String : '',
      unit: data['unit'] is String ? data['unit'] as String : 'UNCONFIRMED',
      status: data['status'] is String ? data['status'] as String : '',
      sequence: data['sequence'] is num
          ? (data['sequence'] as num).toInt()
          : null,
    );
  }

  static bool isFresh(DateTime? receivedAt, [DateTime? now]) {
    if (receivedAt == null) return false;
    final current = now ?? DateTime.now();
    if (receivedAt.isAfter(current)) return false;
    return current.difference(receivedAt) <= freshnessThreshold;
  }

  static bool shouldApplySensorReading({
    required bool manualNpkMode,
    required IotSensorStatus status,
    required NpkReading? reading,
    DateTime? now,
  }) {
    return !manualNpkMode &&
        canUseSensorReading(reading: reading, status: status, now: now);
  }

  static bool canUseSensorReading({
    required NpkReading? reading,
    required IotSensorStatus status,
    DateTime? now,
  }) {
    return reading != null &&
        status == IotSensorStatus.connected &&
        isFresh(reading.receivedAt, now);
  }

  static double? _finiteDouble(Object? value) {
    if (value is num) {
      final result = value.toDouble();
      return result.isFinite ? result : null;
    }
    if (value is String) {
      final result = double.tryParse(value);
      return result != null && result.isFinite ? result : null;
    }
    return null;
  }

  static DateTime? _timestamp(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value)?.toUtc();
    if (value is num) {
      final number = value.toDouble();
      if (!number.isFinite) return null;
      final seconds = number > 100000000000 ? number / 1000 : number;
      final date = DateTime.fromMillisecondsSinceEpoch(
        (seconds * 1000).round(),
        isUtc: true,
      );
      if (date.isBefore(DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))) {
        return null;
      }
      return date;
    }
    return null;
  }
}
