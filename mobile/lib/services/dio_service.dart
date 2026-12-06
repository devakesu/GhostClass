import 'dart:async';

import 'package:dio/dio.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ghostclass/config/app_config.dart';
import 'package:ghostclass/logic/error_utils.dart';
import 'package:ghostclass/logic/firebase_initializer.dart';
import 'package:ghostclass/services/logger.dart';
import 'package:ghostclass/services/stealth_headers_service.dart';
import 'package:sentry_dio/sentry_dio.dart';

/// DioService
/// ----------
/// Centralized network client for the application.
///
/// Configures interceptors for Sentry and authentication headers.
class DioService {
  DioService(this._ref) {
    final timeout = AppConfig.defaultTimeout;

    dio = Dio(
      BaseOptions(
        baseUrl: AppConfig.ghostclassApiUrl,
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
      ),
    );

    dio.addSentry();

    // Auth & Security Interceptor
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (options.path.contains('ezygo.app')) {
            final stealthHeaders = await _ref
                .read(stealthHeadersServiceProvider)
                .getHeaders(url: options.path);
            options.headers.addAll(stealthHeaders);
          } else if (options.path.startsWith(_ghostclassBaseUrl) ||
              (!options.path.startsWith('http') &&
                  options.baseUrl == _ghostclassBaseUrl)) {
            options.headers['Accept'] = 'application/json';
            options.headers['Origin'] = AppConfig.supabaseOrigin;
            await _addSecurityHeaders(options);
          } else {
            options.headers['Accept'] = 'application/json';
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          try {
            if (response.statusCode == 401 &&
                isExplicitTokenExpiredResponse(
                  response.statusCode,
                  response.data,
                )) {
              _handle401(
                response.requestOptions,
                isExplicitEzygo: response.requestOptions.path.contains(
                  'ezygo.app',
                ),
              );
            }
          } on Object catch (e) {
            AppLogger.w('DioService: onResponse 401 check failed', e);
          }
          return handler.next(response);
        },
        onError: (err, handler) {
          try {
            if (err.response?.statusCode == 401 &&
                isExplicitTokenExpiredResponse(
                  err.response?.statusCode,
                  err.response?.data,
                )) {
              _handle401(
                err.requestOptions,
                isExplicitEzygo: err.requestOptions.path.contains('ezygo.app'),
              );
            }

            // If App Check produced a local error or 403 security response,
            // log the event for telemetry without triggering a destructive lockdown.
            final appCheckError =
                err.requestOptions.extra['appCheckError'] as String?;
            final responseData = err.response?.data;
            final isSecurityType =
                responseData is Map<String, dynamic> &&
                responseData['type'] == 'security';
            if (err.response?.statusCode == 403 &&
                isSecurityType &&
                appCheckError != null) {
              AppLogger.w(
                'DioService: 403 security response with App Check error (fail-open mode: lockdown avoided). Details: $appCheckError',
              );
            }
          } on Object catch (e, st) {
            AppLogger.e('DioService: onError handler failed', e, st);
          }
          return handler.next(err);
        },
      ),
    );
  }

  final Ref _ref;
  late final Dio dio;

  FirebaseAppCheck get _appCheck => _ref.read(appCheckProvider);

  static final String _ghostclassBaseUrl = AppConfig.ghostclassApiUrl;

  final _unauthorizedController = StreamController<void>.broadcast();
  final _lockdownController = StreamController<Map<String, String>>.broadcast();

  Stream<void> get onUnauthorized => _unauthorizedController.stream;
  Stream<Map<String, String>> get onSecurityLockdown =>
      _lockdownController.stream;

  bool suppress401 = false;
  DateTime? _last401Broadcast;
  bool _last401WasExplicitEzygoExpiry = false;
  DateTime? _last401ExplicitAt;

  /// Consumes whether the most recent explicit 401 originated from EzyGo.
  bool consumeExplicitEzygo401() {
    final at = _last401ExplicitAt;
    final active =
        _last401WasExplicitEzygoExpiry &&
        at != null &&
        DateTime.now().difference(at).inSeconds < 30;
    _last401WasExplicitEzygoExpiry = false;
    return active;
  }

  // Futures to deduplicate parallel token requests
  Future<String?>? _tokenFetchInFlight;
  Future<String?>? _limitedTokenFetchInFlight;
  // Instrumentation: count how many times we requested a limited-use token
  static int _limitedTokenRequestCount = 0;
  static const int _maxAppCheckAttempts = 3;

  void _handle401(RequestOptions options, {bool isExplicitEzygo = false}) {
    if (suppress401) return;

    if (isExplicitEzygo) {
      _last401WasExplicitEzygoExpiry = true;
      _last401ExplicitAt = DateTime.now();
    }

    final now = DateTime.now();
    if (_last401Broadcast != null &&
        now.difference(_last401Broadcast!).inSeconds < 5) {
      return;
    }

    _last401Broadcast = now;
    AppLogger.d(
      'DioService: Emitting 401 via onUnauthorized stream (ezygo: $isExplicitEzygo)',
    );
    _unauthorizedController.add(null);
  }

  bool _isTransientAppCheckFailure(Object error) =>
      isTransientAppCheckFailure(error);

  Duration _retryDelayForAttempt(int attempt) {
    switch (attempt) {
      case 1:
        return const Duration(milliseconds: 400);
      case 2:
        return const Duration(milliseconds: 1200);
      default:
        return const Duration(milliseconds: 2500);
    }
  }

  Future<String?> _fetchAppCheckTokenWithRetry({required bool limited}) async {
    final initFuture = FirebaseInitializer.initFuture;
    if (initFuture != null) {
      try {
        await initFuture.timeout(AppConfig.defaultTimeout);
      } on Object catch (e) {
        AppLogger.w(
          'DioService: Firebase initialization wait failed before App Check: $e',
        );
      }
    }

    Object? lastError;

    for (var attempt = 1; attempt <= _maxAppCheckAttempts; attempt++) {
      try {
        final tokenFuture = limited
            ? _appCheck.getLimitedUseToken()
            : _appCheck.getToken();

        return await tokenFuture.timeout(AppConfig.defaultTimeout);
      } on Object catch (e, st) {
        lastError = e;
        final isTransient = _isTransientAppCheckFailure(e);
        if (isTransient) {
          AppLogger.w(
            'DioService: Transient App Check failure (limited: $limited, attempt: $attempt/$_maxAppCheckAttempts): $e',
          );
        } else {
          AppLogger.e(
            'DioService: App Check token fetch failed (limited: $limited, attempt: $attempt/$_maxAppCheckAttempts, transient: $isTransient)',
            e,
            st,
          );
        }

        if (!isTransient || attempt >= _maxAppCheckAttempts) {
          rethrow;
        }

        await Future<void>.delayed(_retryDelayForAttempt(attempt));
      }
    }

    throw Exception('App Check token fetch failed: $lastError');
  }

  Future<void> _addSecurityHeaders(RequestOptions options) async {
    if (AppConfig.bypassAppCheck) {
      return;
    }
    try {
      final useLimited = options.extra['useLimitedToken'] == true;

      // Deduplicate parallel token requests to prevent "Too many attempts"
      String? appCheckToken;
      if (useLimited) {
        if (_limitedTokenFetchInFlight == null) {
          _limitedTokenRequestCount++;
          AppLogger.d(
            'DioService: getLimitedUseToken requested (count: $_limitedTokenRequestCount)',
          );
          _limitedTokenFetchInFlight = _fetchAppCheckTokenWithRetry(
            limited: true,
          );
        }
        try {
          appCheckToken = await _limitedTokenFetchInFlight!.timeout(
            AppConfig.defaultTimeout,
          );
        } finally {
          _limitedTokenFetchInFlight = null;
        }
      } else {
        var isNew = false;
        if (_tokenFetchInFlight == null) {
          _tokenFetchInFlight = _fetchAppCheckTokenWithRetry(limited: false);
          isNew = true;
        }
        appCheckToken = await _tokenFetchInFlight!.timeout(
          AppConfig.defaultTimeout,
        );
        if (isNew) {
          AppLogger.safeUnawait(
            Future.delayed(const Duration(seconds: 5), () {
              _tokenFetchInFlight = null;
            }).catchError((Object e, StackTrace st) {
              AppLogger.e(
                'DioService: delayed clear of token fetch failed',
                e,
                st,
              );
            }),
            'DioService: delayed clear token fetch',
          );
        }
      }

      if (appCheckToken != null && appCheckToken.isNotEmpty) {
        options.headers['X-Firebase-AppCheck'] = appCheckToken;
        AppLogger.d(
          'DioService: App Check token attached (limited: $useLimited, length: ${appCheckToken.length})',
        );
      } else {
        const errorMsg =
            'App Check token is empty - verify Firebase activation';
        options.extra['appCheckError'] = errorMsg;
        options.headers['X-Firebase-AppCheck'] = 'unverified';
        AppLogger.w('DioService: $errorMsg (continuing in fail-open mode)');
      }
    } on Object catch (e) {
      // Ensure futures are cleared on error to allow retries
      _tokenFetchInFlight = null;
      _limitedTokenFetchInFlight = null;

      AppLogger.w(
        'DioService: App Check token fetch failed: $e (continuing in fail-open mode)',
      );
      options.extra['appCheckError'] = e.toString();
      options.extra['appCheckTransient'] = _isTransientAppCheckFailure(e);
      options.headers['X-Firebase-AppCheck'] = 'unverified';
    }
  }

  Future<void> close() async {
    await _unauthorizedController.close();
    await _lockdownController.close();
    dio.close();
  }
}

final dioServiceProvider = Provider<DioService>((ref) {
  final service = DioService(ref);
  ref.onDispose(service.close);
  return service;
});

final appCheckProvider = Provider<FirebaseAppCheck>(
  (ref) => FirebaseAppCheck.instance,
);
