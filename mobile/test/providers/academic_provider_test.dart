import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostclass/models/user.dart';
import 'package:ghostclass/providers/academic_provider.dart';
import 'package:ghostclass/providers/auth_provider.dart';
import 'package:ghostclass/services/api_service.dart';
import 'package:ghostclass/services/secure_storage.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supabase;

import '../coverage_helper.dart';

class MockApiService extends Mock implements ApiService {}

class MockSecureStorageService extends Mock implements SecureStorageService {}

class MockSupabaseClient extends Mock implements supabase.SupabaseClient {}

class MockGoTrueClient extends Mock implements supabase.GoTrueClient {}

class MockSession extends Mock implements supabase.Session {}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const AcademicState(semester: 'odd', year: '2025-26'),
    );
    registerFallbackValue(UserSettings.defaults());
    registerFallbackValue(const UserProfile(firstName: 'Fallback'));
    registerFallbackValue(MockSecureStorageService());
  });

  group('AcademicState', () {
    test('copyWith and equality follow value semantics', () {
      const base = AcademicState(semester: 'Odd Semester', year: '2025-2026');
      final updated = base.copyWith(year: '2026-2027');

      expect(updated.semester, 'Odd Semester');
      expect(updated.year, '2026-2027');
      expect(base == updated, false);
      expect(base == base, true);
      expect(base.hashCode, isNotNull);
    });

    test('derives semester date ranges for odd, even, and unknown labels', () {
      const odd = AcademicState(semester: 'Odd', year: '2025-2026');
      const oddNum = AcademicState(semester: '1', year: '25-26');
      const even = AcademicState(semester: 'Even', year: '2025-2026');
      const evenNum = AcademicState(semester: '2', year: '25-26');
      const spring = AcademicState(semester: 'Spring', year: '2025-2026');
      const unknown = AcademicState(semester: 'Winter', year: '2025-2026');

      expect(odd.startDate, DateTime(2025, 5));
      expect(odd.endDate, DateTime(2025, 12, 31, 23, 59, 59));
      expect(oddNum.startDate, DateTime(2025, 5));
      expect(oddNum.endDate, DateTime(2025, 12, 31, 23, 59, 59));
      expect(even.startDate, DateTime(2025, 12));
      expect(even.endDate, DateTime(2026, 6, 30, 23, 59, 59));
      expect(evenNum.startDate, DateTime(2025, 12));
      expect(evenNum.endDate, DateTime(2026, 6, 30, 23, 59, 59));
      expect(spring.startDate, DateTime(2025, 12));
      expect(spring.endDate, DateTime(2026, 6, 30, 23, 59, 59));
      expect(unknown.startDate, DateTime(2025, 12));
      expect(unknown.endDate, DateTime(2026, 6, 30, 23, 59, 59));
    });
  });

  group('AcademicNotifier', () {
    test(
      'uses auth-seeded academic values on startup without duplicate EzyGo fetches',
      () async {
        final mockApi = MockApiService();
        final mockStorage = MockSecureStorageService();
        const staleAcademic = AcademicState(
          semester: 'even',
          year: '2025-2026',
        );
        const freshAcademic = AcademicState(semester: 'odd', year: '2025-2026');
        final user = createMockUser().copyWith(
          profile: const UserProfile(
            currentSemester: 'odd',
            currentYear: '2025-2026',
          ),
          settings: UserSettings(
            bunkCalculatorEnabled: true,
            targetPercentage: 75,
            disabledCourses: const {},
            semester: staleAcademic.semester,
            academicYear: staleAcademic.year,
          ),
        );

        when(
          () => mockStorage.saveAcademicState(freshAcademic),
        ).thenAnswer((_) async {});
        when(
          mockStorage.getAcademicState,
        ).thenAnswer((_) async => staleAcademic);

        final container = ProviderContainer(
          overrides: [
            authProvider.overrideWith(() => MockAuthNotifier(user)),
            apiServiceProvider.overrideWithValue(mockApi),
            secureStorageProvider.overrideWithValue(mockStorage),
          ],
        );
        addTearDown(container.dispose);

        final result = await container.read(academicProvider.future);

        expect(result, freshAcademic);
        verify(() => mockStorage.saveAcademicState(freshAcademic)).called(1);
        verifyNever(mockApi.clearCaches);
        verifyNever(() => mockApi.fetchSemester(mockStorage));
        verifyNever(() => mockApi.fetchAcademicYear(mockStorage));
        verifyNever(mockStorage.getAcademicState);
      },
    );

    test(
      'setAcademicPeriod rethrows when updateAcademicContext fails',
      () async {
        final mockApi = MockApiService();
        final mockStorage = MockSecureStorageService();
        final user = createMockUser();

        when(mockStorage.getAcademicState).thenAnswer((_) async => null);

        when(() => mockApi.updateAcademicYear(any(), mockStorage)).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/year'),
            statusCode: 500,
          ),
        );

        final container = ProviderContainer(
          overrides: [
            authProvider.overrideWith(() => MockAuthNotifier(user)),
            apiServiceProvider.overrideWithValue(mockApi),
            secureStorageProvider.overrideWithValue(mockStorage),
          ],
        );
        addTearDown(container.dispose);

        await expectLater(
          container
              .read(academicProvider.notifier)
              .setAcademicPeriod('even', '2025-26'),
          throwsA(isA<Exception>()),
        );
        expect(container.read(academicPeriodSwitchingProvider), isFalse);
      },
    );

    test(
      'setAcademicPeriod synchronously syncs new sem placeholder class and toggles switching state',
      () async {
        final mockApi = MockApiService();
        final mockStorage = MockSecureStorageService();
        final mockSupabase = MockSupabaseClient();
        final mockAuth = MockGoTrueClient();
        final mockSession = MockSession();

        when(() => mockSupabase.auth).thenReturn(mockAuth);
        when(() => mockAuth.currentSession).thenReturn(mockSession);
        when(() => mockSession.isExpired).thenReturn(false);
        when(() => mockSession.accessToken).thenReturn('supabase-token');

        final user = createMockUser().copyWith(
          profile: const UserProfile(
            firstName: 'Test',
            currentSemester: 'odd',
            currentYear: '2025-26',
            classField: UserClass(id: 'class-odd-id', name: 'S5 CSBS'),
          ),
          settings: const UserSettings(
            bunkCalculatorEnabled: true,
            targetPercentage: 75,
            disabledCourses: {},
            semester: 'odd',
            academicYear: '2025-26',
          ),
        );

        when(mockStorage.getAcademicState).thenAnswer(
          (_) async => const AcademicState(semester: 'odd', year: '2025-26'),
        );
        when(
          () => mockStorage.saveAcademicState(any()),
        ).thenAnswer((_) async {});
        when(() => mockStorage.saveSettings(any())).thenAnswer((_) async {});
        when(() => mockStorage.saveUserProfile(any())).thenAnswer((_) async {});
        when(() => mockStorage.saveEzygoToken(any())).thenAnswer((_) async {});
        when(
          () => mockStorage.saveSupabaseUserId(any()),
        ).thenAnswer((_) async {});
        when(() => mockStorage.saveEzygoUserId(any())).thenAnswer((_) async {});
        when(() => mockStorage.saveUsername(any())).thenAnswer((_) async {});
        when(
          () => mockStorage.saveTermsVersion(any()),
        ).thenAnswer((_) async {});
        when(mockStorage.clearAllCachedData).thenAnswer((_) async {});
        when(mockApi.clearCaches).thenReturn(null);

        when(() => mockApi.updateAcademicYear(any(), mockStorage)).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/year'),
            statusCode: 200,
          ),
        );
        when(() => mockApi.updateSemester(any(), mockStorage)).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/semester'),
            statusCode: 200,
          ),
        );
        when(
          () => mockApi.refreshProfile(any(), sync: true, force: true),
        ).thenAnswer(
          (_) async => Response<dynamic>(
            requestOptions: RequestOptions(path: '/profile'),
            statusCode: 200,
            data: {
              'first_name': 'Test',
              'current_semester': 'even',
              'current_year': '2025-26',
              'class': {
                'id': 'class-even-placeholder-id',
                'name': 'CSBS even 2025-26',
                'sem': 'even',
                'year': '2025-26',
              },
              'settings': {
                'bunk_calculator_enabled': true,
                'target_percentage': 75,
                'disabled_courses': <String, dynamic>{},
                'course_targets': <String, int>{},
              },
            },
          ),
        );

        final container = ProviderContainer(
          overrides: [
            authProvider.overrideWith(() => MockAuthNotifier(user)),
            apiServiceProvider.overrideWithValue(mockApi),
            secureStorageProvider.overrideWithValue(mockStorage),
            supabaseClientProvider.overrideWithValue(mockSupabase),
          ],
        );
        addTearDown(container.dispose);

        await container.read(academicProvider.future);

        final switchingStates = <bool>[];
        container.listen<bool>(
          academicPeriodSwitchingProvider,
          (_, next) => switchingStates.add(next),
        );

        String? classNameWhenAcademicChanged;
        container.listen<AsyncValue<AcademicState?>>(academicProvider, (
          prev,
          next,
        ) {
          if (next.value?.semester == 'even') {
            classNameWhenAcademicChanged = container
                .read(authProvider)
                .value
                ?.profile
                ?.classField
                ?.name;
          }
        });

        await container
            .read(academicProvider.notifier)
            .setAcademicPeriod('even', '2025-26');

        expect(switchingStates, [true, false]);
        expect(container.read(academicPeriodSwitchingProvider), isFalse);
        expect(
          classNameWhenAcademicChanged,
          equals('CSBS even 2025-26'),
          reason:
              'profile.classField must already be synced BEFORE academicProvider notifies downstream providers',
        );
        expect(
          container.read(authProvider).value?.profile?.classField,
          equals(
            const UserClass(
              id: 'class-even-placeholder-id',
              name: 'CSBS even 2025-26',
            ),
          ),
        );
        expect(
          container.read(authProvider).value?.settings.semester,
          equals('even'),
        );
        expect(
          container.read(authProvider).value?.settings.academicYear,
          equals('2025-26'),
        );
        expect(
          container.read(academicProvider).value,
          equals(const AcademicState(semester: 'even', year: '2025-26')),
        );
        verify(
          () =>
              mockApi.refreshProfile('supabase-token', sync: true, force: true),
        ).called(1);
        verify(mockStorage.clearAllCachedData).called(1);
      },
    );
  });
}
