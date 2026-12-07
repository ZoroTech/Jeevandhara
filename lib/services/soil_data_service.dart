import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';

class SoilDataService {
  static const String npkSourceManual = 'manual';
  static const String npkSourceIotUnverified = 'iot-unverified';
  static const String npkSourceDefault = 'default';

  static bool shouldUseManualNpk({
    required String? source,
    required bool hasSavedNpk,
  }) {
    return source == npkSourceManual || (source == null && hasSavedNpk);
  }

  static String sourceAfterManualEdit({
    required String currentSource,
    required Set<String> editedFields,
  }) {
    const npkFields = {'N', 'P', 'K'};
    if (currentSource == npkSourceManual ||
        currentSource == npkSourceDefault ||
        editedFields.containsAll(npkFields)) {
      return npkSourceManual;
    }
    return npkSourceIotUnverified;
  }

  static const Map<String, List<double>> _ranges = {
    'ph': [4, 9],
    'moisture': [0, 100],
    'nitrogen': [0, 100],
    'phosphorus': [0, 100],
    'potassium': [0, 100],
  };

  static Map<String, double> validateSoilData(Map<String, double> soilData) {
    for (final entry in _ranges.entries) {
      final value = soilData[entry.key];
      if (value == null || !value.isFinite) {
        throw ArgumentError('Invalid ${entry.key} value.');
      }
      if (value < entry.value[0] || value > entry.value[1]) {
        throw ArgumentError(
          '${entry.key} must be between ${entry.value[0]} and ${entry.value[1]}.',
        );
      }
    }
    return Map<String, double>.from(soilData);
  }

  static String _soilDataKey(String userId) => 'soil_data_$userId';
  static String _lastUpdatedKey(String userId) =>
      'soil_data_last_updated_$userId';
  static String _phSourceKey(String userId) => 'soil_ph_source_$userId';
  static String _phFetchedAtKey(String userId) =>
      'soil_ph_fetched_at_$userId';
  static String _phLocationKey(String userId) => 'soil_ph_location_$userId';

  static String _npkSourceKey(String userId) => 'soil_npk_source_$userId';
  static String _npkUnitKey(String userId) => 'soil_npk_unit_$userId';

  static Future<void> saveNpkSource({
    required String userId,
    required String source,
    String? unit,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_npkSourceKey(userId), source);
    if (unit == null) {
      await prefs.remove(_npkUnitKey(userId));
    } else {
      await prefs.setString(_npkUnitKey(userId), unit);
    }
  }

  static Future<bool> isNpkMlCompatible({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_npkSourceKey(userId)) == npkSourceManual &&
        prefs.getString(_npkUnitKey(userId)) == null;
  }

  static Future<String?> getNpkSource({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_npkSourceKey(userId));
  }

  static Future<String?> getNpkUnit({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_npkUnitKey(userId));
  }

  static Future<Map<String, double>?> getManualNpkForMl({
    required String userId,
  }) async {
    if (!await isNpkMlCompatible(userId: userId)) return null;
    final soilData = await getSoilData(userId: userId);
    if (soilData == null) return null;

    final nitrogen = soilData['nitrogen'];
    final phosphorus = soilData['phosphorus'];
    final potassium = soilData['potassium'];
    if ([
      nitrogen,
      phosphorus,
      potassium,
    ].any((value) => value == null || !value.isFinite)) {
      return null;
    }

    return {
      'nitrogen': nitrogen!,
      'phosphorus': phosphorus!,
      'potassium': potassium!,
    };
  }

  // Save soil data
  static Future<void> saveSoilData(
    Map<String, double> soilData, {
    required String userId,
  }) async {
    final validatedData = validateSoilData(soilData);
    final prefs = await SharedPreferences.getInstance();
    final jsonString = json.encode(validatedData);
    await prefs.setString(_soilDataKey(userId), jsonString);
    await prefs.setString(
      _lastUpdatedKey(userId),
      DateTime.now().toIso8601String(),
    );
  }

  // Get saved soil data
  static Future<Map<String, double>?> getSoilData({
    required String userId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonString = prefs.getString(_soilDataKey(userId));

    if (jsonString != null) {
      try {
        final decoded = json.decode(jsonString);
        if (decoded is! Map) return null;
        return decoded.map<String, double>((key, value) {
          final number = value is num
              ? value.toDouble()
              : double.parse(value.toString());
          return MapEntry(key.toString(), number);
        });
      } on FormatException {
        return null;
      }
    }

    return null;
  }

  // Check if soil data exists
  static Future<bool> hasSoilData({required String userId}) async {
    final soilData = await getSoilData(userId: userId);
    return soilData != null;
  }

  // Get last updated timestamp
  static Future<DateTime?> getLastUpdated({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    final dateString = prefs.getString(_lastUpdatedKey(userId));

    if (dateString != null) {
      try {
        return DateTime.parse(dateString);
      } on FormatException {
        return null;
      }
    }

    return null;
  }

  // Clear soil data
  static Future<void> clearSoilData({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_soilDataKey(userId));
    await prefs.remove(_lastUpdatedKey(userId));
    await prefs.remove(_phSourceKey(userId));
    await prefs.remove(_phFetchedAtKey(userId));
    await prefs.remove(_phLocationKey(userId));
    await prefs.remove(_npkSourceKey(userId));
    await prefs.remove(_npkUnitKey(userId));
  }

  /// Stores where the saved pH value came from: 'online', 'sensor' or
  /// 'manual'. Saved data from before this was tracked has no source and
  /// reads back as manual.
  static Future<void> savePhMetadata({
    required String userId,
    required String source,
    DateTime? fetchedAt,
    String? locationName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_phSourceKey(userId), source);
    if (fetchedAt != null) {
      await prefs.setString(
        _phFetchedAtKey(userId),
        fetchedAt.toIso8601String(),
      );
    } else {
      await prefs.remove(_phFetchedAtKey(userId));
    }
    if (locationName != null && locationName.isNotEmpty) {
      await prefs.setString(_phLocationKey(userId), locationName);
    } else {
      await prefs.remove(_phLocationKey(userId));
    }
  }

  /// The stored pH source name ('online', 'sensor' or 'manual'), or null
  /// for data saved before source tracking.
  static Future<String?> getPhSourceName({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_phSourceKey(userId));
  }

  /// When the saved pH value was fetched (online/sensor) or saved
  /// (manual), or null when unknown.
  static Future<DateTime?> getPhFetchedAt({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    final dateString = prefs.getString(_phFetchedAtKey(userId));

    if (dateString != null) {
      try {
        return DateTime.parse(dateString);
      } on FormatException {
        return null;
      }
    }

    return null;
  }

  /// The place name stored with an online pH fetch, or null.
  static Future<String?> getPhLocation({required String userId}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_phLocationKey(userId));
  }

  /// Updates only the stored pH value, keeping the other soil values.
  /// Used by the pH sensor seam so a sensor reading can replace the pH
  /// without re-entering N/P/K.
  static Future<void> savePhValue(
    double value, {
    required String userId,
  }) async {
    final range = _ranges['ph']!;
    if (!value.isFinite || value < range[0] || value > range[1]) {
      throw ArgumentError('ph must be between ${range[0]} and ${range[1]}.');
    }
    final prefs = await SharedPreferences.getInstance();
    final existing = await getSoilData(userId: userId) ?? <String, double>{};
    final updated = Map<String, double>.from(existing)..['ph'] = value;
    await prefs.setString(_soilDataKey(userId), json.encode(updated));
    await prefs.setString(
      _lastUpdatedKey(userId),
      DateTime.now().toIso8601String(),
    );
  }

  // Check if data is recent (within last 30 days)
  static Future<bool> isDataRecent({required String userId}) async {
    final lastUpdated = await getLastUpdated(userId: userId);
    if (lastUpdated == null) return false;

    final now = DateTime.now();
    final difference = now.difference(lastUpdated).inDays;
    return difference <= 30;
  }
}
