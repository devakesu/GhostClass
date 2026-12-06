import 'dart:async';

/// Holds the shared Firebase & App Check startup initialization future so
/// early network callers (e.g., DioService) can await initialization before
/// requesting App Check tokens, without circular imports on `main.dart`.
class FirebaseInitializer {
  FirebaseInitializer._();

  static Future<void>? initFuture;
}
