import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:syncup/core/network/auth_interceptor.dart';

class _MockStorage extends Mock implements FlutterSecureStorage {}

/// A Dio adapter that answers from a script instead of the network, and counts
/// how many times each path was hit.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.respond);

  final Future<ResponseBody> Function(RequestOptions options) respond;
  final List<String> calls = [];

  int callsTo(String path) => calls.where((c) => c == path).length;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options.path);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Map<String, dynamic> body, int status) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

void main() {
  late _MockStorage storage;

  setUp(() {
    storage = _MockStorage();
    when(() => storage.read(key: any(named: 'key')))
        .thenAnswer((_) async => 'stored-refresh-token');
    when(() => storage.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        )).thenAnswer((_) async {});
    when(() => storage.delete(key: any(named: 'key')))
        .thenAnswer((_) async {});
  });

  /// Wires an interceptor onto a Dio whose adapter is scripted, sharing one
  /// adapter with the refresh client so every call lands in the same counter.
  ({Dio api, AuthInterceptor interceptor, _StubAdapter adapter}) build({
    required Future<ResponseBody> Function(RequestOptions) respond,
  }) {
    final adapter = _StubAdapter(respond);

    final refreshDio = Dio(BaseOptions(baseUrl: 'https://api.test'))
      ..httpClientAdapter = adapter;
    final interceptor = AuthInterceptor(storage, refreshDio: refreshDio);

    final api = Dio(BaseOptions(baseUrl: 'https://api.test'))
      ..httpClientAdapter = adapter
      ..interceptors.add(interceptor);

    return (api: api, interceptor: interceptor, adapter: adapter);
  }

  group('concurrent 401s', () {
    /// The bug this exists for. A screen fires several requests at once, so
    /// when the access token expires they 401 together. Refreshing per-request
    /// meant each posted the same refresh token separately; the server rotates
    /// on every call, so the chain forked and the client kept whichever reply
    /// landed last — already revoked by the others. The next refresh tripped
    /// reuse detection and killed the session, which is why the app appeared to
    /// sign itself out after a few hours.
    test('three simultaneous 401s trigger exactly one refresh', () async {
      var refreshed = false;

      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          refreshed = true;
          return _json({
            'access_token': 'fresh-access',
            'refresh_token': 'fresh-refresh',
          }, 200);
        }
        // Unauthorised until the refresh lands, fine afterwards.
        return refreshed
            ? _json({'ok': true}, 200)
            : _json({'message': 'Unauthorized'}, 401);
      });

      await Future.wait([
        t.api.get<dynamic>('/tasks'),
        t.api.get<dynamic>('/feed'),
        t.api.get<dynamic>('/subjects'),
      ]);

      expect(t.adapter.callsTo('/auth/refresh'), 1);
    });

    test('every waiting request is retried once the refresh lands', () async {
      var refreshed = false;
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          refreshed = true;
          return _json({
            'access_token': 'fresh-access',
            'refresh_token': 'fresh-refresh',
          }, 200);
        }
        return refreshed
            ? _json({'ok': true}, 200)
            : _json({'message': 'Unauthorized'}, 401);
      });

      final results = await Future.wait([
        t.api.get<dynamic>('/tasks'),
        t.api.get<dynamic>('/feed'),
      ]);

      expect(results.every((r) => r.statusCode == 200), isTrue);
    });

    test('the refreshed token is persisted for later requests', () async {
      var refreshed = false;
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          refreshed = true;
          return _json({
            'access_token': 'fresh-access',
            'refresh_token': 'fresh-refresh',
          }, 200);
        }
        return refreshed
            ? _json({'ok': true}, 200)
            : _json({'message': 'Unauthorized'}, 401);
      });

      await t.api.get<dynamic>('/tasks');

      verify(() => storage.write(key: 'access_token', value: 'fresh-access'))
          .called(1);
      verify(() => storage.write(key: 'refresh_token', value: 'fresh-refresh'))
          .called(1);
    });
  });

  group('unrecoverable session', () {
    /// Previously the interceptor cleared storage and said nothing: auth state
    /// still read as signed in, the router never redirected, and the user sat
    /// in a working-looking app where nothing loaded.
    test('a failed refresh announces the expiry exactly once', () async {
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          return _json({'message': 'Refresh token reuse detected'}, 401);
        }
        return _json({'message': 'Unauthorized'}, 401);
      });

      var expiries = 0;
      final sub = t.interceptor.onSessionExpired.listen((_) => expiries++);

      await t.api.get<dynamic>('/tasks').catchError((Object e) => throw e).catchError(
        (Object _) => Response<dynamic>(requestOptions: RequestOptions(path: '/tasks')),
      );
      await Future<void>.delayed(Duration.zero);

      expect(expiries, 1);
      verify(() => storage.delete(key: 'refresh_token')).called(1);
      await sub.cancel();
    });

    test('with no stored refresh token it gives up immediately', () async {
      when(() => storage.read(key: any(named: 'key')))
          .thenAnswer((_) async => null);

      final t = build(
        respond: (_) async => _json({'message': 'Unauthorized'}, 401),
      );

      var expiries = 0;
      final sub = t.interceptor.onSessionExpired.listen((_) => expiries++);

      await t.api.get<dynamic>('/tasks').catchError(
        (Object _) => Response<dynamic>(requestOptions: RequestOptions(path: '/tasks')),
      );
      await Future<void>.delayed(Duration.zero);

      // Nothing to refresh with, so no attempt is made.
      expect(t.adapter.callsTo('/auth/refresh'), 0);
      expect(expiries, 1);
      await sub.cancel();
    });

    /// A 401 from the refresh endpoint must not re-enter the interceptor.
    test('does not recurse when the refresh itself 401s', () async {
      final t = build(
        respond: (_) async => _json({'message': 'Unauthorized'}, 401),
      );

      await t.api.get<dynamic>('/tasks').catchError(
        (Object _) => Response<dynamic>(requestOptions: RequestOptions(path: '/tasks')),
      );

      expect(t.adapter.callsTo('/auth/refresh'), 1);
    });
  });

  group('token handling', () {
    test('attaches the access token once saved', () async {
      final t = build(respond: (_) async => _json({'ok': true}, 200));
      await t.interceptor.saveTokens(
        accessToken: 'abc',
        refreshToken: 'def',
      );

      final res = await t.api.get<dynamic>('/tasks');
      expect(res.requestOptions.headers['Authorization'], 'Bearer abc');
    });

    /// saveTokens is the single entry point on purpose: writing to storage
    /// alone left the in-memory token null on a fresh install, so every request
    /// after sign-in went out unauthenticated until the app was restarted.
    test('clearTokens drops the header as well as storage', () async {
      final t = build(respond: (_) async => _json({'ok': true}, 200));
      await t.interceptor.saveTokens(accessToken: 'abc', refreshToken: 'def');
      await t.interceptor.clearTokens();

      final res = await t.api.get<dynamic>('/tasks');
      expect(res.requestOptions.headers.containsKey('Authorization'), isFalse);
    });

    test('signing out leaves the rest of secure storage alone', () async {
      final t = build(respond: (_) async => _json({'ok': true}, 200));
      await t.interceptor.clearTokens();

      final deleted = verify(
        () => storage.delete(key: captureAny(named: 'key')),
      ).captured;
      expect(deleted, ['access_token', 'refresh_token', 'profile']);
      verifyNever(() => storage.deleteAll());
    });

    test('sends no Authorization header before any token exists', () async {
      final t = build(respond: (_) async => _json({'ok': true}, 200));
      final res = await t.api.get<dynamic>('/tasks');
      expect(res.requestOptions.headers.containsKey('Authorization'), isFalse);
    });
  });

  group('requests made for one account', () {
    String tokenFor(String id) =>
        'h.${base64Url.encode(utf8.encode(jsonEncode({'sub': id})))}.s';
    Options ownedBy(String id) =>
        Options(extra: {AuthInterceptor.ownerKey: id});
    final sessionChanged = throwsA(isA<DioException>()
        .having((e) => e.error, 'error', isA<SessionChangedException>()));

    test('go out while that account is signed in', () async {
      final t = build(respond: (_) async => _json({'ok': true}, 200));
      await t.interceptor
          .saveTokens(accessToken: tokenFor('a'), refreshToken: 'r');

      await t.api.post<dynamic>('/tasks', options: ownedBy('a'));

      expect(t.adapter.callsTo('/tasks'), 1);
    });

    test('are never sent under another account, or none', () async {
      final t = build(respond: (_) async => _json({'ok': true}, 200));
      await expectLater(
          t.api.post<dynamic>('/tasks', options: ownedBy('a')), sessionChanged);

      await t.interceptor
          .saveTokens(accessToken: tokenFor('b'), refreshToken: 'r');
      await expectLater(
          t.api.post<dynamic>('/tasks', options: ownedBy('a')), sessionChanged);

      expect(t.adapter.calls, isEmpty);
    });

    test('are not retried as whoever signed in meanwhile', () async {
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          return _json(
              {'access_token': tokenFor('b'), 'refresh_token': 'r2'}, 200);
        }
        return _json({'message': 'Unauthorized'}, 401);
      });
      await t.interceptor
          .saveTokens(accessToken: tokenFor('a'), refreshToken: 'r');

      await expectLater(
          t.api.post<dynamic>('/tasks', options: ownedBy('a')), sessionChanged);

      expect(t.adapter.callsTo('/tasks'), 1);
    });

    test('are retried as usual when only the token expired', () async {
      var refreshed = false;
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          refreshed = true;
          return _json(
              {'access_token': tokenFor('a'), 'refresh_token': 'r2'}, 200);
        }
        return refreshed
            ? _json({'ok': true}, 200)
            : _json({'message': 'Unauthorized'}, 401);
      });
      await t.interceptor
          .saveTokens(accessToken: tokenFor('a'), refreshToken: 'r');

      final r = await t.api.post<dynamic>('/tasks', options: ownedBy('a'));

      expect(r.statusCode, 200);
      expect(t.adapter.callsTo('/tasks'), 2);
    });
  });

  /// Signing someone out is only right when the server says the session is over.
  /// Any other failure used to do it too: a timeout, a rate limit, a restart.
  group('a refresh that fails', () {
    /// Runs one request whose token has expired, with [refresh] answering for
    /// the refresh endpoint, and reports how it ended.
    Future<({DioException error, int refreshes, int expiries})> expired(
        Future<ResponseBody> Function(int attempt) refresh) async {
      var refreshes = 0;
      final t = build(respond: (options) async => options.path == '/auth/refresh'
          ? await refresh(++refreshes)
          : _json({'message': 'Unauthorized'}, 401));
      await t.interceptor.saveTokens(accessToken: 'old', refreshToken: 'r');
      var expiries = 0;
      final sub = t.interceptor.onSessionExpired.listen((_) => expiries++);

      late DioException error;
      try {
        await t.api.get<dynamic>('/tasks');
        fail('should not succeed');
      } on DioException catch (e) {
        error = e;
      }
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      return (error: error, refreshes: refreshes, expiries: expiries);
    }

    DioException network(DioExceptionType type) => DioException(
        requestOptions: RequestOptions(path: '/auth/refresh'), type: type);

    final unreachable = <String, Future<ResponseBody> Function(int)>{
      'no connection': (_) async =>
          throw network(DioExceptionType.connectionError),
      'a timeout': (_) async => throw network(DioExceptionType.receiveTimeout),
      'a rate limit': (_) async => _json({'message': 'Slow down'}, 429),
      'a server error': (_) async => _json({'message': 'Oops'}, 503),
      'a proxy refusing': (_) async => _json({'message': 'Forbidden'}, 403),
      'a Wi-Fi login page': (_) async => ResponseBody.fromString(
              '<html>Sign in to Wi-Fi</html>', 200, headers: {
            Headers.contentTypeHeader: ['text/html'],
          }),
    };
    unreachable.forEach((name, respond) {
      test('because of $name keeps the session', () async {
        final r = await expired(respond);

        expect(r.expiries, 0);
        verifyNever(() => storage.delete(key: any(named: 'key')));
        // Not the 401 that started it, nor the refresh's own status: either
        // would read as a verdict on the request, which was never judged.
        expect(r.error.response, isNull);
      });
    });

    for (final status in [401, 422]) {
      test('because the server rejects it ($status) ends the session', () async {
        when(() => storage.delete(key: any(named: 'key')))
        .thenAnswer((_) async {});
        var expiries = 0;
        final t = build(respond: (options) async => _json(
            {'message': 'No'}, options.path == '/auth/refresh' ? status : 401));
        final sub = t.interceptor.onSessionExpired.listen((_) => expiries++);

        await expectLater(
            t.api.get<dynamic>('/tasks'), throwsA(isA<DioException>()));
        await Future<void>.delayed(Duration.zero);

        expect(expiries, 1);
        expect(t.adapter.callsTo('/auth/refresh'), 1);
        verify(() => storage.delete(key: 'refresh_token')).called(1);
        await sub.cancel();
      });
    }

    test('for want of a reply is tried once more, straight away', () async {
      var attempts = 0;
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          // The server may well have changed the token before the reply was
          // lost. It accepts the old one again for a minute.
          if (++attempts == 1) throw network(DioExceptionType.receiveTimeout);
          return _json({'access_token': 'new', 'refresh_token': 'r2'}, 200);
        }
        return options.headers['Authorization'] == 'Bearer new'
            ? _json({'ok': true}, 200)
            : _json({'message': 'Unauthorized'}, 401);
      });
      await t.interceptor.saveTokens(accessToken: 'old', refreshToken: 'r');

      expect((await t.api.get<dynamic>('/tasks')).statusCode, 200);
      expect(attempts, 2);
    });

    test('a rate limit is not pushed harder', () async {
      final r = await expired((_) async => _json({'message': 'Wait'}, 429));
      expect(r.refreshes, 1);
    });

    test('works again as soon as the server does', () async {
      var up = false;
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          return up
              ? _json({'access_token': 'new', 'refresh_token': 'r2'}, 200)
              : _json({'message': 'Oops'}, 503);
        }
        return options.headers['Authorization'] == 'Bearer new'
            ? _json({'ok': true}, 200)
            : _json({'message': 'Unauthorized'}, 401);
      });
      await t.interceptor.saveTokens(accessToken: 'old', refreshToken: 'r');
      await expectLater(
          t.api.get<dynamic>('/tasks'), throwsA(isA<DioException>()));

      up = true;
      expect((await t.api.get<dynamic>('/tasks')).statusCode, 200);
    });
  });

  group('a refresh overtaken by', () {
    /// Holds the refresh reply while [meanwhile] happens.
    Future<({Object? error, _StubAdapter adapter})> during(
        Future<void> Function(AuthInterceptor) meanwhile) async {
      final reply = Completer<void>();
      final started = Completer<void>();
      final t = build(respond: (options) async {
        if (options.path == '/auth/refresh') {
          started.complete();
          await reply.future;
          return _json({'access_token': 'stale', 'refresh_token': 'r2'}, 200);
        }
        return _json({'message': 'Unauthorized'}, 401);
      });
      await t.interceptor.saveTokens(accessToken: 'old', refreshToken: 'r');
      final request =
          t.api.get<dynamic>('/tasks').then<Object?>((_) => null, onError: (Object e) => e);
      await started.future;
      await meanwhile(t.interceptor);
      clearInteractions(storage);
      reply.complete();
      return (error: await request, adapter: t.adapter);
    }

    test('signing out does not bring the session back', () async {
      final r = await during((i) => i.clearTokens());

      expect(r.error, isA<DioException>());
      verifyNever(() => storage.write(
          key: any(named: 'key'), value: any(named: 'value')));
      expect(r.adapter.callsTo('/tasks'), 1, reason: 'not sent again');
    });

    test('someone else signing in leaves theirs alone', () async {
      final r = await during(
          (i) => i.saveTokens(accessToken: 'theirs', refreshToken: 't'));

      expect(r.error, isA<DioException>());
      verifyNever(() => storage.write(
          key: any(named: 'key'), value: any(named: 'value')));
      verifyNever(() => storage.delete(key: any(named: 'key')));
      expect(r.adapter.callsTo('/tasks'), 1, reason: 'not sent as them');
    });
  });
}
