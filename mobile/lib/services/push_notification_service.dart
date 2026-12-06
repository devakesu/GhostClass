// Service is dynamically resolved or used in background isolates

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ghostclass/config/app_config.dart';
import 'package:ghostclass/providers/auth_provider.dart';
import 'package:ghostclass/router/app_router.dart';
import 'package:ghostclass/services/analytics_service.dart';
import 'package:ghostclass/services/dio_service.dart';
import 'package:ghostclass/services/logger.dart';
import 'package:ghostclass/services/secure_storage.dart';
import 'package:ghostclass/widgets/service_toast.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Top-level background message handler for FCM.
/// Must be a standalone function to run in a separate isolate.
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  debugPrint('Handling a background message: ${message.messageId}');
}

/// PushNotificationService
/// -----------------------
/// Initializes Firebase Cloud Messaging (FCM), requests native permissions,
/// manages foreground/background dispatchers, and synchronises device tokens
/// with the secure GhostClass backend app-check guarded routes.
final firebaseMessagingProvider = Provider<FirebaseMessaging?>((ref) {
  try {
    return FirebaseMessaging.instance;
  } on Object catch (_) {
    return null;
  }
});

class PushNotificationService {
  PushNotificationService(this._ref)
    : _messaging = _ref.read(firebaseMessagingProvider);
  final Ref _ref;
  final FirebaseMessaging? _messaging;
  StreamSubscription<String>? _tokenSub;
  StreamSubscription<RemoteMessage>? _messageSub;
  StreamSubscription<RemoteMessage>? _messageOpenedSub;
  StreamSubscription<AuthState>? _deferredAuthSub;
  Timer? _deferredAuthTimer;
  bool _initialized = false;
  bool get isInitialized => _initialized;
  bool _isRegistering = false;

  Dio get _dio => _ref.read(dioServiceProvider).dio;
  SecureStorageService get _storage => _ref.read(secureStorageProvider);

  /// Initializes FCM listeners, requests push permissions, sets up isolates,
  /// and synchronises the active device push token.
  Future<void> initialize({
    bool registerHandlers = true,
    Stream<RemoteMessage>? onMessageStream,
    Stream<RemoteMessage>? onMessageOpenedAppStream,
    bool force = false,
  }) async {
    if (_messaging == null) return;
    if (_initialized && !force) return;
    _initialized = true;
    try {
      await _tokenSub?.cancel();
      await _messageSub?.cancel();
      await _messageOpenedSub?.cancel();
      await _deferredAuthSub?.cancel();
      _deferredAuthTimer?.cancel();
      _deferredAuthSub = null;
      _deferredAuthTimer = null;
      // Request permissions natively on iOS and Android targets
      final settings = await _messaging.requestPermission();

      AppLogger.i(
        'PushNotificationService: Authorization status: ${settings.authorizationStatus}',
      );

      if (settings.authorizationStatus == AuthorizationStatus.authorized ||
          settings.authorizationStatus == AuthorizationStatus.provisional) {
        if (registerHandlers) {
          // Register top-level isolate background event handler
          FirebaseMessaging.onBackgroundMessage(
            _firebaseMessagingBackgroundHandler,
          );
        }

        // Configure native iOS foreground notifications
        AppLogger.safeUnawait(
          _messaging
              .setForegroundNotificationPresentationOptions(
                alert: true,
                badge: true,
                sound: true,
              )
              .catchError(
                (Object e, StackTrace st) => AppLogger.e(
                  'PushNotificationService: Failed to set foreground presentation options',
                  e,
                  st,
                ),
              ),
          'PushNotificationService: set foreground presentation options',
        );

        // Listen for active app foreground message streams
        _messageSub = (onMessageStream ?? FirebaseMessaging.onMessage).listen((
          message,
        ) {
          AppLogger.d(
            'Received foreground message: ${message.notification?.title}',
          );
          try {
            AppLogger.safeUnawait(
              AnalyticsService.instance
                  .logCustom('fcm_foreground_received', {
                    'title': message.notification?.title ?? '',
                    'has_data': message.data.isNotEmpty,
                  })
                  .catchError(
                    (Object e, StackTrace st) => AppLogger.e(
                      'PushNotificationService: Analytics fcm_foreground_received failed',
                      e,
                      st,
                    ),
                  ),
              'PushNotificationService: analytics fcm_foreground_received',
            );
          } on Object catch (_) {}

          // Display visual in-app banner for both Android and iOS
          final notification = message.notification;
          if (notification != null && notification.title != null) {
            try {
              final router = _ref.read(routerProvider);
              final context = router
                  .routerDelegate
                  .navigatorKey
                  .currentState
                  ?.overlay
                  ?.context;
              if (context != null && context.mounted) {
                SchedulerBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) {
                    ServiceToast.showNotification(
                      context,
                      title: notification.title!,
                      body: notification.body ?? '',
                      onTap: () {
                        router.go('/notifications');
                      },
                    );
                  }
                });
              }
            } on Object catch (e) {
              AppLogger.e(
                'Failed to display foreground service notification toast',
                e,
              );
            }
          }
        });

        // Track when user taps a notification to open the app
        _messageOpenedSub =
            (onMessageOpenedAppStream ?? FirebaseMessaging.onMessageOpenedApp)
                .listen((message) {
                  AppLogger.i('User opened app from notification');
                  try {
                    AppLogger.safeUnawait(
                      AnalyticsService.instance
                          .logCustom('fcm_opened', {
                            'title': message.notification?.title ?? '',
                            'has_data': message.data.isNotEmpty,
                          })
                          .catchError(
                            (Object e, StackTrace st) => AppLogger.e(
                              'PushNotificationService: Analytics fcm_opened failed',
                              e,
                              st,
                            ),
                          ),
                      'PushNotificationService: analytics fcm_opened',
                    );
                  } on Object catch (_) {}
                });

        // Retrieve token and execute initial synchronization
        // ignore: deprecated_member_use
        final token = await _messaging.getToken();
        if (token != null) {
          final hasSession =
              _ref.read(supabaseClientProvider).auth.currentSession != null;
          // Defer backend sync slightly to avoid competing with critical
          // startup/login security handshakes.
          AppLogger.safeUnawait(
            Future<void>.delayed(
              Platform.environment.containsKey('FLUTTER_TEST')
                  ? Duration.zero
                  : const Duration(seconds: 2),
              () async {
                await _syncTokenWithBackend(token, force: hasSession);
              },
            ).catchError((Object e, StackTrace st) {
              AppLogger.e(
                'PushNotificationService: deferred initial FCM sync failed',
                e,
                st,
              );
            }),
            'PushNotificationService: deferred initial FCM sync',
          );
          try {
            AppLogger.safeUnawait(
              AnalyticsService.instance
                  .logCustom('fcm_token_retrieved', {'length': token.length})
                  .catchError(
                    (Object e, StackTrace st) => AppLogger.e(
                      'PushNotificationService: Analytics fcm_token_retrieved failed',
                      e,
                      st,
                    ),
                  ),
              'PushNotificationService: analytics fcm_token_retrieved',
            );
          } on Object catch (_) {}
        }

        // Establish ongoing refresh listener for security token rotations
        // ignore: deprecated_member_use
        _tokenSub = _messaging.onTokenRefresh.listen((newToken) {
          AppLogger.i('FCM device token refreshed');
          AppLogger.safeUnawait(
            _syncTokenWithBackend(newToken, force: true),
            'FCM token refresh',
          );
        });
      }
    } on Object catch (e, st) {
      AppLogger.e(
        'PushNotificationService: Initialization sequence failed',
        e,
        st,
      );
    }
  }

  /// Public entrypoint to sync current FCM token with backend.
  Future<void> syncToken({bool force = false}) async {
    try {
      if (_messaging == null) return;
      // FCM getToken is retained for explicit sync before onRegistered stream is active.
      // ignore: deprecated_member_use
      final token = await _messaging.getToken();
      if (token != null) {
        await _syncTokenWithBackend(token, force: force);
      }
    } on Object catch (e, st) {
      final msg = e.toString();
      if (msg.contains('IOException') ||
          msg.contains('SERVICE_NOT_AVAILABLE') ||
          msg.contains('MISSING_INSTANCEID_SERVICE') ||
          msg.contains('TOO_MANY_REGISTRATIONS') ||
          msg.contains('FIS_AUTH_ERROR')) {
        AppLogger.w('PushNotificationService: Transient syncToken failure: $e');
      } else {
        AppLogger.e('PushNotificationService: syncToken failed', e, st);
      }
    }
  }

  /// Synchronises the secure push token with the backend storage route.
  Future<void> _syncTokenWithBackend(String token, {bool force = false}) async {
    if (_isRegistering) return;
    _isRegistering = true;
    try {
      if (!_ref.mounted) return;
      final cachedToken = await _storage.getNormalizedFcmToken();

      if (!force && cachedToken == token) {
        return;
      }

      if (!_ref.mounted) return;
      final supabase = _ref.read(supabaseClientProvider);
      final currentSession = supabase.auth.currentSession;

      // If there is no active session, schedule a one-shot listener to attempt
      // registration when a session becomes available. This avoids silently
      // dropping device tokens that arrived before login.
      if (currentSession == null) {
        await _deferredAuthSub?.cancel();
        _deferredAuthTimer?.cancel();

        // Defensive timeout: if the user never signs in, cancel the listener
        // after a reasonable period to avoid resource leaks.
        _deferredAuthSub = supabase.auth.onAuthStateChange.listen((data) async {
          final session = data.session;
          if (session != null) {
            try {
              final latestCached = await _storage.getNormalizedFcmToken();
              if (latestCached == token) return;
              final accessToken = session.accessToken;
              final response = await _registerTokenHttp(token, accessToken);
              if (response.statusCode == 200) {
                AppLogger.i('FCM push token registered on auth event');
                try {
                  await _storage.saveFcmToken(token);
                } on Object catch (e, st) {
                  AppLogger.e(
                    'PushNotificationService: saveFcmToken failed on auth event',
                    e,
                    st,
                  );
                }
                try {
                  AppLogger.safeUnawait(
                    AnalyticsService.instance
                        .logCustom('fcm_registered', {'registered': true})
                        .catchError(
                          (Object e, StackTrace st) => AppLogger.e(
                            'PushNotificationService: Analytics fcm_registered (deferred) failed',
                            e,
                            st,
                          ),
                        ),
                    'PushNotificationService: analytics fcm_registered (deferred)',
                  );
                } on Object catch (_) {}
              } else {
                AppLogger.w(
                  'FCM registration on auth event returned ${response.statusCode}',
                );
              }
            } on Object catch (e) {
              AppLogger.w('FCM deferred registration failed: $e');
            } finally {
              await _deferredAuthSub?.cancel();
              _deferredAuthSub = null;
              _deferredAuthTimer?.cancel();
              _deferredAuthTimer = null;
            }
          }
        });

        // Cancel the subscription after 5 minutes if no session event occurs.
        _deferredAuthTimer = Timer(const Duration(minutes: 5), () async {
          AppLogger.d('FCM deferred registration listener timeout; cancelling');
          await _deferredAuthSub?.cancel();
          _deferredAuthSub = null;
          _deferredAuthTimer = null;
        });

        return;
      }

      var session = currentSession;
      if (session.isExpired) {
        try {
          final refreshRes = await supabase.auth.refreshSession();
          if (refreshRes.session != null) {
            session = refreshRes.session!;
          }
        } on Object catch (e) {
          AppLogger.w(
            'PushNotificationService: Session refresh failed before FCM sync: $e',
          );
          return;
        }
      }

      final accessToken = session.accessToken;
      final response = await _registerTokenHttp(token, accessToken);

      if (response.statusCode == 200) {
        AppLogger.i('FCM push token securely registered with backend services');
        try {
          await _storage.saveFcmToken(token);
        } on Object catch (e, st) {
          AppLogger.e('PushNotificationService: saveFcmToken failed', e, st);
        }
        try {
          AppLogger.safeUnawait(
            AnalyticsService.instance
                .logCustom('fcm_registered', {'registered': true})
                .catchError(
                  (Object e, StackTrace st) => AppLogger.e(
                    'PushNotificationService: Analytics fcm_registered failed',
                    e,
                    st,
                  ),
                ),
            'PushNotificationService: analytics fcm_registered',
          );
        } on Object catch (_) {}
      } else {
        AppLogger.w(
          'Backend token registration returned non-success code: ${response.statusCode}',
        );
        try {
          AppLogger.safeUnawait(
            AnalyticsService.instance
                .logCustom('fcm_registered', {
                  'registered': false,
                  'status': response.statusCode,
                })
                .catchError(
                  (Object e, StackTrace st) => AppLogger.e(
                    'PushNotificationService: Analytics fcm_registered (failure) failed',
                    e,
                    st,
                  ),
                ),
            'PushNotificationService: analytics fcm_registered (failure)',
          );
        } on Object catch (_) {}
      }
    } on Object catch (e) {
      AppLogger.w('FCM backend token attestation/handshake failure: $e');
      try {
        AppLogger.safeUnawait(
          AnalyticsService.instance
              .logCustom('fcm_registered', {
                'registered': false,
                'error': e.toString(),
              })
              .catchError(
                (Object e, StackTrace st) => AppLogger.e(
                  'PushNotificationService: Analytics fcm_registered (exception) failed',
                  e,
                  st,
                ),
              ),
          'PushNotificationService: analytics fcm_registered (exception)',
        );
      } on Object catch (_) {}
    } finally {
      _isRegistering = false;
    }
  }

  Future<Response<dynamic>> _registerTokenHttp(
    String token,
    String accessToken,
  ) {
    final baseUrl = AppConfig.ghostclassApiUrl;
    return _dio.post<dynamic>(
      '$baseUrl/auth/register-fcm',
      data: {'fcm_token': token.trim()},
      options: Options(
        headers: {'Authorization': 'Bearer $accessToken'},
        validateStatus: (s) => s != null && s < 600,
      ),
    );
  }

  void dispose() {
    _initialized = false;
    unawaited(_tokenSub?.cancel());
    unawaited(_messageSub?.cancel());
    unawaited(_messageOpenedSub?.cancel());
    unawaited(_deferredAuthSub?.cancel());
    _deferredAuthTimer?.cancel();
  }
}

final pushNotificationServiceProvider = Provider<PushNotificationService>((
  ref,
) {
  final service = PushNotificationService(ref);
  ref.onDispose(service.dispose);
  return service;
});
