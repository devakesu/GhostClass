import 'package:dio/dio.dart';
import 'package:ghostclass/logic/app_exception.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Error Utility & Catch Pattern Guidance
/// ---------------------------------------
/// Note on exception handling across the codebase:
/// Errors are intentionally caught using `on Object catch (e, st)` rather than
/// `on Exception catch (e)`. In Dart, asynchronous operations, Riverpod provider
/// builds, and third-party native bridge calls can throw non-Exception objects
/// or standard `Error` types (e.g. `TypeError`, `ArgumentError`, `StateError`).
/// Catching `Object` ensures no unhandled runtime faults bypass defensive fallback
/// blocks or loggers.

String formatApiError(dynamic response, String context) {
  if (response == null) {
    if (context == 'ApiService.Dio') {
      return 'Connectivity problem: The server is taking too long to respond.';
    }
    if (context == 'Tracking.OfficialReport') {
      return 'The attendance report is currently unavailable. Please check your connection and try again.';
    }
    return 'Failed to complete $context';
  }

  // Handle String response
  if (response is String && response.trim().isNotEmpty) {
    return response;
  }

  // Extract code and message
  var code = '';
  var message = '';
  int? status;

  if (response is PostgrestException) {
    code = response.code ?? '';
    message = response.message;
  } else if (response is AuthException) {
    code = response.statusCode ?? '';
    message = response
        .toString(); // Use toString() to capture originalError details
  } else if (response is DioException) {
    status = response.response?.statusCode;
    final data = response.response?.data;

    if (response.type == DioExceptionType.connectionTimeout ||
        response.type == DioExceptionType.sendTimeout ||
        response.type == DioExceptionType.receiveTimeout) {
      return 'The server is taking longer than expected. Please try again in a moment.';
    }

    if (data is Map) {
      code = (data['code'] ?? '').toString();
      message = (data['message'] ?? data['error'] ?? data['detail'] ?? '')
          .toString();
    } else {
      message = response.message ?? '';
    }
  } else if (response is Map) {
    code = (response['code'] ?? '').toString();
    message =
        (response['message'] ?? response['error'] ?? response['detail'] ?? '')
            .toString();
    status = response['status'] as int?;
  } else if (response is AppException) {
    message = response.message;
    status = response.statusCode;
  }

  final lower = message.toLowerCase();

  // 401 Unauthorized / Session Expired
  if (status == 401 ||
      code == '401' ||
      lower.contains('unauthorized') ||
      lower.contains('unauthenticated') ||
      lower.contains('token expired') ||
      lower.contains('expired token')) {
    return 'Session expired. Please log in again.';
  }

  // 403 Forbidden / Access Denied
  if (status == 403 || code == '403' || lower.contains('forbidden')) {
    return 'Access denied. Permission required.';
  }

  // Supabase/Auth decoding errors (often due to proxy/ISP blocks or firewalls)
  if (lower.contains('failed to decode error response') ||
      lower.contains('unexpected character') ||
      lower.contains('error code: 1003')) {
    return 'The authentication server returned an invalid response. This often happens due to network restrictions or a firewall blocking the connection. Please try a different network or disable any active VPN/Proxy.';
  }

  // Row Level Security (RLS) violations
  if (code == '42501' || lower.contains('row-level security')) {
    if (context == 'adding course') {
      return "You don't have permission to add courses to this class. Ensure your profile sync is complete.";
    }
    if (context == 'attendance') {
      return 'Permission denied. You can only modify your own attendance records.';
    }
    return "You don't have permission to perform this action.";
  }

  // Unique constraint violations
  if (code == '23505') {
    if (context == 'adding course') {
      return 'This course already exists in your class lineup for this semester.';
    }
    if (context == 'attendance') {
      return 'A record already exists for this date and session.';
    }
    return 'This record already exists.';
  }

  // Foreign key violations
  if (code == '23503') {
    return 'The related record was not found or has been deleted.';
  }

  // Data type / UUID mismatch
  if (code == '22P02') {
    return 'Invalid data format. Please check your input and try again.';
  }

  // Network / timeout
  if (lower.contains('fetch') ||
      lower.contains('network') ||
      code == 'ERR_NETWORK') {
    return 'Connection failed. Please check your internet and try again.';
  }

  // Circuit Breaker (503)
  if (status == 503 || lower.contains('technical issues')) {
    return 'EzyGo servers are currently down. Please try again later.';
  }

  // Rate limiting
  if (code == '429' || lower.contains('too many requests') || status == 429) {
    return 'Too many requests. Please wait a few moments and try again.';
  }

  return message.isNotEmpty ? message : 'Failed to complete $context';
}

/// Redacts sensitive information like IP addresses, ports, and file paths from error logs.
String sanitizeTechnicalDetails(String error) {
  // Remove IP addresses (v4)
  var sanitized = error.replaceAll(
    RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b'),
    '[REDACTED_IP]',
  );

  // Remove Port numbers in common formats
  sanitized = sanitized.replaceAll(
    RegExp(r'port\s*[:=]\s*\d+'),
    'port = [REDACTED]',
  );
  sanitized = sanitized.replaceAll(RegExp(r':\d{4,5}'), ':[REDACTED_PORT]');

  // Remove absolute Unix-like file paths, but leave URL paths intact.
  sanitized = sanitized.replaceAllMapped(
    RegExp(r'(^|[\s(\[\{<])\/(?:[A-Za-z0-9._\-]+\/)+[A-Za-z0-9._\-]+'),
    (match) => '${match.group(1)}[REDACTED_PATH]',
  );

  // Remove potential auth tokens in URLs or headers
  sanitized = sanitized.replaceAllMapped(
    RegExp(r'(Bearer|token|key|secret)[^, \n]+', caseSensitive: false),
    (match) => '${match.group(1)} [REDACTED]',
  );

  return sanitized;
}

/// Consolidated detector for transient App Check network / quota / server failures.
bool isTransientAppCheckFailure(dynamic input) {
  if (input == null) return false;
  final msg = input.toString().toLowerCase();
  if (msg.isEmpty) return false;
  return msg.contains('quota') ||
      msg.contains('connection') ||
      msg.contains('timeout') ||
      msg.contains('too_many_attempts') ||
      msg.contains('network') ||
      msg.contains('rate limit') ||
      msg.contains('server') ||
      msg.contains('internal error') ||
      msg.contains('internal google server error') ||
      msg.contains('google_server_unavailable') ||
      msg.contains('-12') ||
      msg.contains('unable to resolve host') ||
      msg.contains('no address associated with hostname') ||
      msg.contains('failed host lookup') ||
      msg.contains('socketexception') ||
      msg.contains('unavailable');
}

/// Evaluates if a structured security error payload represents a transient failure.
bool isTransientSecurityPayload(Map<String, dynamic>? data) {
  if (data == null) return false;
  final reason = data['reason'] as String?;
  final error = data['error'] as String?;
  final appCheckError = data['appCheckError'] as String?;
  return isTransientAppCheckFailure(reason) ||
      isTransientAppCheckFailure(error) ||
      isTransientAppCheckFailure(appCheckError);
}

/// Returns true for expected EzyGo circuit-breaker locks or internal queue
/// cancellations that should not be reported as unhandled Sentry errors.
bool isEzygoOutageOrCancellation(Object error) {
  if (error is DioException) {
    if (error.type == DioExceptionType.cancel ||
        error.response?.statusCode == 503) {
      return true;
    }
  }
  final msg = error.toString();
  return msg.contains('EzyGo Outage Lock') ||
      msg.contains('Outage Lock') ||
      msg.contains('Ezygo fetch queue cleared') ||
      msg.contains('Security Verification Required');
}

/// Returns true when [error] represents a 4xx validation or client error.
bool isValidationOrClientError(Object error) {
  if (error is DioException) {
    final code = error.response?.statusCode;
    if (code != null && code >= 400 && code < 500) return true;
  }
  if (error is AppException) {
    final code = error.statusCode;
    if (code != null && code >= 400 && code < 500) return true;
  }
  return false;
}

/// Returns true when [error] represents an authentication/token expiry failure.
bool isUnauthorizedError(Object error) {
  if (error is AppException && error.type == AppExceptionType.unauthorized) {
    return true;
  }
  if (error is DioException && error.response?.statusCode == 401) {
    return true;
  }
  return false;
}

/// Distinguishes explicit HTTP 401 token expiry responses from malformed HTML,
/// gateway errors, or server outages.
bool isExplicitTokenExpiredResponse(int? statusCode, dynamic data) {
  if (statusCode != 401) return false;
  if (data == null) return true;
  if (data is String) {
    final lower = data.trim().toLowerCase();
    if (lower.contains('<html') ||
        lower.contains('<!doctype') ||
        lower.contains('cloudflare')) {
      return false;
    }
    if (lower.isEmpty) return true;
    return lower.contains('token') ||
        lower.contains('expired') ||
        lower.contains('unauthorized') ||
        lower.contains('unauthenticated');
  }
  if (data is Map) {
    final rawMsg = (data['message'] ?? data['error'] ?? data['detail'] ?? '')
        .toString();
    final lower = rawMsg.trim().toLowerCase();
    if (lower.isEmpty) return true;
    return lower.contains('token') ||
        lower.contains('expired') ||
        lower.contains('unauthorized') ||
        lower.contains('unauthenticated') ||
        lower.contains('invalid');
  }
  return false;
}
