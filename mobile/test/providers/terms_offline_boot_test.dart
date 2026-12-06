import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostclass/config/app_config.dart';
import 'package:ghostclass/logic/encrypted_value.dart';
import 'package:ghostclass/models/user.dart';
import 'package:ghostclass/providers/academic_provider.dart';
import 'package:ghostclass/providers/auth_provider.dart';
import 'package:ghostclass/providers/profile_hydration_service.dart';
import 'package:ghostclass/services/api_service.dart';
import 'package:ghostclass/services/secure_storage.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supabase;

class MockApiService extends Mock implements ApiService {}

class MockSecureStorageService extends Mock implements SecureStorageService {}

class MockSupabaseClient extends Mock implements supabase.SupabaseClient {}

class MockGoTrueClient extends Mock implements supabase.GoTrueClient {}

class MockSession extends Mock implements supabase.Session {}

class MockSupabaseUser extends Mock implements supabase.User {}

void main() {
  late MockApiService mockApi;
  late MockSecureStorageService mockStorage;
  late MockSupabaseClient mockSupabase;
  late MockGoTrueClient mockAuth;
  late MockSession mockSession;
  late MockSupabaseUser mockUser;

  ProviderContainer buildContainer() {
    return ProviderContainer(
      overrides: [
        apiServiceProvider.overrideWithValue(mockApi),
        secureStorageProvider.overrideWithValue(mockStorage),
        supabaseClientProvider.overrideWithValue(mockSupabase),
      ],
    );
  }

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerFallbackValue(MockSecureStorageService());
    registerFallbackValue(UserSettings.defaults());
    registerFallbackValue(const UserProfile(firstName: 'Fallback'));
    registerFallbackValue(
      const AcademicState(semester: 'Odd', year: '2025-2026'),
    );
  });

  setUp(() {
    mockApi = MockApiService();
    mockStorage = MockSecureStorageService();
    mockSupabase = MockSupabaseClient();
    mockAuth = MockGoTrueClient();
    mockSession = MockSession();
    mockUser = MockSupabaseUser();

    when(
      () => mockApi.onUnauthorized,
    ).thenAnswer((_) => const Stream<void>.empty());
    when(
      () => mockApi.onSecurityLockdown,
    ).thenAnswer((_) => const Stream<Map<String, String>>.empty());
    when(() => mockApi.clearCaches()).thenReturn(null);
    when(() => mockApi.getInstitutions(any())).thenAnswer(
      (_) async => Response<dynamic>(
        requestOptions: RequestOptions(path: '/institutions'),
        statusCode: 200,
        data: <dynamic>[],
      ),
    );
    when(() => mockApi.suppress401).thenReturn(false);
    when(() => mockApi.suppress401 = any()).thenReturn(false);

    when(() => mockSupabase.auth).thenReturn(mockAuth);
    when(() => mockAuth.currentSession).thenReturn(mockSession);
    when(() => mockSession.user).thenReturn(mockUser);
    when(() => mockUser.id).thenReturn('supabase-user');
    when(() => mockSession.isExpired).thenReturn(false);
    when(() => mockSession.accessToken).thenReturn('supabase-access-token');

    when(
      () => mockStorage.getNormalizedEzygoToken(),
    ).thenAnswer((_) async => 'ezygo-token');
    when(() => mockStorage.getAcademicState()).thenAnswer(
      (_) async => const AcademicState(semester: 'Odd', year: '2025-2026'),
    );
    when(
      () => mockStorage.getSupabaseUserId(),
    ).thenAnswer((_) async => 'supabase-user');
    when(() => mockStorage.getEzygoUserId()).thenAnswer((_) async => 'ezygo-1');
    when(() => mockStorage.getUsername()).thenAnswer((_) async => 'student');
    when(() => mockStorage.getSettings()).thenAnswer((_) async => null);
    when(
      () => mockStorage.getUserProfile(),
    ).thenAnswer((_) async => const UserProfile(firstName: 'Student'));
    when(() => mockStorage.saveEzygoToken(any())).thenAnswer((_) async {});
    when(() => mockStorage.saveSupabaseUserId(any())).thenAnswer((_) async {});
    when(() => mockStorage.saveUsername(any())).thenAnswer((_) async {});
    when(() => mockStorage.saveSettings(any())).thenAnswer((_) async {});
    when(() => mockStorage.saveUserProfile(any())).thenAnswer((_) async {});
    when(() => mockStorage.saveEzygoUserId(any())).thenAnswer((_) async {});
    when(() => mockStorage.saveTermsVersion(any())).thenAnswer((_) async {});
    when(() => mockStorage.saveAcademicState(any())).thenAnswer((_) async {});
  });

  test(
    'does not require accept-terms on startup when local termsVersion is missing and backend is down',
    () async {
      when(() => mockStorage.getTermsVersion()).thenAnswer((_) async => null);
      when(
        () => mockApi.refreshProfile(
          any(),
          sync: any(named: 'sync'),
          force: any(named: 'force'),
        ),
      ).thenThrow(
        DioException(
          requestOptions: RequestOptions(path: '/profile'),
          type: DioExceptionType.connectionError,
        ),
      );

      final container = buildContainer();
      addTearDown(container.dispose);

      final user = await container.read(authProvider.future);
      expect(user, isNotNull);
      expect(user!.termsAccepted, isTrue);

      // Wait for background startup hydration to fail and clear syncing state.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final afterFailure = container.read(authProvider).value;
      expect(afterFailure, isNotNull);
      expect(afterFailure!.deferTermsEnforcement, isTrue);
      expect(afterFailure.termsAccepted, isTrue);
    },
  );

  test(
    'does not require accept-terms on startup when local termsVersion is older and backend returns 503',
    () async {
      when(() => mockStorage.getTermsVersion()).thenAnswer((_) async => '2.7');
      when(
        () => mockApi.refreshProfile(
          any(),
          sync: any(named: 'sync'),
          force: any(named: 'force'),
        ),
      ).thenAnswer(
        (_) async => Response<dynamic>(
          requestOptions: RequestOptions(path: '/profile'),
          statusCode: 503,
          data: {'message': 'Backend unavailable'},
        ),
      );

      final container = buildContainer();
      addTearDown(container.dispose);

      final user = await container.read(authProvider.future);
      expect(user, isNotNull);
      expect(user!.termsAccepted, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 50));

      final afterFailure = container.read(authProvider).value;
      expect(afterFailure, isNotNull);
      expect(afterFailure!.termsAccepted, isTrue);
    },
  );

  test(
    'enforces accept-terms once backend confirms empty or outdated terms_version',
    () async {
      when(() => mockStorage.getTermsVersion()).thenAnswer((_) async => null);
      when(
        () => mockApi.refreshProfile(
          any(),
          sync: any(named: 'sync'),
          force: any(named: 'force'),
        ),
      ).thenAnswer(
        (_) async => Response<dynamic>(
          requestOptions: RequestOptions(path: '/profile'),
          statusCode: 200,
          data: {
            'profile': {'first_name': 'Student'},
            'settings': UserSettings.defaults().toJson(),
            'terms_version': '',
            'ezygo_token': 'ezygo-token',
          },
        ),
      );

      final container = buildContainer();
      addTearDown(container.dispose);

      final initialUser = await container.read(authProvider.future);
      expect(initialUser!.termsAccepted, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 50));

      final hydrated = container.read(authProvider).value;
      expect(hydrated, isNotNull);
      expect(hydrated!.termsVersion, isNull);
      expect(hydrated.deferTermsEnforcement, isFalse);
      expect(hydrated.termsAccepted, isFalse);
      verify(() => mockStorage.saveTermsVersion('')).called(1);
    },
  );

  test(
    'accepts higher terms_version returned by backend without prompting re-accept',
    () async {
      when(() => mockStorage.getTermsVersion()).thenAnswer((_) async => null);
      when(
        () => mockApi.refreshProfile(
          any(),
          sync: any(named: 'sync'),
          force: any(named: 'force'),
        ),
      ).thenAnswer(
        (_) async => Response<dynamic>(
          requestOptions: RequestOptions(path: '/profile'),
          statusCode: 200,
          data: {
            'profile': {'first_name': 'Student'},
            'settings': UserSettings.defaults().toJson(),
            'terms_version': '2.9',
            'ezygo_token': 'ezygo-token',
          },
        ),
      );

      final container = buildContainer();
      addTearDown(container.dispose);

      await container.read(authProvider.future);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final hydrated = container.read(authProvider).value;
      expect(hydrated, isNotNull);
      expect(hydrated!.termsVersion, '2.9');
      expect(hydrated.deferTermsEnforcement, isFalse);
      expect(hydrated.termsAccepted, isTrue);
      verify(() => mockStorage.saveTermsVersion('2.9')).called(1);
    },
  );

  test(
    'applyProfileResponseData clears stale local termsVersion when server explicitly returns empty string',
    () async {
      final container = buildContainer();
      addTearDown(container.dispose);

      final hydration = container.read(
        profileHydrationServiceProvider.notifier,
      );
      final currentUser = AuthenticatedUser(
        supabaseUserId: 'supabase-user',
        ezygoToken: EncryptedValue.fromPlaintext('ezygo-token'),
        settings: UserSettings.defaults(),
        termsVersion: AppConfig.termsVersion,
      );

      final updated = await hydration.applyProfileResponseData(
        currentUser: currentUser,
        data: {
          'profile': {'first_name': 'Student'},
          'settings': UserSettings.defaults().toJson(),
          'terms_version': '',
        },
        updateState: false,
      );

      expect(updated.termsVersion, isNull);
      expect(updated.deferTermsEnforcement, isFalse);
      expect(updated.termsAccepted, isFalse);
      verify(() => mockStorage.saveTermsVersion('')).called(1);
    },
  );
}
