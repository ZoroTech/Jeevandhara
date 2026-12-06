import 'dart:convert';
import 'dart:developer' as developer;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'soil_data_service.dart';
import 'weather_service.dart';

/// Where a displayed soil pH value came from.
///
/// Precedence: a sensor reading always beats an online estimate, which
/// beats a manual entry. See [SoilPhService.resolveBest].
enum PhSource {
  online,
  sensor,
  manual;

  /// Unknown or missing stored values are manual: data saved before the
  /// source was tracked was always entered by hand.
  static PhSource fromName(String? name) {
    for (final source in PhSource.values) {
      if (source.name == name) return source;
    }
    return PhSource.manual;
  }
}

/// One soil pH reading, with where it came from and when it was fetched.
class SoilPhReading {
  final double value;
  final PhSource source;
  final DateTime? fetchedAt;
  final double? latitude;
  final double? longitude;
  final String? locationName;
  final double? uncertainty;
  final String? depthLabel;

  const SoilPhReading({
    required this.value,
    required this.source,
    this.fetchedAt,
    this.latitude,
    this.longitude,
    this.locationName,
    this.uncertainty,
    this.depthLabel,
  });

  Map<String, dynamic> toJson() => {
    'value': value,
    'source': source.name,
    'fetchedAt': fetchedAt?.toIso8601String(),
    'latitude': latitude,
    'longitude': longitude,
    'locationName': locationName,
    'uncertainty': uncertainty,
    'depthLabel': depthLabel,
  };

  factory SoilPhReading.fromJson(Map<String, dynamic> json) {
    return SoilPhReading(
      value: (json['value'] as num).toDouble(),
      source: PhSource.fromName(json['source'] as String?),
      fetchedAt: json['fetchedAt'] == null
          ? null
          : DateTime.parse(json['fetchedAt'] as String),
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      locationName: json['locationName'] as String?,
      uncertainty: (json['uncertainty'] as num?)?.toDouble(),
      depthLabel: json['depthLabel'] as String?,
    );
  }

  /// SoilGrids returns pH x 10 (d_factor 10): a mean of 71 is pH 7.1.
  /// Returns null when the response has no mean. SoilGrids masks urban
  /// and water pixels, so a null mean means "no soil data here", not an
  /// error in the request.
  static double? parseMeanPh(Map<String, dynamic> json) {
    final mean = _soilGridsValue(json, 'mean');
    if (mean == null) return null;
    return mean.toDouble() / _soilGridsFactor(json);
  }

  /// The prediction uncertainty, on the same scale as the mean
  /// (e.g. 5 means +/-0.5 pH). Null when the response carries none.
  static double? parseUncertainty(Map<String, dynamic> json) {
    final uncertainty = _soilGridsValue(json, 'uncertainty');
    if (uncertainty == null) return null;
    return uncertainty.toDouble() / _soilGridsFactor(json);
  }

  static String? parseDepthLabel(Map<String, dynamic> json) {
    final depths = _soilGridsDepths(json);
    if (depths == null || depths.isEmpty) return null;
    final first = depths.first;
    if (first is! Map) return null;
    final label = first['label'];
    return label is String ? label : null;
  }

  /// Builds an online reading from a SoilGrids properties/query response,
  /// or null when the response has no pH value for the location.
  static SoilPhReading? tryFromSoilGrids(
    Map<String, dynamic> json, {
    double? latitude,
    double? longitude,
    String? locationName,
    double? uncertainty,
  }) {
    final value = parseMeanPh(json);
    if (value == null) return null;
    return SoilPhReading(
      value: value,
      source: PhSource.online,
      fetchedAt: DateTime.now(),
      latitude: latitude,
      longitude: longitude,
      locationName: locationName,
      uncertainty: uncertainty,
      depthLabel: parseDepthLabel(json),
    );
  }

  static num? _soilGridsValue(Map<String, dynamic> json, String key) {
    final depths = _soilGridsDepths(json);
    if (depths == null || depths.isEmpty) return null;
    final first = depths.first;
    if (first is! Map) return null;
    final values = first['values'];
    if (values is! Map) return null;
    final raw = values[key];
    return raw is num ? raw : null;
  }

  static double _soilGridsFactor(Map<String, dynamic> json) {
    final properties = json['properties'];
    if (properties is! Map) return 10;
    final layers = properties['layers'];
    if (layers is! List || layers.isEmpty) return 10;
    final layer = layers.first;
    if (layer is! Map) return 10;
    final unitMeasure = layer['unit_measure'];
    if (unitMeasure is! Map) return 10;
    final factor = unitMeasure['d_factor'];
    if (factor is! num || factor == 0) return 10;
    return factor.toDouble();
  }

  static List? _soilGridsDepths(Map<String, dynamic> json) {
    final properties = json['properties'];
    if (properties is! Map) return null;
    final layers = properties['layers'];
    if (layers is! List || layers.isEmpty) return null;
    final layer = layers.first;
    if (layer is! Map) return null;
    final depths = layer['depths'];
    return depths is List ? depths : null;
  }
}

enum SoilPhFetchFailure { noLocation, noData, networkError }

/// The outcome of an online pH fetch. [reading] is set on success;
/// otherwise [failure] says why, and [cachedReading] holds the last
/// successfully fetched value when one exists.
class OnlinePhResult {
  final SoilPhReading? reading;
  final SoilPhFetchFailure? failure;
  final SoilPhReading? cachedReading;

  const OnlinePhResult._({this.reading, this.failure, this.cachedReading});

  const OnlinePhResult.success(SoilPhReading reading)
    : this._(reading: reading);

  const OnlinePhResult.noLocation([SoilPhReading? cached])
    : this._(
        failure: SoilPhFetchFailure.noLocation,
        cachedReading: cached,
      );

  const OnlinePhResult.noData([SoilPhReading? cached])
    : this._(failure: SoilPhFetchFailure.noData, cachedReading: cached);

  const OnlinePhResult.networkError([SoilPhReading? cached])
    : this._(
        failure: SoilPhFetchFailure.networkError,
        cachedReading: cached,
      );

  bool get isSuccess => reading != null;
}

/// Fetches an online soil pH estimate from ISRIC SoilGrids 2.0
/// (https://rest.isric.org/soilgrids/v2.0/properties/query).
///
/// Free, no API key. Fair use is 5 calls/minute, so this is only called
/// when the user taps "Fetch online pH" — never on app start.
///
/// Honest limits, surfaced in the UI: the value is a 250 m modelled
/// estimate for the area, not a lab measurement of the user's exact soil,
/// and SoilGrids 2.0 is a 2020 model release, not a live feed — so the
/// app shows the fetch time, never a fake "data updated" time.
class SoilPhService {
  static const _baseUrl = 'https://rest.isric.org/soilgrids/v2.0';
  static const _cacheKey = 'soil_ph_cache';
  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  /// Picks the effective reading when more than one pH source is
  /// available. A sensor reading always wins, then an online reading,
  /// then manual entry.
  static SoilPhReading? resolveBest({
    SoilPhReading? sensor,
    SoilPhReading? online,
    SoilPhReading? manual,
  }) {
    return sensor ?? online ?? manual;
  }

  /// Short display form for a fetch time, e.g. "6 Dec 2026, 14:32".
  static String formatFetchedAt(DateTime fetchedAt) {
    final local = fetchedAt.toLocal();
    final minute = local.minute.toString().padLeft(2, '0');
    return '${local.day} ${_months[local.month - 1]} ${local.year}, '
        '${local.hour}:$minute';
  }

  /// Fetches the SoilGrids pH (0-5 cm) for the device location.
  Future<OnlinePhResult> fetchOnlinePh() async {
    developer.log('[SOIL_PH] fetch started', name: 'SoilPh');
    final position = await WeatherService().getCurrentLocation();
    if (position == null) {
      developer.log('[SOIL_PH] no location available', name: 'SoilPh');
      return OnlinePhResult.noLocation(await getCachedReading());
    }
    final latitude = position.latitude;
    final longitude = position.longitude;
    final uri = Uri.parse('$_baseUrl/properties/query').replace(
      queryParameters: {
        'lon': '$longitude',
        'lat': '$latitude',
        'property': 'phh2o',
        'depth': '0-5cm',
        'value': 'mean',
      },
    );
    try {
      final response = await http
          .get(uri)
          .timeout(const Duration(seconds: 15));
      developer.log(
        '[SOIL_PH] HTTP status: ${response.statusCode}',
        name: 'SoilPh',
      );
      if (response.statusCode != 200) {
        return OnlinePhResult.networkError(await getCachedReading());
      }
      final body = jsonDecode(response.body);
      if (body is! Map<String, dynamic>) {
        return OnlinePhResult.networkError(await getCachedReading());
      }
      final value = SoilPhReading.parseMeanPh(body);
      if (value == null || value < 4 || value > 9) {
        // Null mean: SoilGrids masks this pixel (city, water, ...).
        developer.log(
          '[SOIL_PH] no pH data for this location',
          name: 'SoilPh',
        );
        return OnlinePhResult.noData(await getCachedReading());
      }
      // Best effort: the uncertainty is a second call and must never
      // fail the fetch.
      final uncertainty = await _fetchUncertainty(latitude, longitude);
      final locationName = await WeatherService().getCityName(
        latitude,
        longitude,
      );
      final reading = SoilPhReading(
        value: value,
        source: PhSource.online,
        fetchedAt: DateTime.now(),
        latitude: latitude,
        longitude: longitude,
        locationName: locationName == 'Unknown Location'
            ? null
            : locationName,
        uncertainty: uncertainty,
        depthLabel: SoilPhReading.parseDepthLabel(body),
      );
      await cacheReading(reading);
      developer.log(
        '[SOIL_PH] fetch succeeded: pH ${reading.value}',
        name: 'SoilPh',
      );
      return OnlinePhResult.success(reading);
    } catch (e) {
      developer.log('[SOIL_PH] fetch error', error: e, name: 'SoilPh');
      return OnlinePhResult.networkError(await getCachedReading());
    }
  }

  Future<double?> _fetchUncertainty(double latitude, double longitude) async {
    final uri = Uri.parse('$_baseUrl/properties/query').replace(
      queryParameters: {
        'lon': '$longitude',
        'lat': '$latitude',
        'property': 'phh2o',
        'depth': '0-5cm',
        'value': 'uncertainty',
      },
    );
    try {
      final response = await http
          .get(uri)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      if (body is! Map<String, dynamic>) return null;
      return SoilPhReading.parseUncertainty(body);
    } catch (_) {
      return null;
    }
  }

  /// Stores a fetched online reading for offline use.
  Future<void> cacheReading(SoilPhReading reading) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cacheKey, jsonEncode(reading.toJson()));
  }

  /// The last successfully fetched online reading, if any.
  Future<SoilPhReading?> getCachedReading() async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_cacheKey);
    if (cached == null) return null;
    try {
      final decoded = jsonDecode(cached);
      if (decoded is! Map<String, dynamic>) return null;
      return SoilPhReading.fromJson(decoded);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// The pH value the dashboard and the ML model should use, with its
  /// source. A stored sensor reading is returned as-is and is never
  /// replaced by an online value; an online value is used when the user
  /// fetched and saved one; anything saved before source tracking is
  /// manual. With no saved soil data at all, the last cached online
  /// reading is the best available estimate.
  Future<SoilPhReading?> getCurrentPh({required String userId}) async {
    final soilData = await SoilDataService.getSoilData(userId: userId);
    final storedPh = soilData?['ph'];
    if (storedPh == null) {
      return getCachedReading();
    }
    final source = PhSource.fromName(
      await SoilDataService.getPhSourceName(userId: userId),
    );
    final stored = SoilPhReading(
      value: storedPh,
      source: source,
      fetchedAt: await SoilDataService.getPhFetchedAt(userId: userId),
      locationName: await SoilDataService.getPhLocation(userId: userId),
    );
    return resolveBest(
      sensor: source == PhSource.sensor ? stored : null,
      online: source == PhSource.online ? stored : null,
      manual: source == PhSource.manual ? stored : null,
    );
  }

  /// Stores a pH reading from a connected pH sensor. This is the seam
  /// for the future hardware integration: a sensor reading replaces any
  /// online value on the dashboard and in the model inputs, because
  /// [getCurrentPh] always prefers it over online and manual values.
  Future<void> saveSensorPh(double value, {required String userId}) async {
    await SoilDataService.savePhValue(value, userId: userId);
    await SoilDataService.savePhMetadata(
      userId: userId,
      source: PhSource.sensor.name,
      fetchedAt: DateTime.now(),
    );
    developer.log(
      '[SOIL_PH] sensor reading saved: pH $value',
      name: 'SoilPh',
    );
  }
}
