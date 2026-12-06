import 'package:flutter_test/flutter_test.dart';
import 'package:ghostclass/logic/terms_utils.dart';

void main() {
  group('normalizeTermsVersion', () {
    test('returns null for null, empty, or whitespace-only values', () {
      expect(normalizeTermsVersion(null), isNull);
      expect(normalizeTermsVersion(''), isNull);
      expect(normalizeTermsVersion('   '), isNull);
    });

    test('trims non-empty values', () {
      expect(normalizeTermsVersion(' 2.8 '), '2.8');
      expect(normalizeTermsVersion(2.8), '2.8');
    });
  });

  group('hasTermsVersionKey & extractTermsVersion', () {
    test('detects top-level and nested terms_version keys', () {
      expect(hasTermsVersionKey(<String, dynamic>{}), isFalse);
      expect(
        hasTermsVersionKey(<String, dynamic>{'terms_version': ''}),
        isTrue,
      );
      expect(
        hasTermsVersionKey(<String, dynamic>{
          'profile': <String, dynamic>{'terms_version': '2.8'},
        }),
        isTrue,
      );
    });

    test('extracts normalized terms_version and falls back to profile', () {
      expect(
        extractTermsVersion(<String, dynamic>{'terms_version': ''}),
        isNull,
      );
      expect(
        extractTermsVersion(<String, dynamic>{'terms_version': ' 2.9 '}),
        '2.9',
      );
      expect(
        extractTermsVersion(<String, dynamic>{
          'terms_version': '',
          'profile': <String, dynamic>{'terms_version': '2.8'},
        }),
        '2.8',
      );
    });
  });

  group('isTermsVersionAccepted', () {
    test('returns false for missing or empty versions', () {
      expect(isTermsVersionAccepted(null, '2.8'), isFalse);
      expect(isTermsVersionAccepted('', '2.8'), isFalse);
      expect(isTermsVersionAccepted('   ', '2.8'), isFalse);
    });

    test('compares dot-separated numeric versions semantically', () {
      expect(isTermsVersionAccepted('2.7', '2.8'), isFalse);
      expect(isTermsVersionAccepted('2.8', '2.8'), isTrue);
      expect(isTermsVersionAccepted('2.8.0', '2.8'), isTrue);
      expect(isTermsVersionAccepted('2.9', '2.8'), isTrue);
      expect(isTermsVersionAccepted('2.10', '2.8'), isTrue);
      expect(isTermsVersionAccepted('3.0', '2.8'), isTrue);
      expect(isTermsVersionAccepted('v2.8', '2.8'), isTrue);
      expect(isTermsVersionAccepted('2.8', '2.8.1'), isFalse);
      expect(isTermsVersionAccepted('2.8.1', '2.8.1'), isTrue);
    });

    test('falls back to exact match for non-numeric identifiers', () {
      expect(isTermsVersionAccepted('old-version', '2.8'), isFalse);
      expect(isTermsVersionAccepted('custom-v1', 'custom-v1'), isTrue);
      expect(isTermsVersionAccepted('custom-v1', 'custom-v2'), isFalse);
    });
  });
}
