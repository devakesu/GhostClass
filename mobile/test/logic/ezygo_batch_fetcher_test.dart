import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostclass/logic/app_exception.dart';
import 'package:ghostclass/logic/ezygo_batch_fetcher.dart';
import 'package:mocktail/mocktail.dart';

class MockDio extends Mock implements Dio {}

void main() {
  group('EzygoBatchFetcher', () {
    late MockDio mockDio;
    var outageState = false;
    var backendUnauthorized = false;

    setUp(() {
      mockDio = MockDio();
      outageState = false;
      backendUnauthorized = false;
    });

    EzygoBatchFetcher createFetcher() {
      return EzygoBatchFetcher(
        mockDio,
        getOutage: () => outageState,
        setOutage: (val) => outageState = val,
        isBackendUnauthorized: () => backendUnauthorized,
      )..clearAll();
    }

    test('throws when token is empty', () async {
      final fetcher = createFetcher();
      await expectLater(
        fetcher.fetch(path: '/test', token: ''),
        throwsA(isA<AppException>()),
      );
    });

    test('blocks immediately if backend is unauthorized', () async {
      backendUnauthorized = true;
      final fetcher = createFetcher();
      await expectLater(
        fetcher.fetch(path: '/test', token: 'token'),
        throwsA(isA<DioException>()),
      );
    });

    test('blocks immediately if outage is active', () async {
      final fetcher = createFetcher();
      outageState = true;
      await expectLater(
        fetcher.fetch(path: '/test', token: 'token'),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'statusCode',
            503,
          ),
        ),
      );
      expect(outageState, true);
    });

    test('executes successful request and caches result', () async {
      final fetcher = createFetcher();
      final res = Response<dynamic>(
        requestOptions: RequestOptions(path: '/test'),
        statusCode: 200,
        data: {'success': true},
      );

      when(
        () => mockDio.request<dynamic>(
          any(),
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((_) async => res);

      final r1 = await fetcher.fetch(path: '/test', token: 'token');
      expect(r1.statusCode, 200);

      // Second fetch should hit cache and not call Dio again
      final r2 = await fetcher.fetch(path: '/test', token: 'token');
      expect(r2, r1);
      verify(
        () => mockDio.request<dynamic>(
          any(),
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).called(1);
    });

    test('negative caches 5xx responses and sets outage', () async {
      final fetcher = createFetcher();
      final res500 = Response<dynamic>(
        requestOptions: RequestOptions(path: '/test'),
        statusCode: 500,
      );

      when(
        () => mockDio.request<dynamic>(
          any(),
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((_) async => res500);

      final r1 = await fetcher.fetch(path: '/test', token: 'token');
      expect(r1.statusCode, 500);
      expect(outageState, true);

      // Outage state is now true, so next call should throw outage lock DioException
      await expectLater(
        fetcher.fetch(path: '/test', token: 'token'),
        throwsA(isA<DioException>()),
      );
    });

    test('handles network exceptions by setting outage state', () async {
      final fetcher = createFetcher();
      final dioErr = DioException(
        requestOptions: RequestOptions(path: '/test'),
        type: DioExceptionType.connectionTimeout,
      );

      when(
        () => mockDio.request<dynamic>(
          any(),
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((_) => Future.error(dioErr));

      await expectLater(
        fetcher.fetch(path: '/test', token: 'token'),
        throwsA(isA<DioException>()),
      );
      expect(outageState, true);
    });

    test('encodes POST request data and caches successfully', () async {
      final fetcher = createFetcher();
      final res = Response<dynamic>(
        requestOptions: RequestOptions(path: '/post'),
        statusCode: 200,
        data: {'posted': true},
      );

      when(
        () => mockDio.request<dynamic>(
          '/post',
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((_) async => res);

      final r = await fetcher.fetch(
        path: '/post',
        token: 'token',
        method: 'POST',
        data: {'param': 'value'},
      );
      expect(r.statusCode, 200);
    });

    test(
      'deduplicates request data regardless of map insertion order',
      () async {
        final fetcher = createFetcher();
        final res = Response<dynamic>(
          requestOptions: RequestOptions(path: '/order'),
          statusCode: 200,
          data: {'ok': true},
        );

        when(
          () => mockDio.request<dynamic>(
            '/order',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return res;
        });

        final firstPayload = <String, dynamic>{'a': 1, 'b': 2};
        final secondPayload = <String, dynamic>{'b': 2, 'a': 1};

        final results = await Future.wait([
          fetcher.fetch(
            path: '/order',
            token: 'token',
            method: 'POST',
            data: firstPayload,
          ),
          fetcher.fetch(
            path: '/order',
            token: 'token',
            method: 'POST',
            data: secondPayload,
          ),
        ]);

        expect(results[0], results[1]);
        verify(
          () => mockDio.request<dynamic>(
            '/order',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).called(1);
      },
    );

    test('deduplicates identical concurrent in-flight requests', () async {
      final fetcher = createFetcher();
      final res = Response<dynamic>(
        requestOptions: RequestOptions(path: '/dedup'),
        statusCode: 200,
        data: {'ok': true},
      );

      when(
        () => mockDio.request<dynamic>(
          '/dedup',
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return res;
      });

      // Launch two requests simultaneously
      final futures = Future.wait([
        fetcher.fetch(path: '/dedup', token: 'token'),
        fetcher.fetch(path: '/dedup', token: 'token'),
      ]);

      final results = await futures;
      expect(results[0], results[1]);
      verify(
        () => mockDio.request<dynamic>(
          '/dedup',
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).called(1);
    });

    test('queues requests exceeding max concurrent limit', () async {
      final fetcher = createFetcher();
      when(
        () => mockDio.request<dynamic>(
          any(),
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((invocation) async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return Response<dynamic>(
          requestOptions: RequestOptions(
            path: invocation.positionalArguments[0] as String,
          ),
          statusCode: 200,
        );
      });

      // Launch 7 distinct requests concurrently (limit is 5)
      final futures = Future.wait([
        fetcher.fetch(path: '/q1', token: 'token'),
        fetcher.fetch(path: '/q2', token: 'token'),
        fetcher.fetch(path: '/q3', token: 'token'),
        fetcher.fetch(path: '/q4', token: 'token'),
        fetcher.fetch(path: '/q5', token: 'token'),
        fetcher.fetch(path: '/q6', token: 'token'),
        fetcher.fetch(path: '/q7', token: 'token'),
      ]);

      final results = await futures;
      expect(results.length, 7);
    });

    test(
      'isolates state (caches/in-flight) between separate fetcher instances',
      () async {
        final fetcher1 = EzygoBatchFetcher(
          mockDio,
          getOutage: () => outageState,
          setOutage: (val) => outageState = val,
          isBackendUnauthorized: () => backendUnauthorized,
        );
        final fetcher2 = EzygoBatchFetcher(
          mockDio,
          getOutage: () => outageState,
          setOutage: (val) => outageState = val,
          isBackendUnauthorized: () => backendUnauthorized,
        );

        final res1 = Response<dynamic>(
          requestOptions: RequestOptions(path: '/test'),
          statusCode: 200,
          data: {'instance': 1},
        );
        final res2 = Response<dynamic>(
          requestOptions: RequestOptions(path: '/test'),
          statusCode: 200,
          data: {'instance': 2},
        );

        var callCount = 0;
        when(
          () => mockDio.request<dynamic>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async {
          callCount++;
          return callCount == 1 ? res1 : res2;
        });

        final r1 = await fetcher1.fetch(path: '/test', token: 'token');
        expect(r1.data, {'instance': 1});

        // If they shared static state, fetcher2 would hit fetcher1's cache.
        // With isolated instance fields, fetcher2 will make its own request.
        final r2 = await fetcher2.fetch(path: '/test', token: 'token');
        expect(r2.data, {'instance': 2});

        verify(
          () => mockDio.request<dynamic>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).called(2);
      },
    );

    test(
      'sets outage on 5xx and blocks subsequent immediate requests',
      () async {
        final fetcher = createFetcher();
        final res500 = Response<dynamic>(
          requestOptions: RequestOptions(path: '/test'),
          statusCode: 500,
        );
        final res200 = Response<dynamic>(
          requestOptions: RequestOptions(path: '/test2'),
          statusCode: 200,
          data: {'ok': true},
        );

        when(
          () => mockDio.request<dynamic>(
            '/test',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => res500);

        when(
          () => mockDio.request<dynamic>(
            '/test2',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => res200);

        await fetcher.fetch(path: '/test', token: 'token');
        expect(outageState, true);

        // Immediately blocked by outage lock
        await expectLater(
          fetcher.fetch(path: '/test2', token: 'token'),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.statusCode,
              'statusCode',
              503,
            ),
          ),
        );
      },
    );

    test(
      'never caches default_semester or default_academic_year endpoints',
      () async {
        final fetcher = createFetcher();
        final resSem = Response<dynamic>(
          requestOptions: RequestOptions(
            path: '/user/setting/default_semester',
          ),
          statusCode: 200,
          data: {'default_semester': 'odd'},
        );

        when(
          () => mockDio.request<dynamic>(
            '/user/setting/default_semester',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((_) async => resSem);

        await fetcher.fetch(
          path: '/user/setting/default_semester',
          token: 'token',
        );
        await fetcher.fetch(
          path: '/user/setting/default_semester',
          token: 'token',
        );

        // Verify called twice because TTL is 0 (never cached)
        verify(
          () => mockDio.request<dynamic>(
            '/user/setting/default_semester',
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).called(2);
      },
    );

    test(
      'clearAll(abortQueue: false) clears cache without rejecting queued requests',
      () async {
        final fetcher = createFetcher();
        final gate = Completer<Response<dynamic>>();
        var calls = 0;

        when(
          () => mockDio.request<dynamic>(
            any(),
            data: any(named: 'data'),
            options: any(named: 'options'),
          ),
        ).thenAnswer((inv) {
          calls++;
          if (calls <= 3) return gate.future;
          final path = inv.positionalArguments[0] as String;
          return Future.syncValue(
            Response<dynamic>(
              requestOptions: RequestOptions(path: path),
              statusCode: 200,
              data: {'path': path},
            ),
          );
        });

        final f1 = fetcher.fetch(path: '/p1', token: 'token');
        final f2 = fetcher.fetch(path: '/p2', token: 'token');
        final f3 = fetcher.fetch(path: '/p3', token: 'token');
        final queued = fetcher.fetch(path: '/p4', token: 'token');

        await Future<void>.delayed(Duration.zero);
        fetcher.clearAll(abortQueue: false);

        gate.complete(
          Response<dynamic>(
            requestOptions: RequestOptions(path: '/early'),
            statusCode: 200,
            data: {'ok': true},
          ),
        );

        final results = await Future.wait([f1, f2, f3, queued]);
        expect(results[3].data, {'path': '/p4'});
      },
    );
  });
}
