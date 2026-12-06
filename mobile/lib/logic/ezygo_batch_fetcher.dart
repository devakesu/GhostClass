import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:ghostclass/logic/app_exception.dart';
import 'package:ghostclass/services/logger.dart';

/// A utility to deduplicate and cache EzyGo API requests locally in the Flutter app.
///
/// This prevents redundant network calls during dashboard hydration and improves
/// performance by serving recently fetched data from a short-lived LRU cache.
///
/// Note: This is implemented locally to preserve the user's local IP address,
/// which helps avoid triggering EzyGo's server-side rate limits that might
/// occur if all requests were proxied through the GhostClass backend.
class EzygoBatchFetcher {
  EzygoBatchFetcher(
    this._dio, {
    required bool Function() getOutage,
    required void Function(bool) setOutage,
    required bool Function() isBackendUnauthorized,
  }) : _getOutage = getOutage,
       _setOutage = setOutage,
       _isBackendUnauthorized = isBackendUnauthorized;
  final Dio _dio;
  final bool Function() _getOutage;
  final void Function(bool) _setOutage;
  final bool Function() _isBackendUnauthorized;

  // Cache for 60 seconds (parity with Next.js implementation)
  static const Duration _cacheTtl = Duration(seconds: 60);

  // In-flight request map for deduplication
  final Map<String, Future<Response<dynamic>>> _inFlight = {};

  // Rate limiting (max 5 concurrent requests from mobile device)
  static const int _maxConcurrent = 5;
  int _activeRequests = 0;
  final List<Completer<void>> _queue = [];

  // Local result cache
  static const int _maxCacheSize = 50;
  final Map<String, _CacheEntry> _cache = {};

  void _putCache(String key, _CacheEntry entry) {
    if (_cache.length >= _maxCacheSize) {
      final now = DateTime.now();
      _cache.removeWhere((_, value) => now.isAfter(value.expiry));
      if (_cache.length >= _maxCacheSize) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[key] = entry;
  }

  // Tracker for log throttling
  DateTime? _lastCircuitBreakerLog;
  final Map<String, DateTime> _lastEndpointCall = {};
  static const Duration _perEndpointThrottle = Duration(milliseconds: 100);
  DateTime? _outageTimestamp;

  int _generation = 0;

  String _hashToken(String token) {
    if (token.isEmpty) return '';
    final bytes = utf8.encode(token);
    return sha256.convert(bytes).toString();
  }

  static Duration _getTtlForEndpoint(String path) {
    final clean = path.replaceAll(RegExp('^/+'), '');
    if (clean.contains('default_semester') ||
        clean.contains('default_academic_year') ||
        clean.contains('user/setting')) {
      return Duration.zero;
    }
    return _cacheTtl;
  }

  /// Executes an authenticated request with deduplication and caching.
  ///
  /// [path] The full URL or relative path.
  /// [token] The EzyGo Bearer token.
  /// [method] The HTTP method (GET or POST).
  /// [data] Optional request body (only empty bodies are currently cached for POST).
  Future<Response<dynamic>> fetch({
    required String path,
    required String token,
    String method = 'GET',
    dynamic data,
  }) async {
    // Generate a unique cache key based on the request identity
    // We include method, path, token, and a hash of the body data to avoid collisions.
    final dataKey = data != null ? _encodeStableRequestData(data) : '';
    final hashedToken = _hashToken(token);
    final cacheKey = '$method|$path|$hashedToken|$dataKey';
    final startGeneration = _generation;

    // 0. Security Barrier: If the backend connection is compromised, block immediately.
    if (_isBackendUnauthorized()) {
      throw DioException(
        requestOptions: RequestOptions(path: path),
        type: DioExceptionType.cancel,
        message: 'Security Verification Required: App Check failed.',
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: path),
          statusCode: 401,
          statusMessage: 'Security Handshake Required',
        ),
      );
    }

    // 0.5. Circuit Breaker: If an outage is active, block ALL network requests immediately.
    // This state is only cleared when the user manually presses 'Retry' (clearAll()).
    if (_getOutage()) {
      if (_outageTimestamp != null &&
          DateTime.now().difference(_outageTimestamp!) >
              const Duration(seconds: 60)) {
        _setOutage(false);
        _outageTimestamp = null;
      } else {
        // Ensure the UI state is definitely true if we are blocking
        _setOutage(true);

        // Throttle the warning log to once per minute to avoid console flooding
        const logThrottle = Duration(minutes: 1);
        final now = DateTime.now();
        if (_lastCircuitBreakerLog == null ||
            now.difference(_lastCircuitBreakerLog!) > logThrottle) {
          _lastCircuitBreakerLog = now;
          AppLogger.w(
            'EzygoBatchFetcher: CIRCUIT BREAKER ACTIVE. Blocking network request logic for $path',
          );
        } else {
          AppLogger.d(
            'EzygoBatchFetcher: CIRCUIT BREAKER THROTTLED. Blocking $path',
          );
        }

        throw DioException(
          requestOptions: RequestOptions(path: path),
          type: DioExceptionType.cancel,
          message: 'EzyGo Outage Lock: Please press retry to attempt recovery.',
          response: Response<dynamic>(
            requestOptions: RequestOptions(path: path),
            statusCode: 503,
            statusMessage: 'Service Unavailable (Outage Lock)',
          ),
        );
      }
    }

    // 1. Check local cache (LRU-lite)
    final ttl = _getTtlForEndpoint(path);
    if (ttl > Duration.zero) {
      final cached = _cache[cacheKey];
      if (cached != null) {
        if (DateTime.now().isBefore(cached.expiry)) {
          AppLogger.d(
            'EzygoBatchFetcher: CACHE HIT for $path ${cached.response.statusCode != 200 ? "(NEGATIVE)" : ""}',
          );
          return cached.response;
        } else {
          // Purge expired entry
          _cache.remove(cacheKey);
        }
      }
    }

    // 2. Check in-flight requests (Deduplication)
    final inFlight = _inFlight[cacheKey];
    if (inFlight != null) {
      AppLogger.d(
        'EzygoBatchFetcher: DEDUPLICATING in-flight request for $path',
      );
      return await inFlight;
    }

    // 3. Rate Limiting: Wait for an available slot.
    // Track acquisition so _releaseSlot() is only called if we actually got one,
    // preventing the active-request counter from going below zero on early throws.
    var slotAcquired = false;
    try {
      await _waitForSlot();
      slotAcquired = true;

      // 3.5. Final Deduplication Check
      // Between checking inFlight (step 2) and acquiring a slot (step 3),
      // another request with the same key might have already started.
      final postSlotInFlight = _inFlight[cacheKey];
      if (postSlotInFlight != null) {
        AppLogger.d(
          'EzygoBatchFetcher: DEDUPLICATING in-flight request (POST-SLOT) for $path',
        );
        _releaseSlot(); // Immediate release as we will await the existing future
        slotAcquired = false;
        return await postSlotInFlight;
      }

      // 3.6 Per-endpoint Throttling
      final lastCall = _lastEndpointCall[path];
      if (lastCall != null) {
        final elapsed = DateTime.now().difference(lastCall);
        if (elapsed < _perEndpointThrottle) {
          await Future<void>.delayed(_perEndpointThrottle - elapsed);
        }
      }
      _lastEndpointCall[path] = DateTime.now();

      // 4. Execute the network request
      final requestFuture = _executeRequest(
        path: path,
        token: token,
        method: method,
        data: data,
      );

      // Store in-flight future
      _inFlight[cacheKey] = requestFuture;

      try {
        final response = await requestFuture;

        // 5. Cache the result
        if (_generation == startGeneration) {
          final ttl = _getTtlForEndpoint(path);
          if (response.statusCode == 200 && ttl > Duration.zero) {
            // Success cache (Longer)
            _putCache(
              cacheKey,
              _CacheEntry(response: response, expiry: DateTime.now().add(ttl)),
            );
          } else if (response.statusCode != null &&
              response.statusCode! >= 500) {
            // NEGATIVE CACHE (Circuit Breaker):
            // Remember 5xx failures briefly to prevent Request Storms.
            _setOutage(true);
            _outageTimestamp = DateTime.now();
            _putCache(
              cacheKey,
              _CacheEntry(
                response: response,
                expiry: DateTime.now().add(const Duration(seconds: 15)),
              ),
            );
          }
        } else {
          AppLogger.d(
            'EzygoBatchFetcher: Discarded caching for $path due to cache clear during request.',
          );
        }

        return response;
      } on DioException catch (e) {
        // Treat timeouts and connection errors as outages to trigger the UI barrier
        if (e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError) {
          _setOutage(true);
          _outageTimestamp = DateTime.now();
          // Short error TTL for transient network issues to recover faster
          if (e.response != null && _generation == startGeneration) {
            _putCache(
              cacheKey,
              _CacheEntry(
                response: e.response!,
                expiry: DateTime.now().add(const Duration(seconds: 5)),
              ),
            );
          }
        }
        rethrow;
      } finally {
        // 6. Clean up in-flight map REGARDLESS of outcome.
        // Map.remove() is synchronous — do NOT wrap in unawaited().
        final _ = _inFlight.remove(cacheKey);
      }
    } finally {
      // Only release the slot if we successfully acquired one.
      if (slotAcquired) _releaseSlot();
    }
  }

  Future<void> _waitForSlot() async {
    if (_activeRequests < _maxConcurrent) {
      _activeRequests++;
      return;
    }
    final completer = Completer<void>();
    _queue.add(completer);
    return await completer.future;
  }

  void _releaseSlot() {
    _activeRequests = (_activeRequests - 1).clamp(0, _maxConcurrent);
    if (_queue.isNotEmpty) {
      _activeRequests++;
      _queue.removeAt(0).complete();
    }
  }

  Future<Response<dynamic>> _executeRequest({
    required String path,
    required String token,
    required String method,
    dynamic data,
  }) {
    if (token.isEmpty) {
      return Future.error(
        const AppException(
          message: 'No EzyGo credentials found. Please log in.',
          type: AppExceptionType.unauthorized,
        ),
      );
    }
    return _dio.request<dynamic>(
      path,
      data: data,
      options: Options(
        method: method,
        headers: {'Authorization': 'Bearer $token'},
        // Ensure standard validation for batching
        validateStatus: (s) => s != null && s < 600,
      ),
    );
  }

  /// Manually clears the local cache (e.g. on logout or manual refresh).
  ///
  /// When [abortQueue] is false, queued callers continue with fresh network
  /// requests instead of receiving cancellation errors while cache and
  /// generation counters are invalidated.
  void clearAll({bool setOutageState = true, bool abortQueue = true}) {
    _cache.clear();
    if (abortQueue) {
      _inFlight.clear();
    }
    if (setOutageState) {
      _setOutage(false);
      _outageTimestamp = null;
    }
    _generation++;

    if (abortQueue) {
      // Reject all pending completers in the queue with a cancellation error
      for (final completer in _queue) {
        if (!completer.isCompleted) {
          completer.completeError(
            const AppException(
              message: 'Ezygo fetch queue cleared.',
              type: AppExceptionType.network,
            ),
          );
        }
      }
      _queue.clear();
      _activeRequests = 0;
    }

    AppLogger.i(
      'EzygoBatchFetcher: Cache${setOutageState ? ", Outage" : ""}${abortQueue ? ", Queue" : ""} cleared & Generation updated to $_generation.',
    );
  }
}

String _encodeStableRequestData(dynamic data) {
  dynamic normalize(dynamic value) {
    if (value == null || value is num || value is bool || value is String) {
      return value;
    }
    if (value is DateTime) return value.toIso8601String();
    if (value is Uri) return value.toString();
    if (value is Map) {
      final entries = value.entries.toList()
        ..sort((a, b) => a.key.toString().compareTo(b.key.toString()));
      return <String, dynamic>{
        for (final entry in entries)
          entry.key.toString(): normalize(entry.value),
      };
    }
    if (value is Iterable) {
      return value.map(normalize).toList(growable: false);
    }
    return value.toString();
  }

  return json.encode(normalize(data));
}

class _CacheEntry {
  _CacheEntry({required this.response, required this.expiry});
  final Response<dynamic> response;
  final DateTime expiry;
}
