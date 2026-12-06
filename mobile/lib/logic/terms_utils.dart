/// Utilities for normalizing, extracting, and comparing Terms of Service
/// acceptance versions across local storage and server payloads.
String? normalizeTermsVersion(dynamic raw) {
  if (raw == null) return null;
  final trimmed = raw.toString().trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Returns whether [data] (or its nested `profile` map) explicitly contains a
/// `terms_version` key.
bool hasTermsVersionKey(Map<String, dynamic> data) {
  if (data.containsKey('terms_version')) return true;
  final profile = data['profile'];
  return profile is Map && profile.containsKey('terms_version');
}

/// Extracts and normalizes `terms_version` from a profile or auth payload.
String? extractTermsVersion(Map<String, dynamic> data) {
  final topLevel = normalizeTermsVersion(data['terms_version']);
  if (topLevel != null) return topLevel;

  final profile = data['profile'];
  if (profile is Map) {
    return normalizeTermsVersion(profile['terms_version']);
  }
  return null;
}

/// Returns `true` when [acceptedVersion] satisfies [requiredVersion].
///
/// Supports dot-separated numeric versions (for example `2.9 >= 2.8` or
/// `2.10 >= 2.8`, with an optional leading `v`) so users who already accepted
/// a newer version on another platform are not forced to downgrade/re-accept.
/// Falls back to exact string equality for non-numeric identifiers.
bool isTermsVersionAccepted(String? acceptedVersion, String requiredVersion) {
  final normalizedAccepted = _stripLeadingV(
    normalizeTermsVersion(acceptedVersion),
  );
  final normalizedRequired = _stripLeadingV(
    normalizeTermsVersion(requiredVersion),
  );
  if (normalizedAccepted == null || normalizedRequired == null) {
    return false;
  }

  final acceptedParts = _parseNumericVersion(normalizedAccepted);
  final requiredParts = _parseNumericVersion(normalizedRequired);
  if (acceptedParts == null || requiredParts == null) {
    return normalizedAccepted == normalizedRequired;
  }

  final maxLen = acceptedParts.length > requiredParts.length
      ? acceptedParts.length
      : requiredParts.length;
  for (var i = 0; i < maxLen; i++) {
    final acceptedPart = i < acceptedParts.length ? acceptedParts[i] : 0;
    final requiredPart = i < requiredParts.length ? requiredParts[i] : 0;
    if (acceptedPart > requiredPart) return true;
    if (acceptedPart < requiredPart) return false;
  }
  return true;
}

String? _stripLeadingV(String? version) {
  if (version == null) return null;
  if (version.length > 1 &&
      (version.startsWith('v') || version.startsWith('V'))) {
    final rest = version.substring(1).trim();
    return rest.isEmpty ? null : rest;
  }
  return version;
}

List<int>? _parseNumericVersion(String version) {
  final segments = version.split('.');
  if (segments.isEmpty) return null;
  final parsed = <int>[];
  for (final segment in segments) {
    final value = int.tryParse(segment);
    if (value == null || value < 0) return null;
    parsed.add(value);
  }
  return parsed;
}
