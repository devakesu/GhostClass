import 'dart:async';
import 'package:dio/dio.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostclass/config/app_config.dart';
import 'package:ghostclass/services/dio_service.dart';
import 'package:ghostclass/services/stealth_headers_service.dart';
import 'package:mocktail/mocktail.dart';

class MockFirebaseAppCheck extends Mock implements FirebaseAppCheck {}

class MockHttpClientAdapter extends Mock implements HttpClientAdapter {}

class MockStealthHeadersService extends Mock implements StealthHeadersService {}

void main() {
  late MockFirebaseAppCheck mockAppCheck;
  late MockHttpClientAdapter mockAdapter;
  late MockStealthHeadersService mockStealthHeaders;
  late ProviderContainer container;
  late DioService dioService;

  setUpAll(() {
    registerFallbackValue(RequestOptions());
  });

  setUp(() {
    mockAppCheck = MockFirebaseAppCheck();
    mockAdapter = MockHttpClientAdapter();
    mockStealthHeaders = MockStealthHeadersService();

    when(
      () => mockStealthHeaders.getHeaders(url: any(named: 'url')),
    ).thenAnswer((_) async => <String, String>{});

    container = ProviderContainer(
      overrides: [
        appCheckProvider.overrideWithValue(mockAppCheck),
        stealthHeadersServiceProvider.overrideWithValue(mockStealthHeaders),
      ],
    );
    dioService = container.read(dioServiceProvider);

    dioService.dio.httpClientAdapter = mockAdapter;

    when(() => mockAdapter.fetch(any(), any(), any())).thenAnswer(
      (_) async => ResponseBody.fromString(
        '{"status": "ok"}',
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      ),
    );
  });

  tearDown(() async {
    await dioService.close();
    container.dispose();
  });

  group('DioService App Check Deduplication', () {
    test('deduplicates parallel getToken calls', () async {
      final completer = Completer<String>();

      when(
        () => mockAppCheck.getToken(any()),
      ).thenAnswer((_) => completer.future);
      when(() => mockAppCheck.getToken()).thenAnswer((_) => completer.future);

      final future1 = dioService.dio.get<dynamic>('/test');
      final future2 = dioService.dio.get<dynamic>('/test');

      await Future<void>.delayed(const Duration(milliseconds: 50));

      completer.complete('mock-token');

      await Future.wait<dynamic>([
        future1,
        future2,
      ]).catchError((_) => <Response<dynamic>>[]);

      verify(() => mockAppCheck.getToken(any())).called(1);
    });

    test('deduplicates parallel getLimitedUseToken calls', () async {
      final completer = Completer<String>();

      when(
        () => mockAppCheck.getLimitedUseToken(),
      ).thenAnswer((_) => completer.future);

      final future1 = dioService.dio.get<dynamic>(
        '/test',
        options: Options(extra: {'useLimitedToken': true}),
      );
      final future2 = dioService.dio.get<dynamic>(
        '/test',
        options: Options(extra: {'useLimitedToken': true}),
      );

      await Future<void>.delayed(const Duration(milliseconds: 50));

      completer.complete('limited-token');

      await Future.wait<dynamic>([
        future1,
        future2,
      ]).catchError((_) => <Response<dynamic>>[]);

      verify(() => mockAppCheck.getLimitedUseToken()).called(1);
    });

    test('clears in-flight future on error to allow retries', () async {
      when(
        () => mockAppCheck.getToken(any()),
      ).thenAnswer((_) => Future.error(Exception('Token error')));
      when(
        () => mockAppCheck.getToken(),
      ).thenAnswer((_) => Future.error(Exception('Token error')));

      await dioService.dio
          .get<dynamic>('/test')
          .catchError(
            (_) => Response<dynamic>(requestOptions: RequestOptions()),
          );

      when(
        () => mockAppCheck.getToken(any()),
      ).thenAnswer((_) => Future.syncValue('new-token'));
      when(
        () => mockAppCheck.getToken(),
      ).thenAnswer((_) => Future.syncValue('new-token'));

      await dioService.dio
          .get<dynamic>('/test')
          .catchError(
            (_) => Response<dynamic>(requestOptions: RequestOptions()),
          );

      verify(() => mockAppCheck.getToken(any())).called(2);
    });

    test('handles empty token case', () async {
      when(
        () => mockAppCheck.getToken(any()),
      ).thenAnswer((_) => Future.syncValue(''));
      when(
        () => mockAppCheck.getToken(),
      ).thenAnswer((_) => Future.syncValue(''));

      final options = RequestOptions(
        path: '/test',
        baseUrl: AppConfig.ghostclassApiUrl,
      );
      await dioService.dio
          .fetch<dynamic>(options)
          .catchError((_) => Response<dynamic>(requestOptions: options));

      expect(
        options.extra['appCheckError'],
        contains('App Check token is empty'),
      );
    });

    test(
      'emits onUnauthorized on onResponse 401 Token Expired from EzyGo',
      () async {
        when(() => mockAdapter.fetch(any(), any(), any())).thenAnswer(
          (_) async => ResponseBody.fromString(
            '{"message": "Token Expired"}',
            401,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          ),
        );

        var unauthorizedCount = 0;
        final sub = dioService.onUnauthorized.listen((_) {
          unauthorizedCount++;
        });

        final res = await dioService.dio.request<dynamic>(
          '${AppConfig.ezygoApiRoot}/exams',
          options: Options(validateStatus: (s) => s != null && s < 600),
        );
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();

        expect(res.statusCode, 401);
        expect(unauthorizedCount, 1);
        expect(dioService.consumeExplicitEzygo401(), isTrue);
      },
    );

    test(
      'ignores 401 HTML gateway response when emitting onUnauthorized',
      () async {
        when(() => mockAdapter.fetch(any(), any(), any())).thenAnswer(
          (_) async => ResponseBody.fromString(
            '<html><body>Bad Gateway</body></html>',
            401,
          ),
        );

        var unauthorizedCount = 0;
        final sub = dioService.onUnauthorized.listen((_) {
          unauthorizedCount++;
        });

        final res = await dioService.dio.request<dynamic>(
          '${AppConfig.ezygoApiRoot}/exams',
          options: Options(validateStatus: (s) => s != null && s < 600),
        );
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();

        expect(res.statusCode, 401);
        expect(unauthorizedCount, 0);
        expect(dioService.consumeExplicitEzygo401(), isFalse);
      },
    );
  });
}
